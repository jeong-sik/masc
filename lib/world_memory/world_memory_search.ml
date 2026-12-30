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
   subject before it can be returned with that subject's version. A format
   change here reaches old rows at the next Curator index refresh. *)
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

let insert_sql =
  "INSERT INTO world_memory_fts(entry_type, target_id, title, body, facets) \
   VALUES (?1, ?2, ?3, ?4, ?5)"
;;

let values {kind; id; title; body; facets} =
  Sqlite3.Data.[ TEXT (fts_entry_kind_to_string kind); TEXT id; TEXT title; TEXT body; TEXT facets ]
;;

let replace db subject =
  let row = document subject in
  let* () = remove db ~kind:row.kind ~target_id:row.id in
  Sql.run db ~operation:"write a search row" insert_sql (values row)
;;

let update_fact db (fact : world_fact) =
  if is_indexable_fact fact then replace db (Shared_fact fact)
  else remove db ~kind:Fts_world_fact ~target_id:fact.fact_id
;;

(* The physical locator is only for reconciliation and operator diagnostics.
   A target ID may contain a private URI. Never put it, the query or the
   unknown value in a diagnostic. *)
let select_document =
  "SELECT entry_type, target_id, title, body, facets, world_memory_fts.rowid"
;;

let rowid_column = 5
let score_column = rowid_column + 1

type row_problem = Unknown_kind | Stale_projection

let invalid_row stmt problem =
  let detail =
    match problem with
    | Unknown_kind -> "World search row has an unsupported kind"
    | Stale_projection -> "World search row disagrees with the current record"
  in
  Log.Server.warn "world_memory_fts rowid=%Ld: %s" (Sqlite3.column_int64 stmt rowid_column) detail;
  Error (World_memory_db.Invalid_state detail)
;;

let row_key_opt stmt =
  Option.map (fun kind -> kind, Sqlite3.column_text stmt 1)
    (fts_entry_kind_of_string (Sqlite3.column_text stmt 0))
;;

let row_key stmt =
  match row_key_opt stmt with
  | None -> invalid_row stmt Unknown_kind
  | Some key -> Ok key
;;

let matches (row : document) stmt =
  let text = Sqlite3.column_text stmt in
  String.equal row.title (text 2) && String.equal row.body (text 3) && String.equal row.facets (text 4)
;;

let reconcile db ({shared_facts = facts; resources = entries} : World_memory_rows.index_inventory) =
  let pending = Hashtbl.create (List.length facts + List.length entries) in
  let expect subject =
    let row = document subject in
    Hashtbl.replace pending (row.kind, row.id) row
  in
  List.iter (fun fact -> expect (Shared_fact fact)) facts;
  List.iter (fun entry -> expect (Resource entry)) entries;
  (* Finish scanning before modifying the virtual table. Only the first
     exact copy consumes its key. A stale copy never hides a later good one. *)
  let* obsolete =
    Sql.fold db ~operation:"compare World search rows"
      (select_document ^ " FROM world_memory_fts")
      [] ~init:[] (fun obsolete stmt ->
        let* key = row_key stmt in
        match Hashtbl.find_opt pending key with
        | Some row when matches row stmt ->
          Hashtbl.remove pending key;
          Ok obsolete
        | Some _ | None -> Ok ([Sqlite3.column stmt rowid_column] :: obsolete))
  in
  let* () =
    Sql.run_each db ~operation:"retire obsolete World search rows"
      "DELETE FROM world_memory_fts WHERE rowid = ?1" (List.to_seq obsolete)
  in
  Sql.run_each db ~operation:"restore World search rows" insert_sql
    (Hashtbl.to_seq_values pending |> Seq.map values)
;;

let replace_entry db entry = replace db (Resource entry)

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

(* A miss still contributes to the number and average length of the
   documents in FTS5. Include it when establishing the reader's corpus,
   even when every word produced trigrams. *)
let statement ~indexed (words : Fts5_query.words) =
  match words.matching with
  | None ->
    select_document ^ ", NULL FROM world_memory_fts", []
  | Some expression when indexed ->
    let gate = if words.short = [] then "EXISTS (SELECT 1 FROM f) AND " else "" in
    ( Fts5_query.matched_once ~table:"world_memory_fts" ~match_param:1
      ^ select_document
      ^ ", f.score FROM f CROSS JOIN world_memory_fts ON world_memory_fts.rowid = f.rowid"
      ^ " UNION ALL " ^ select_document ^ ", NULL FROM world_memory_fts WHERE "
      ^ gate ^ "world_memory_fts.rowid NOT IN (SELECT rowid FROM f)"
    , [ Sqlite3.Data.TEXT expression ] )
  | Some expression ->
    let needs_rows =
      if words.short = [] then " WHERE EXISTS (SELECT 1 FROM f)" else ""
    in
    ( Fts5_query.matched_once ~table:"world_memory_fts" ~match_param:1
      ^ select_document
      ^ ", f.score FROM world_memory_fts LEFT JOIN f ON world_memory_fts.rowid = f.rowid"
      ^ needs_rows
    , [ Sqlite3.Data.TEXT expression ] )
;;

let compare_hits (a : search_hit) (b : search_hit) =
  match Float.compare a.score b.score with
  | 0 ->
    (match String.compare a.target_id b.target_id with
     | 0 -> Stdlib.compare a.entry_type b.entry_type
     | order -> order)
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

let score_of_row stmt =
  Fts5_query.full_text_score stmt score_column |> World_memory_db.invalid
;;

(* Preserve the validation boundary of MATCH. A stale or unrecognised
   row outside a trigram-only query cannot invalidate an unrelated read.
   Short terms need to consider every row. Never include a bad copy in
   the corpus, even if another copy was valid. *)
let explained = Hashtbl.create 8

let collect ~indexed ~reads_keeper words db =
  let* visible = visible_subject ~reads_keeper db in
  let sql, bindings = statement ~indexed words in
  let* () =
    if Hashtbl.mem explained sql then Ok ()
    else (
      Hashtbl.replace explained sql ();
      Sql.fold db ~operation:"inspect search" ("EXPLAIN QUERY PLAN " ^ sql) bindings
        ~init:() (fun () stmt ->
          Printf.eprintf "Read plan %b %s\n%!" indexed (Sqlite3.column_text stmt 3);
          Ok ()))
  in
  let documents = Hashtbl.create default_limit in
  let scores = Hashtbl.create default_limit in
  let* physical =
    Sql.fold db ~operation:"search" sql bindings ~init:0 (fun count stmt ->
      let* score = score_of_row stmt in
      let skip = Ok (count + 1) in
      let problem cause =
        if Option.is_some score || words.short <> [] then invalid_row stmt cause else skip
      in
      match row_key_opt stmt with
      | None -> problem Unknown_kind
      | Some ((kind, id) as key) ->
        match visible kind id with
        | None -> skip
        | Some subject ->
          let row = document subject in
          if kind <> row.kind || not (matches row stmt) then problem Stale_projection
          else (
            Hashtbl.replace documents key (row, subject);
            Option.iter (Hashtbl.replace scores key) score;
            Ok (count + 1)))
  in
  (* Only one exact visible copy per key has survived. When this leaves
     out any row, discard all scores that used that row's statistics. *)
  let ranking =
    match words.matching with
    | Some expression when physical <> Hashtbl.length documents && Hashtbl.length scores > 0 ->
      `Reindex expression
    | Some _ | None -> `Scored scores
  in
  Ok (documents, ranking)
;;

(* SQL visibility predicates cannot change the corpus of bm25(). Only
   re-index when a long term actually matched and the two corpora differ.
   Use the same fields, tokenizer, expression and SQLite implementation.
   The source read is over before constructing this request-local table. *)
let reader_scores documents expression =
  World_memory_db.with_search_table (fun db ->
    let* () =
      Sql.transaction db Sqlite_statement.Write (fun () ->
        Sql.run_each db ~operation:"index visible World documents" insert_sql
          (Hashtbl.to_seq_values documents |> Seq.map (fun (row, _) -> values row)))
    in
    let scores = Hashtbl.create default_limit in
    let+ () =
      Sql.fold db ~operation:"rank visible World documents"
        (select_document ^ ", bm25(world_memory_fts) FROM world_memory_fts WHERE world_memory_fts MATCH ?1")
        [Sqlite3.Data.TEXT expression] ~init:() (fun () stmt ->
          let* key = row_key stmt in
          let+ score = score_of_row stmt in
          Option.iter (Hashtbl.replace scores key) score)
    in
    scores)
;;

let rank words terms (documents, ranking) =
  let+ scores =
    match ranking with
    | `Reindex expression -> reader_scores documents expression
    | `Scored scores -> Ok scores
  in
  let scan = Fts5_query.scan words in
  Hashtbl.iter (fun key ({kind = entry_type; id = target_id; title; body; facets}, subject) ->
    let full_text = Hashtbl.find_opt scores key in
    if Option.is_some full_text || words.short <> [] then (
      let searchable = title ^ " " ^ body ^ " " ^ facets in
      Fts5_query.observe scan ~full_text ~text:searchable (fun () ->
        let covers = List.for_all (String_util.contains_query_term_ci searchable) terms in
        fun ~score ->
          let hit = { entry_type; target_id; title; body; score } in
          match subject with
          | Shared_fact fact -> covers, Fact_hit (hit, fact)
          | Resource _ -> covers, Resource_hit hit)))
    documents;
  Fts5_query.scored scan ~make:(fun finish ~score -> finish ~score)
;;

type page =
  { hits : hit list
  ; total_matches : int
  ; all_terms_count : int option
  }

let compare_find ~indexed ~reads_keeper ~base_path ~query ~limit =
  let all = distinct_words (sanitized query) in
  let shortened = String.length query > max_query_bytes || List.length all > max_words in
  let terms = List.take max_words all in
  let count n = if shortened then None else Some n in
  match Fts5_query.words terms with
  | None -> Ok { hits = []; total_matches = 0; all_terms_count = count 0 }
  | Some words ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let started = Sys.time () in
      let* documents = World_memory_db.read ~base_path (collect ~indexed ~reads_keeper words) in
      let read = Sys.time () in
      let+ hits =
        match documents with
        | None -> Ok []
        | Some corpus -> rank words terms corpus
      in
      let complete, partial = List.partition fst hits in
      let ranked rows = List.map snd rows |> List.sort (fun a b -> compare_hits (row a) (row b)) in
      let page = { hits = List.take (Int.max 0 (Int.min max_limit limit)) (ranked complete @ ranked partial)
      ; total_matches = List.length hits
      ; all_terms_count = count (List.length complete)
      } in
      Printf.eprintf "Rank phases %b ms %.3f %.3f\n%!" indexed ((read -. started) *. 1e3) ((Sys.time () -. read) *. 1e3);
      page)
;;

let find = compare_find ~indexed:true
