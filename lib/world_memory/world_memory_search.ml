open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

type subject = Shared_fact of world_fact | Resource of index_entry

type document =
  { kind : fts_entry_kind
  ; id : string
  ; title : string
  ; body : string
  ; facets : string
  }

(* The row on disk is an index, so its text must agree with the visible
   subject before it can be returned with that subject's version. *)
let document = function
  | Shared_fact fact ->
    { kind = Fts_world_fact; id = fact.fact_id
    ; title = scope_to_string fact.scope ^ ":" ^ Keeper_memory_os_types.category_to_string fact.category
    ; body = fact.claim; facets = String.concat " " fact.facets }
  | Resource entry ->
    { kind = Fts_indexed entry.kind; id = entry.entry_id
    ; title = entry.title; body = entry.summary ^ " " ^ entry.uri
    ; facets = String.concat " " entry.facets }
;;

let remove db ~kind ~target_id =
  let sql = match kind with
    | Fts_world_fact -> "DELETE FROM world_memory_fts WHERE entry_type = ?1 AND target_id = ?2"
    | Fts_indexed _ -> "DELETE FROM world_memory_fts WHERE entry_type <> ?1 AND target_id = ?2"
  in
  Sql.run db ~operation:"remove a search row" sql
    Sqlite3.Data.[ TEXT (fts_entry_kind_to_string Fts_world_fact); TEXT target_id ]
;;

let replace db subject =
  let {kind; id = target_id; title; body; facets} = document subject in
  let* () = remove db ~kind ~target_id in
  Sql.run db ~operation:"write a search row"
    "INSERT INTO world_memory_fts(entry_type, target_id, title, body, facets) \
     VALUES (?1, ?2, ?3, ?4, ?5)"
    Sqlite3.Data.[ TEXT (fts_entry_kind_to_string kind); TEXT target_id; TEXT title; TEXT body; TEXT facets ]
;;

let update_fact db (fact : world_fact) =
  if is_active_lifecycle fact.lifecycle && not (is_private_scope fact.scope)
  then replace db (Shared_fact fact)
  else remove db ~kind:Fts_world_fact ~target_id:fact.fact_id
;;

let replace_entry db entry = replace db (Resource entry)
let remove_entry db (entry : index_entry) =
  remove db ~kind:(Fts_indexed entry.kind) ~target_id:entry.entry_id
;;

let max_query_bytes = 2_048
let max_words = 16
let max_limit = 200
let default_limit = 5

let sanitized raw =
  String_util.utf8_safe ~max_bytes:max_query_bytes ~suffix:"" raw
  |> String_util.to_string
  |> String.map (fun c -> if Char.code c < 0x20 || Char.code c = 0x7f then ' ' else c)
  |> String.trim
;;

(* Words that differ in case only find the same rows. *)
let distinct_words query =
  let (_ : Set_util.StringSet.t), words =
    List.fold_left
      (fun (seen, words) word ->
         let key = String.lowercase_ascii word in
         if Set_util.StringSet.mem key seen
         then seen, words
         else Set_util.StringSet.add key seen, word :: words)
      (Set_util.StringSet.empty, [])
      (String_util.query_tokens query)
  in
  List.rev words
;;

(* Each statement gives the kind, the id, the title, the body, the facets and
   the full-text score, and none has a LIMIT: the rows a reader does not get
   would take the places of the rows it gets. *)
let statement (words : Fts5_query.words) =
  match words.matching, words.short with
  | None, _ ->
    "SELECT entry_type, target_id, title, body, facets, NULL FROM world_memory_fts", []
  | Some expression, [] ->
    ( "SELECT entry_type, target_id, title, body, facets, bm25(world_memory_fts) \
       FROM world_memory_fts WHERE world_memory_fts MATCH ?1"
    , [ Sqlite3.Data.TEXT expression ] )
  | Some expression, _ :: _ ->
    ( Fts5_query.matched_once ~table:"world_memory_fts" ~match_param:1
      ^ "SELECT m.entry_type, m.target_id, m.title, m.body, m.facets, f.score \
         FROM world_memory_fts AS m LEFT JOIN f ON m.rowid = f.rowid"
    , [ Sqlite3.Data.TEXT expression ] )
;;

let compare_hits (a : search_hit) (b : search_hit) =
  match Float.compare a.score b.score with
  | 0 -> String.compare a.target_id b.target_id
  | order -> order
;;

type hit =
  | Fact_hit of search_hit * world_fact
  | Resource_hit of search_hit

let row = function Fact_hit (hit, _) | Resource_hit hit -> hit

let visible_subject ~reads_keeper db =
  let module Map = Set_util.StringMap in
  let* facts = World_memory_rows.facts ~include_inactive:false db in
  let+ entries = World_memory_rows.index db in
  let { World_memory_snapshot.visible_facts; visible_entries } =
    World_memory_snapshot.visible ~reads_keeper ~facts ~entries
  in
  let facts = List.fold_left (fun acc (f : world_fact) -> Map.add f.fact_id f acc)
      Map.empty visible_facts
  and entries = List.fold_left (fun acc (e : index_entry) -> Map.add e.entry_id e acc)
      Map.empty visible_entries in
  fun kind id ->
    match kind with
    | Fts_world_fact -> Map.find_opt id facts |> Option.map (fun fact -> Shared_fact fact)
    | Fts_indexed _ -> Map.find_opt id entries |> Option.map (fun entry -> Resource entry)
;;

let observe_row ~visible ~terms scan stmt =
  let text = Sqlite3.column_text stmt in
  let* entry_type =
    text 0 |> World_memory_rows.known ~what:"search row kind" fts_entry_kind_of_string
  in
  match visible entry_type (text 1) with
  | None -> Ok ()
  | Some subject ->
    let {kind = expected; id = target_id; title; body; facets} = document subject in
    if expected <> entry_type || title <> text 2 || body <> text 3 || facets <> text 4 then
      Error (World_memory_db.Invalid_state "World search row disagrees with the current record")
    else
      let+ full_text = Fts5_query.full_text_score stmt 5 |> World_memory_db.invalid in
      let searchable = title ^ " " ^ body ^ " " ^ facets in
      Fts5_query.observe scan ~full_text ~text:searchable (fun () ->
        let covers = List.for_all (String_util.contains_query_term_ci searchable) terms in
        fun ~score ->
          let hit = { entry_type; target_id; title; body; score } in
          match subject with
          | Shared_fact fact -> covers, Fact_hit (hit, fact)
          | Resource _ -> covers, Resource_hit hit)
;;

type page =
  { hits : hit list
  ; total_matches : int
  ; all_terms_count : int option
  }

let find ~reads_keeper ~base_path ~query ~limit =
  let all = distinct_words (sanitized query) in
  let shortened = String.length query > max_query_bytes || List.length all > max_words in
  let terms = List.take max_words all in
  let count n = if shortened then None else Some n in
  match Fts5_query.words terms with
  | None -> Ok { hits = []; total_matches = 0; all_terms_count = count 0 }
  | Some words ->
    let sql, values = statement words in
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let+ hits =
        World_memory_db.read ~base_path (fun db ->
          let* visible = visible_subject ~reads_keeper db in
          let scan = Fts5_query.scan words in
          let+ () =
            Sql.fold db ~operation:"search" sql values ~init:()
              (fun () stmt -> observe_row ~visible ~terms scan stmt)
          in
          Fts5_query.scored scan ~make:(fun finish ~score -> finish ~score))
      in
      let hits = Option.value hits ~default:[] in
      let complete, partial = List.partition fst hits in
      let ranked rows = List.map snd rows |> List.sort (fun a b -> compare_hits (row a) (row b)) in
      { hits = List.take (Int.max 0 (Int.min max_limit limit)) (ranked complete @ ranked partial)
      ; total_matches = List.length hits
      ; all_terms_count = count (List.length complete)
      })
;;
