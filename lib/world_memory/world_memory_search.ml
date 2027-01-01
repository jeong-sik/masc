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

module Terms = Workspace_memory_terms

let max_query_bytes = Terms.max_query_bytes
let max_words = Terms.max_words
let max_limit = 200
let default_limit = 5

(* A miss still contributes to the number and average length of the
   documents in FTS5. Include it when establishing the reader's corpus,
   even when every word produced trigrams. *)
let statement = Fts5_query.scored_documents ~table:"world_memory_fts" ~select:select_document
;;

type hit =
  | Fact_hit of search_hit * world_fact
  | Resource_hit of search_hit

type ranked =
  { row : document
  ; subject : subject
  ; score : float
  ; complete : bool
  }

let compare_hits a b =
  match Float.compare a.score b.score with
  | 0 ->
    (match String.compare a.row.id b.row.id with
     | 0 -> Stdlib.compare a.row.kind b.row.kind
     | order -> order)
  | order -> order
;;

let searchable (row : document) = row.title ^ " " ^ row.body ^ " " ^ row.facets

(* Materialize query words only for the partial hits on this page.
   Both decisions use the same visible document, after the read closes. *)
let project query ~conflicting_ids { row; subject; score; complete } =
  let matched_terms =
    if complete then Terms.Omitted else Terms.partial query ~text:(searchable row)
  in
  let conflicting_fact_ids =
    match subject with Shared_fact fact -> conflicting_ids fact | Resource _ -> []
  in
  let hit =
    { entry_type = row.kind; target_id = row.id; title = row.title; body = row.body
    ; score; matched_terms; conflicting_fact_ids }
  in
  match subject with
  | Shared_fact fact -> Fact_hit (hit, fact)
  | Resource _ -> Resource_hit hit
;;

let visible_subject ~reads_keeper ~include_links db =
  let module Map = Set_util.StringMap in
  let* facts = World_memory_rows.facts ~include_inactive:false db in
  let* entries = World_memory_rows.index db in
  let { World_memory_snapshot.visible_facts; visible_entries } =
    World_memory_snapshot.visible ~reads_keeper ~facts ~entries
  in
  let facts = List.fold_left (fun acc (f : world_fact) -> Map.add f.fact_id f acc)
      Map.empty visible_facts
  and entries = List.fold_left (fun acc (e : index_entry) -> Map.add e.entry_id e acc)
      Map.empty visible_entries in
  let+ links = match visible_facts with
    | _ :: _ :: _ when include_links ->
      World_memory_rows.search_edges db ~visible:(fun id -> Map.mem id facts)
    | _ -> Ok World_memory_rows.no_search_links
  in
  let lookup kind id =
    match kind with
    | Fts_world_fact -> Map.find_opt id facts |> Option.map (fun fact -> Shared_fact fact)
    | Fts_indexed _ -> Map.find_opt id entries |> Option.map (fun entry -> Resource entry)
  in
  lookup, links
;;

let score_of_row stmt =
  Fts5_query.full_text_score stmt score_column |> World_memory_db.invalid
;;

(* Preserve the validation boundary of MATCH. A stale or unrecognised
   row outside a trigram-only query cannot invalidate an unrelated read.
   Short terms need to consider every row. Never include a bad copy in
   the corpus, even if another copy was valid. *)
let collect ~reads_keeper ~include_links words db =
  let* visible, links = visible_subject ~reads_keeper ~include_links db in
  let sql, bindings = statement words in
  let documents = Hashtbl.create default_limit in
  let scores = Hashtbl.create default_limit in
  let* physical =
    Sql.fold db ~operation:"search" sql bindings ~init:0 (fun count stmt ->
      let* score = score_of_row stmt in
      let skip = Ok (count + 1) in
      let problem cause =
        if Option.is_some score || words.counted <> [] then invalid_row stmt cause else skip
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
  Ok ((documents, scores, physical <> Hashtbl.length documents), links)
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

let rank plan terms (documents, raw, excluded) =
  (* Only inspect already authorized trigram candidates. Hidden documents
     cannot choose the scorer or supply related words. *)
  let probe term =
    let inspect = Fts5_query.probe_field ~term in
    Ok (Hashtbl.fold (fun key _ seen ->
      let row, _ = Hashtbl.find documents key in
      inspect (inspect (inspect seen row.title) row.body) row.facets)
      raw String_util.Memory_term.Absent)
  in
  let module Vocabulary = Fts5_query.Vocabulary in
  let* rankings =
    if not (Vocabulary.needed plan) || Hashtbl.length documents = 0 then
      Fts5_query.for_corpus plan ~related:(fun _ -> Ok []) ~probe
    else
      (* The shared FTS index also covers other readers. Build the
         vocabulary from this read's checked documents, field by field. *)
      World_memory_db.with_search_table (fun db ->
        let texts = Hashtbl.to_seq_values documents
          |> Seq.concat_map (fun (row, _) -> List.to_seq [row.title; row.body; row.facets]) in
        let available result = Result.map_error (fun detail -> World_memory_db.Db_unavailable detail) result in
        let* () = Sql.transaction db Sqlite_statement.Write (fun () ->
          available (Vocabulary.replace db texts)) in
        let related term = available (Vocabulary.related db term) in
        Fts5_query.for_corpus plan ~related ~probe)
  in
  let words = rankings.literal in
  let+ scores =
    match Fts5_query.matching words with
    | None -> Hashtbl.clear raw; Ok raw
    | Some expression when (excluded || words.indexed <> plan.indexed)
                            && Hashtbl.length raw > 0 ->
      reader_scores documents expression
    | Some _ -> Ok raw
  in
  let scan = Fts5_query.scan rankings in
  Hashtbl.iter (fun key (row, subject) ->
    let full_text = Hashtbl.find_opt scores key in
    if Option.is_some full_text || words.counted <> [] || Option.is_some rankings.related then (
      Fts5_query.observe scan ~full_text ~columns:[row.title; row.body; row.facets] (fun () ->
        let text = searchable row in
        let complete = List.for_all (String_util.Memory_term.contains_ci text) terms in
        fun ~score -> { row; subject; score; complete })))
    documents;
  Fts5_query.scored scan ~make:(fun finish ~score -> finish ~score)
    ~key:(fun hit -> hit.row.kind, hit.row.id) ~compare:compare_hits
;;

type page =
  { terms : Terms.t
  ; hits : hit list
  ; total_matches : int
  ; all_terms_count : int option
  }

let find ~reads_keeper ~base_path ~query ~limit =
  let limit = Int.max 0 (Int.min max_limit limit) in
  let query = Terms.world query in
  let terms = query.words in
  let count n = if query.shortened then None else Some n in
  let empty = { terms = query; hits = []; total_matches = 0; all_terms_count = count 0 } in
  match Fts5_query.words terms with
  | None -> Ok empty
  | Some words ->
    let* documents = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      World_memory_db.read ~base_path (collect ~reads_keeper ~include_links:(limit > 0) words))
    in
    match documents with
    | None -> Ok empty
    | Some (corpus, links) ->
      (* The file and transaction have been closed. Return to the submitter
         before scheduling the CPU work. A submit nested in the I/O job
         would just run inline at its I/O weight. *)
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        let* hits = rank words terms corpus in
        let complete = List.fold_left (fun n row -> if row.complete then n + 1 else n) 0 hits in
        let selected = List.take limit hits in
        let facts = List.filter_map (fun hit ->
          match hit.subject with
          | Shared_fact fact -> Some fact
          | Resource _ -> None) selected in
        let+ conflicting_ids = World_memory_view.search_conflicting_ids ~selected:facts links in
        { terms = query
        ; hits = List.map (project query ~conflicting_ids) selected
        ; total_matches = List.length hits
        ; all_terms_count = count complete
        })
;;

(* Experiment only. The alternate path comes from the direct parent
   3cc35035a85, with the same scoring and document functions as find. *)
module Before = struct
  module World_memory_rows = struct
    open World_memory_db
    let facts = World_memory_rows.facts
    let index = World_memory_rows.index
    let known = World_memory_rows.known

    let edge_columns = "from_fact_id, to_fact_id, kind, reason, created_seq"

    let edge_of_row stmt =
      let text = Sqlite3.column_text stmt in
      let+ kind = text 2 |> known ~what:"edge kind" edge_kind_of_string in
      { from_fact_id = text 0
      ; to_fact_id = text 1
      ; kind
      ; reason = text 3
      ; created_seq = Sqlite3.column_int stmt 4
      }
    ;;

    let collect_edges ?fact_id db ~visible =
      let module Ids = Set_util.StringSet in
      let of_the_fact, values =
        match fact_id with
        | None -> "", []
        | Some id -> "WHERE from_fact_id = ?1 OR to_fact_id = ?1", [ Sqlite3.Data.TEXT id ]
      in
      let+ rows, damaged = Sql.fold db ~operation:"read the edges"
        (Printf.sprintf "SELECT %s FROM world_edges %s ORDER BY created_seq, from_fact_id"
           edge_columns of_the_fact)
        values ~init:([], Ids.empty) (fun ((rows, damaged) as acc) stmt ->
          let from_fact_id = Sqlite3.column_text stmt 0 and to_fact_id = Sqlite3.column_text stmt 1 in
          (* Old writers admitted self-links. Keep them readable by storage
             checks without counting them as a second fact or rewriting data. *)
          if not (visible from_fact_id && visible to_fact_id)
             || Result.is_error (check_edge_endpoints ~from_fact_id ~to_fact_id)
          then Ok acc
          else match edge_of_row stmt with
            | Ok edge -> Ok (edge :: rows, damaged)
            | Error (Invalid_state _) -> Ok (rows, Ids.add from_fact_id (Ids.add to_fact_id damaged))
            | Error (Db_unavailable _ as error) -> Error error)
      in
      List.rev rows, damaged
    ;;

    let search_edges db ~visible = collect_edges db ~visible
  end

  module World_memory_view = struct
    module Ids = Set_util.StringSet
    let contradictions = World_memory_view.contradictions

    let conflicting_ids ~facts edges =
      let module Map = Set_util.StringMap in
      let add id peer =
        Map.update id (fun previous ->
          Some (Ids.add peer (Option.value previous ~default:Ids.empty)))
      in
      let peers =
        List.fold_left (fun map (edge : world_edge) ->
          map |> add edge.from_fact_id edge.to_fact_id |> add edge.to_fact_id edge.from_fact_id)
          Map.empty (contradictions ~facts edges)
      in
      fun (fact : world_fact) ->
        Option.fold ~none:[] ~some:Ids.elements (Map.find_opt fact.fact_id peers)
    ;;
  end

  let visible_subject ~reads_keeper db =
    let module Map = Set_util.StringMap in
    let* facts = World_memory_rows.facts ~include_inactive:false db in
    let* entries = World_memory_rows.index db in
    let { World_memory_snapshot.visible_facts; visible_entries } =
      World_memory_snapshot.visible ~reads_keeper ~facts ~entries
    in
    let facts = List.fold_left (fun acc (f : world_fact) -> Map.add f.fact_id f acc)
        Map.empty visible_facts
    and entries = List.fold_left (fun acc (e : index_entry) -> Map.add e.entry_id e acc)
        Map.empty visible_entries in
    let+ edges, damaged = match visible_facts with
      | [] | [_] -> Ok ([], Set_util.StringSet.empty)
      | _ :: _ :: _ -> World_memory_rows.search_edges db ~visible:(fun id -> Map.mem id facts)
    in
    let lookup kind id =
      match kind with
      | Fts_world_fact -> Map.find_opt id facts |> Option.map (fun fact -> Shared_fact fact)
      | Fts_indexed _ -> Map.find_opt id entries |> Option.map (fun entry -> Resource entry)
    in
    lookup, World_memory_view.conflicting_ids ~facts:visible_facts edges, damaged
  ;;

  let collect ~reads_keeper words db =
    let* visible, conflicting_ids, damaged = visible_subject ~reads_keeper db in
    let sql, bindings = statement words in
    let documents = Hashtbl.create default_limit in
    let scores = Hashtbl.create default_limit in
    let* physical =
      Sql.fold db ~operation:"search" sql bindings ~init:0 (fun count stmt ->
        let* score = score_of_row stmt in
        let skip = Ok (count + 1) in
        let problem cause =
          if Option.is_some score || words.counted <> [] then invalid_row stmt cause else skip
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
    Ok ((documents, scores, physical <> Hashtbl.length documents), conflicting_ids, damaged)
  ;;

  let find ~reads_keeper ~base_path ~query ~limit =
    let query = Terms.world query in
    let terms = query.words in
    let count n = if query.shortened then None else Some n in
    let empty = { terms = query; hits = []; total_matches = 0; all_terms_count = count 0 } in
    match Fts5_query.words terms with
    | None -> Ok empty
    | Some words ->
      let* documents = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        World_memory_db.read ~base_path (collect ~reads_keeper words))
      in
      match documents with
      | None -> Ok empty
      | Some (corpus, conflicting_ids, damaged) ->
        (* The file and transaction have been closed. Return to the submitter
           before scheduling the CPU work. A submit nested in the I/O job
           would just run inline at its I/O weight. *)
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          let* hits = rank words terms corpus in
          let complete = List.fold_left (fun n row -> if row.complete then n + 1 else n) 0 hits in
          let selected = List.take (Int.max 0 (Int.min max_limit limit)) hits in
          let affected hit =
            match hit.subject with
            | Shared_fact fact -> Set_util.StringSet.mem fact.fact_id damaged
            | Resource _ -> false
          in
          if List.exists affected selected
          then Error (World_memory_db.Invalid_state "Cannot verify a returned World fact's links.")
          else
            Ok { terms = query
               ; hits = List.map (project query ~conflicting_ids) selected
               ; total_matches = List.length hits
               ; all_terms_count = count complete
               })
  ;;
end
