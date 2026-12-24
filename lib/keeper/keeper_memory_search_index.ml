(* Lexical ranking of memory texts.
   The SQLite plumbing follows [Keeper_capability_search]; see the interface
   for what the ranking is and is not. *)

type error = Index_unavailable of string
type batch_stats = { index_builds : int; indexed_rows : int; queries_executed : int }

let error_to_string (Index_unavailable detail) = detail
open Result.Syntax

let sqlite_error db operation =
  Index_unavailable
    (Printf.sprintf
       "%s: %s (%s)"
       operation
       (Sqlite3.errmsg db)
       (Sqlite3.Rc.to_string (Sqlite3.errcode db)))
;;

let check db operation rc = if Sqlite3.Rc.is_success rc then Ok () else Error (sqlite_error db operation)

(* Statements are finalized and the database closed whatever the body did,
   and an exception from the body goes on unchanged. A step error is already
   the body's result, and SQLite destroys the statement even when finalize
   repeats that error, so a cleanup failure does not replace the result; it
   is written to the log instead. *)
let log_cleanup what outcome = Log.Keeper.warn "memory search index: %s failed: %s" what outcome

let with_statement db sql f =
  match Sqlite3.prepare db sql with
  | exception Sqlite3.Error detail -> Error (Index_unavailable detail)
  | statement ->
    Fun.protect
      ~finally:(fun () ->
        match Sqlite3.finalize statement with
        | rc when Sqlite3.Rc.is_success rc -> ()
        | rc -> log_cleanup "finalize" (Sqlite3.Rc.to_string rc)
        | exception Sqlite3.Error detail -> log_cleanup "finalize" detail)
      (fun () -> f statement)
;;

let with_database db f =
  Fun.protect
    ~finally:(fun () ->
      match Sqlite3.db_close db with
      | true -> ()
      | false -> log_cleanup "close" (Sqlite3.errmsg db)
      | exception Sqlite3.Error detail -> log_cleanup "close" detail)
    (fun () -> f db)
;;

(* Every term >= 3 UTF-8 code points becomes one FTS5 trigram string (a double
   quote inside it doubled), joined by OR. Shorter terms (< 3 code points)
   cannot match FTS5 trigrams, and both indexes judge them in OCaml with
   [String_util.contains_query_term_ci]: the transient index once per term and
   index ([short_term_rows]), the persistent index over the Keeper's rows on
   each query. *)
let utf8_char_count s =
  let count = ref 0 in
  String.iter
    (fun c -> if Char.code c land 0xc0 <> 0x80 then incr count)
    s;
  !count
;;

type compiled_query =
  { trigram_expr : string option
  ; short_terms : string list
  }

let compile_query query =
  match String_util.query_tokens query with
  | [] -> None
  | terms ->
    let trigram_terms, short_terms =
      List.partition (fun term -> utf8_char_count term >= 3) terms
    in
    let trigram_expr =
      match trigram_terms with
      | [] -> None
      | _ :: _ ->
        let quote term =
          let buffer = Buffer.create (String.length term + 2) in
          Buffer.add_char buffer '"';
          String.iter
            (fun c ->
               if Char.equal c '"' then Buffer.add_string buffer "\"\"" else Buffer.add_char buffer c)
            term;
          Buffer.add_char buffer '"';
          Buffer.contents buffer
        in
        Some (String.concat " OR " (List.map quote trigram_terms))
    in
    Some { trigram_expr; short_terms }
;;

let populate db texts =
  with_statement db "INSERT INTO memory_search(ordinal, owner, claim) VALUES (?, ?, ?)" (fun statement ->
    let rec loop ordinal = function
      | [] -> Ok ()
      | (owner, text) :: rest ->
        let* () =
          check db "bind memory ordinal"
            (Sqlite3.bind statement 1 (Sqlite3.Data.INT (Int64.of_int ordinal)))
        in
        let* () = check db "bind memory owner" (Sqlite3.bind statement 2 (Sqlite3.Data.TEXT owner)) in
        let* () = check db "bind memory text" (Sqlite3.bind statement 3 (Sqlite3.Data.TEXT text)) in
        (match Sqlite3.step statement with
         | Sqlite3.Rc.DONE ->
           let* () = check db "reset memory insert" (Sqlite3.reset statement) in
           loop (ordinal + 1) rest
         | Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM
         | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM
         | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT
         | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL
         | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT
         | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH
         | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.ROW
         | Sqlite3.Rc.UNKNOWN _ -> Error (sqlite_error db "insert memory text"))
    in
    loop 0 texts)
;;

(* The rows one query may return. [Excluding] leaves out one owner's rows and
   keeps the best [limit] of the rest; the owner and the limit come together. *)
type row_filter =
  | All_rows
  | Excluding of { owner : string; limit : int }

let count_short_term_hits claim short_terms =
  List.fold_left
    (fun acc term -> if String_util.contains_query_term_ci claim term then acc + 1 else acc)
    0
    short_terms
;;

let compare_hit (oa, sa) (ob, sb) =
  match Float.compare sa sb with
  | 0 -> Int.compare oa ob
  | c -> c
;;

let take_prefix limit items =
  let rec loop acc left = function
    | [] -> List.rev acc
    | _ when left <= 0 -> List.rev acc
    | x :: rest -> loop (x :: acc) (left - 1) rest
  in
  loop [] limit items
;;

let column_opt_double statement col =
  match Sqlite3.column statement col with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.FLOAT value -> Ok (Some value)
  | Sqlite3.Data.INT value -> Ok (Some (Int64.to_float value))
  | Sqlite3.Data.NONE | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _ ->
    Error (Index_unavailable "memory index returned non-numeric BM25 score")
;;

(* The rows a mixed query (trigram terms and short terms) takes from
   MATCH, as the CTE [f] with columns [rowid] and [score], to be LEFT JOINed on
   [rowid]. As a plain [LEFT JOIN (SELECT ... MATCH ...)] SQLite 3.53/3.54
   plans [SCAN m] then [SCAN <table> ... =M LEFT-JOIN]: it pushes [rowid = ?]
   into FTS5 and runs the whole MATCH again for every outer row, so one query
   costs rows times one full-text search (#57194). MATERIALIZED runs it once
   into an ephemeral table (https://sqlite.org/lang_with.html §4, SQLite
   3.35.0+; masc already needs 3.37.0+ for its STRICT tables). *)
let matched_once ~table ~match_param =
  Printf.sprintf
    "WITH f AS MATERIALIZED (SELECT rowid, bm25(%s) AS score FROM %s WHERE %s MATCH ?%d) "
    table
    table
    table
    match_param
;;

(* One or two adjacent code points of a text, ASCII letters in lower case,
   packed in one int so that walking a text allocates nothing. *)
module Short_gram = struct
  type t = int

  let code_point_bits = 21
  let no_code_point = Uchar.to_int Uchar.max + 1
  let pair first second = (first lsl code_point_bits) lor second
  let single code = pair code no_code_point

  let code decoded =
    let code = Uchar.to_int (Uchar.utf_decode_uchar decoded) in
    if code < 0x80 then Char.code (Char.lowercase_ascii (Char.chr code)) else code
  ;;

  (* Every gram of [text], as often as it occurs. Bytes that are not UTF-8
     belong to no gram and separate the code points around them. *)
  let iter f text =
    let length = String.length text in
    let rec from at previous =
      if at < length
      then (
        let decoded = String.get_utf_8_uchar text at in
        let next = at + Uchar.utf_decode_length decoded in
        if Uchar.utf_decode_is_valid decoded
        then (
          let code = code decoded in
          f (single code);
          if previous <> no_code_point then f (pair previous code);
          from next code)
        else from next no_code_point)
    in
    from 0 no_code_point
  ;;

  (* The gram a text must have to hold [term]. [None] when [term] is not
     exactly one or two code points of valid UTF-8. *)
  let of_term term =
    let length = String.length term in
    let code_at at =
      if at >= length
      then None
      else (
        let decoded = String.get_utf_8_uchar term at in
        if Uchar.utf_decode_is_valid decoded
        then Some (code decoded, at + Uchar.utf_decode_length decoded)
        else None)
    in
    match code_at 0 with
    | None -> None
    | Some (first, next) when next = length -> Some (single first)
    | Some (first, next) ->
      (match code_at next with
       | Some (second, stop) when stop = length -> Some (pair first second)
       | Some _ | None -> None)
  ;;

  module Table = Hashtbl.Make (struct
      type nonrec t = t

      let equal = Int.equal
      let hash gram = gram lxor (gram lsr code_point_bits)
    end)
end

(* Which rows each short query term hits, kept for the life of one in-memory
   index (RFC curator-ranks-each-short-term-once). A term shorter than three
   code points cannot match FTS5 trigrams, so it is compared with the claims
   here. The curator ranks many queries against one index and the same short
   terms recur across them, so each term is looked up once and every later
   query that holds it reads the rows. The judgement is always
   [String_util.contains_query_term_ci], which ignores ASCII case, so the table
   is keyed by the lower-case term. The jobs that use one index run one after
   another on the domain pool, so the table is never written by two at once. *)
type short_term_rows =
  { claims : string array
  ; owners : string array
  ; rows_of_term : (string, int array) Hashtbl.t
  }

let short_term_rows texts =
  { claims = Array.of_list (List.map snd texts)
  ; owners = Array.of_list (List.map fst texts)
  ; rows_of_term = Hashtbl.create 1024
  }
;;

type sought_term =
  { term : string
  ; mutable judged : int  (** the last ordinal compared with [term] *)
  ; mutable rows_rev : int list
  }

(* Find the rows of every term not looked up yet in one walk over the claims.
   A claim can hold a term only if it has the term's gram, so only those claims
   are judged. Comparing each new term with each claim instead read the whole
   index once per term: about 1,200 terms for a batch of 128 facts. A term
   without a gram is left to [rows_holding]. *)
let look_up_together memo terms =
  let sought = Short_gram.Table.create 256 in
  List.iter
    (fun term ->
       let term = String.lowercase_ascii term in
       if not (Hashtbl.mem memo.rows_of_term term)
       then
         Option.iter
           (fun gram ->
              Short_gram.Table.replace sought gram { term; judged = -1; rows_rev = [] })
           (Short_gram.of_term term))
    terms;
  if Short_gram.Table.length sought > 0
  then (
    Array.iteri
      (fun ordinal claim ->
         Short_gram.iter
           (fun gram ->
              match Short_gram.Table.find_opt sought gram with
              | Some entry when entry.judged < ordinal ->
                entry.judged <- ordinal;
                if String_util.contains_query_term_ci claim entry.term
                then entry.rows_rev <- ordinal :: entry.rows_rev
              | Some _ | None -> ())
           claim)
      memo.claims;
    Short_gram.Table.iter
      (fun _ entry ->
         Hashtbl.replace memo.rows_of_term entry.term (Array.of_list (List.rev entry.rows_rev)))
      sought)
;;

(* The ordinals whose claim holds [term], ascending. *)
let rows_holding memo term =
  let term = String.lowercase_ascii term in
  match Hashtbl.find_opt memo.rows_of_term term with
  | Some rows -> rows
  | None ->
    let rows = ref [] in
    for ordinal = Array.length memo.claims - 1 downto 0 do
      if String_util.contains_query_term_ci memo.claims.(ordinal) term
      then rows := ordinal :: !rows
    done;
    let rows = Array.of_list !rows in
    Hashtbl.replace memo.rows_of_term term rows;
    rows
;;

(* Every row one statement returns, as (ordinal, BM25 score). *)
let select_scored db ~count ~sql ~bind =
  with_statement db sql (fun statement ->
    let* () = bind statement in
    let rec rows acc =
      match Sqlite3.step statement with
      | exception Sqlite3.Error detail -> Error (Index_unavailable ("search memory: " ^ detail))
      | Sqlite3.Rc.ROW ->
        let ordinal = Sqlite3.column_int statement 0 in
        if ordinal < 0 || ordinal >= count
        then Error (Index_unavailable "memory index returned an ordinal outside its input")
        else rows ((ordinal, Sqlite3.column_double statement 1) :: acc)
      | Sqlite3.Rc.DONE -> Ok (List.rev acc)
      | Sqlite3.Rc.OK | Sqlite3.Rc.ERROR | Sqlite3.Rc.INTERNAL | Sqlite3.Rc.PERM
      | Sqlite3.Rc.ABORT | Sqlite3.Rc.BUSY | Sqlite3.Rc.LOCKED | Sqlite3.Rc.NOMEM
      | Sqlite3.Rc.READONLY | Sqlite3.Rc.INTERRUPT | Sqlite3.Rc.IOERR | Sqlite3.Rc.CORRUPT
      | Sqlite3.Rc.NOTFOUND | Sqlite3.Rc.FULL | Sqlite3.Rc.CANTOPEN | Sqlite3.Rc.PROTOCOL
      | Sqlite3.Rc.EMPTY | Sqlite3.Rc.SCHEMA | Sqlite3.Rc.TOOBIG | Sqlite3.Rc.CONSTRAINT
      | Sqlite3.Rc.MISMATCH | Sqlite3.Rc.MISUSE | Sqlite3.Rc.NOFLS | Sqlite3.Rc.AUTH
      | Sqlite3.Rc.FORMAT | Sqlite3.Rc.RANGE | Sqlite3.Rc.NOTADB | Sqlite3.Rc.UNKNOWN _ ->
        Error (sqlite_error db "search memory")
    in
    rows [])
;;

let search db ~(memo : short_term_rows) ~filter compiled =
  let count = Array.length memo.claims in
  let bind_query statement expression =
    check db "bind memory query" (Sqlite3.bind statement 1 (Sqlite3.Data.TEXT expression))
  in
  match compiled.trigram_expr, compiled.short_terms with
  | None, [] -> Error (Index_unavailable "empty search query")
  | Some expression, [] ->
    (match filter with
     | All_rows ->
       select_scored db ~count
         ~sql:
           "SELECT ordinal, bm25(memory_search) FROM memory_search WHERE memory_search MATCH ?1 \
            ORDER BY bm25(memory_search), ordinal"
         ~bind:(fun statement -> bind_query statement expression)
     | Excluding { owner; limit } ->
       select_scored db ~count
         ~sql:
           "SELECT ordinal, bm25(memory_search) FROM memory_search WHERE memory_search MATCH ?1 \
            AND owner != ?2 ORDER BY bm25(memory_search), ordinal LIMIT ?3"
         ~bind:(fun statement ->
           let* () = bind_query statement expression in
           let* () =
             check db "bind excluded memory owner" (Sqlite3.bind statement 2 (Sqlite3.Data.TEXT owner))
           in
           check
             db
             "bind memory result limit"
             (Sqlite3.bind statement 3 (Sqlite3.Data.INT (Int64.of_int limit)))))
  | trigram_expr, (_ :: _ as short_terms) ->
    (* A row stays when the trigram terms match it or a short term hits it.
       Its score is the BM25 score (0 without a match) minus the short hits;
       a term the query holds twice counts twice. *)
    let* matched =
      match trigram_expr with
      | None -> Ok []
      | Some expression ->
        select_scored db ~count
          ~sql:"SELECT ordinal, bm25(memory_search) FROM memory_search WHERE memory_search MATCH ?1"
          ~bind:(fun statement -> bind_query statement expression)
    in
    let short_hits = Array.make count 0 in
    List.iter
      (fun term ->
         Array.iter (fun ordinal -> short_hits.(ordinal) <- short_hits.(ordinal) + 1) (rows_holding memo term))
      short_terms;
    let trigram_score = Array.make count None in
    List.iter (fun (ordinal, score) -> trigram_score.(ordinal) <- Some score) matched;
    let kept ordinal =
      match filter with
      | All_rows -> true
      | Excluding { owner; limit = (_ : int) } -> not (String.equal memo.owners.(ordinal) owner)
    in
    let hits = ref [] in
    for ordinal = count - 1 downto 0 do
      if kept ordinal
      then (
        match trigram_score.(ordinal), short_hits.(ordinal) with
        | None, 0 -> ()
        | Some score, hits_here -> hits := (ordinal, score -. float_of_int hits_here) :: !hits
        | None, hits_here -> hits := (ordinal, -.float_of_int hits_here) :: !hits)
    done;
    let sorted = List.sort compare_hit !hits in
    Ok
      (match filter with
       | All_rows -> sorted
       | Excluding { owner = (_ : string); limit } -> take_prefix limit sorted)
;;

let create_table db texts =
  let* () =
    match
      Sqlite3.exec
        db
        "CREATE VIRTUAL TABLE memory_search USING \
         fts5(ordinal UNINDEXED, owner UNINDEXED, claim, tokenize='trigram')"
    with
    | rc when Sqlite3.Rc.is_success rc -> Ok ()
    | _ -> Error (sqlite_error db "create memory search index")
  in
  populate db texts
;;

let no_work = { index_builds = 0; indexed_rows = 0; queries_executed = 0 }

let rank_many_with ~queries ~texts_of rows =
  let compiled = List.map (fun (filter, query) -> filter, compile_query query) queries in
  match rows, List.exists (fun (_, plan) -> Option.is_some plan) compiled with
  | [], _ | _, false -> Ok (List.map (fun _ -> []) queries, no_work)
  | _ :: _, true ->
    (* Building and querying the table is one SQLite call per row, and a
       caller's fiber cannot yield inside it. The workspace curator ranks the
       whole workspace ledger: on domain 0 that held the server's HTTP answers
       and logs for tens of seconds (2026-10-07). *)
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
    let texts = texts_of rows in
    let memo = short_term_rows texts in
    (try
       with_database (Sqlite3.db_open ":memory:") (fun db ->
         let* () = create_table db texts in
         let rec search_all results executed = function
           | [] ->
             Ok
               ( List.rev results
               , { index_builds = 1; indexed_rows = Array.length memo.claims; queries_executed = executed }
               )
           | (_, None) :: rest -> search_all ([] :: results) executed rest
           | (filter, Some plan) :: rest ->
             let* ranked = search db ~memo ~filter plan in
             search_all (ranked :: results) (executed + 1) rest
         in
         search_all [] 0 compiled)
     with
     | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error (Index_unavailable detail))
;;

let rank_many_by ~queries ~claim_of rows =
  let queries = List.map (fun query -> All_rows, query) queries in
  let texts_of rows = List.map (fun row -> "", claim_of row) rows in
  let* ranked, _ = rank_many_with ~queries ~texts_of rows in
  Ok ranked
;;

let rank_many ~queries texts = rank_many_by ~queries ~claim_of:Fun.id texts

let rank_many_excluding_owners ~queries ~texts ~max_results =
  if max_results < 0 then Error (Index_unavailable "negative result limit")
  else if max_results = 0 then Ok (List.map (fun _ -> []) queries, no_work)
  else
    rank_many_with
      ~queries:(List.map (fun (owner, query) -> Excluding { owner; limit = max_results }, query) queries)
      ~texts_of:Fun.id texts
;;

let close_table db =
  match Sqlite3.db_close db with
  | true -> ()
  | false -> log_cleanup "close" (Sqlite3.errmsg db)
  | exception Sqlite3.Error detail -> log_cleanup "close" detail
;;

let close_db_in_pool db =
  let run () =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> close_table db)
  in
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> run ()
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect run
;;

(* The table is built on the first [rank] that has work and serves every
   later one. Each build, each [rank], and closing the database run on the
   domain pool when the caller is an Eio fiber, like [rank_many_with]; the jobs
   run one after another, so the database is never used by two at once and
   [Sqlite3.db_close] never runs on the caller's Eio scheduler domain. *)
type memory_db_handoff =
  | Handoff_pending
  | Handoff_ready of Sqlite3.db
  | Handoff_cancelled

let with_excluding_owners ~texts ~max_results f =
  let memo = short_term_rows texts in
  let opened = ref None in
  let stats = ref no_work in
  let table () =
    match !opened with
    | Some db -> Ok db
    | None ->
      let handoff = Atomic.make Handoff_pending in
      let build_result =
        try
          Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            match Sqlite3.db_open ":memory:" with
            | exception Sqlite3.Error detail -> Error (Index_unavailable detail)
            | db ->
              (match create_table db texts with
               | Ok () ->
                 if Atomic.compare_and_set handoff Handoff_pending (Handoff_ready db)
                 then Ok db
                 else (
                   close_table db;
                   Error (Index_unavailable "memory index build cancelled"))
               | Error error -> close_table db; Error error
               | exception Sqlite3.Error detail -> close_table db; Error (Index_unavailable detail)))
        with exn ->
          let bt = Printexc.get_raw_backtrace () in
          (match Atomic.exchange handoff Handoff_cancelled with
           | Handoff_ready db -> close_db_in_pool db
           | Handoff_pending | Handoff_cancelled -> ());
          Printexc.raise_with_backtrace exn bt
      in
      let* db = build_result in
      opened := Some db;
      stats := { !stats with index_builds = !stats.index_builds + 1;
                             indexed_rows = !stats.indexed_rows + Array.length memo.claims };
      Ok db
  in
  let rank queries =
    let compiled = List.map (fun (owner, query) -> owner, compile_query query) queries in
    if max_results < 0 then Error (Index_unavailable "negative result limit")
    else if max_results = 0 || texts = [] || not (List.exists (fun (_, p) -> Option.is_some p) compiled)
    then Ok (List.map (fun _ -> []) queries)
    else
      let* db = table () in
      let* results, executed =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          look_up_together memo
            (List.concat_map
               (fun (_, plan) ->
                  Option.fold ~none:[] ~some:(fun plan -> plan.short_terms) plan)
               compiled);
          let rec search_all results executed = function
            | [] -> Ok (List.rev results, executed)
            | (_, None) :: rest -> search_all ([] :: results) executed rest
            | (owner, Some plan) :: rest ->
              let* ranked =
                search
                  db
                  ~memo
                  ~filter:(Excluding { owner; limit = max_results })
                  plan
              in
              search_all (ranked :: results) (executed + 1) rest
          in
          try search_all [] 0 compiled with Sqlite3.Error detail -> Error (Index_unavailable detail))
      in
      stats := { !stats with queries_executed = !stats.queries_executed + executed };
      Ok results
  in
  let value =
    Fun.protect
      ~finally:(fun () -> Option.iter close_db_in_pool !opened; opened := None)
      (fun () -> f ~rank)
  in
  value, !stats
;;

let rank_by ~query ~claim_of rows =
  let* results = rank_many_by ~queries:[query] ~claim_of rows in
  match results with
  | [result] -> Ok result
  | [] | _ :: _ :: _ -> Error (Index_unavailable "memory index returned an invalid query count")
;;

let rank ~query texts = rank_by ~query ~claim_of:Fun.id texts

(* --- Persistent Per-Keeper SQLite WAL FTS5 Index --- *)

type persistent_hit =
  { memory_id : string
  ; claim : string
  ; category : string
  ; score : float
  }

let db_suffix = ".memory_fts.db"

let db_path ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ db_suffix)
;;

let exec_ok db op sql =
  let rc = Sqlite3.exec db sql in
  if Sqlite3.Rc.is_success rc then Ok () else Error (sqlite_error db op)
;;

let step_done db op stmt =
  let rc = Sqlite3.step stmt in
  if rc = Sqlite3.Rc.DONE then Ok () else Error (sqlite_error db op)
;;

let persistent_schema_initialized db =
  with_statement db
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'keeper_memory_fts' LIMIT 1"
    (fun stmt ->
       let rc = Sqlite3.step stmt in
       if rc = Sqlite3.Rc.ROW
       then Ok true
       else if rc = Sqlite3.Rc.DONE
       then Ok false
       else Error (sqlite_error db "check persistent fts schema"))
;;

(* The writer creates this file with this journal and readers open it with it. *)
let sqlite_journal = Sqlite_file.Wal

let init_persistent_schema db =
  let* () = exec_ok db "pragma busy_timeout" "PRAGMA busy_timeout=5000;" in
  let* () = exec_ok db "pragma synchronous" "PRAGMA synchronous=NORMAL;" in
  let* ready = persistent_schema_initialized db in
  if ready
  then Ok ()
  else (
    (* auto_vacuum must be set before the first table is created so SQLite
       persists INCREMENTAL (2) in the header; on an already populated database
       this pragma is a silent no-op. *)
    let* () = exec_ok db "pragma auto_vacuum" "PRAGMA auto_vacuum=INCREMENTAL;" in
    let* () =
      Sqlite_file.set_journal db sqlite_journal
      |> Result.map_error (fun error ->
        Index_unavailable ("pragma journal_mode: " ^ Sqlite_file.journal_error_to_string error))
    in
    let* () =
      exec_ok db "create fts_meta"
        "CREATE TABLE IF NOT EXISTS fts_meta (\
           id INTEGER PRIMARY KEY CHECK (id = 1),\
           revision INTEGER NOT NULL,\
           content_sha256 TEXT NOT NULL\
         );"
    in
    exec_ok db "create persistent fts5"
      "CREATE VIRTUAL TABLE IF NOT EXISTS keeper_memory_fts USING \
       fts5(ordinal UNINDEXED, memory_id UNINDEXED, category UNINDEXED, claim, tokenize='trigram');")
;;

let facts_content_sha256 (facts : Keeper_memory_os_types.fact list) =
  let ctx = Agent_core_sha256.init () in
  let ctx =
    List.fold_left
      (fun ctx (fact : Keeper_memory_os_types.fact) ->
         let line =
           Printf.sprintf "%s|%s|%s\n"
             (Keeper_memory_os_types.memory_id fact)
             (Keeper_memory_os_types.category_to_string fact.category)
             fact.claim
         in
         Agent_core_sha256.feed_string ctx line)
      ctx
      facts
  in
  Agent_core_sha256.get ctx |> Agent_core_sha256.to_hex
;;

let read_stored_meta db =
  with_statement db "SELECT revision, content_sha256 FROM fts_meta WHERE id = 1" (fun stmt ->
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW
    then Ok (Some (Sqlite3.column_int stmt 0, Sqlite3.column_text stmt 1))
    else if rc = Sqlite3.Rc.DONE
    then Ok None
    else Error (sqlite_error db "read fts_meta"))
;;

let with_transaction db ~begin_op ~begin_sql f =
  let* () = exec_ok db begin_op begin_sql in
  match f () with
  | Ok value ->
    (match exec_ok db "commit" "COMMIT;" with
     | Ok () -> Ok value
     | Error err ->
       ignore (Sqlite3.exec db "ROLLBACK;" : Sqlite3.Rc.t);
       Error err)
  | Error err ->
    ignore (Sqlite3.exec db "ROLLBACK;" : Sqlite3.Rc.t);
    Error err
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    ignore (Sqlite3.exec db "ROLLBACK;" : Sqlite3.Rc.t);
    Printexc.raise_with_backtrace exn bt
;;

let incremental_vacuum_pages = 256
let incremental_vacuum_sql = Printf.sprintf "PRAGMA incremental_vacuum(%d);" incremental_vacuum_pages

let run_post_rebuild_maintenance db ~keeper_id =
  (match exec_ok db "incremental_vacuum" incremental_vacuum_sql with
   | Ok () -> ()
   | Error err ->
     Log.Keeper.debug
       ~keeper_name:keeper_id
       "memory search index incremental_vacuum skipped: %s"
       (error_to_string err));
  match exec_ok db "wal_checkpoint" "PRAGMA wal_checkpoint(PASSIVE);" with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.debug
      ~keeper_name:keeper_id
      "memory search index wal_checkpoint skipped: %s"
      (error_to_string err)
;;

let sync_facts_in_transaction db ?revision ~expected_sha (facts : Keeper_memory_os_types.fact list) =
  let* stored = read_stored_meta db in
  match stored with
  | Some (_, sha) when String.equal sha expected_sha -> Ok (List.length facts, false)
  | (Some _ | None) as prior ->
    let stored_revision =
      match revision, prior with
      | Some rev, _ -> rev
      | None, Some (existing_rev, _) -> existing_rev
      | None, None -> 0
    in
    let* () = exec_ok db "clear fts" "DELETE FROM keeper_memory_fts;" in
    let* count =
      with_statement db
        "INSERT INTO keeper_memory_fts(ordinal, memory_id, category, claim) VALUES (?1, ?2, ?3, ?4)"
        (fun stmt ->
           let rec loop idx = function
             | [] -> Ok idx
             | (fact : Keeper_memory_os_types.fact) :: rest ->
               let* () =
                 check db "bind ordinal"
                   (Sqlite3.bind stmt 1 (Sqlite3.Data.INT (Int64.of_int idx)))
               in
               let* () =
                 check db "bind memory_id"
                   (Sqlite3.bind stmt 2 (Sqlite3.Data.TEXT (Keeper_memory_os_types.memory_id fact)))
               in
               let* () =
                 check db "bind category"
                   (Sqlite3.bind stmt 3
                      (Sqlite3.Data.TEXT (Keeper_memory_os_types.category_to_string fact.category)))
               in
               let* () = check db "bind claim" (Sqlite3.bind stmt 4 (Sqlite3.Data.TEXT fact.claim)) in
               let* () = step_done db "insert fts row" stmt in
               let* () = check db "reset fts insert" (Sqlite3.reset stmt) in
               loop (idx + 1) rest
           in
           loop 0 facts)
    in
    let* () =
      with_statement db
        "INSERT INTO fts_meta(id, revision, content_sha256) VALUES (1, ?1, ?2) \
         ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, content_sha256 = excluded.content_sha256"
        (fun stmt ->
           let* () =
             check db "bind rev" (Sqlite3.bind stmt 1 (Sqlite3.Data.INT (Int64.of_int stored_revision)))
           in
           let* () = check db "bind sha" (Sqlite3.bind stmt 2 (Sqlite3.Data.TEXT expected_sha)) in
           step_done db "upsert fts_meta" stmt)
    in
    Ok (count, true)
;;

let sync_facts_on_db db ~keeper_id ?revision (facts : Keeper_memory_os_types.fact list) =
  let expected_sha = facts_content_sha256 facts in
  let* count, rebuilt =
    with_transaction db ~begin_op:"begin immediate" ~begin_sql:"BEGIN IMMEDIATE;" (fun () ->
      sync_facts_in_transaction db ?revision ~expected_sha facts)
  in
  if rebuilt then run_post_rebuild_maintenance db ~keeper_id;
  Ok count
;;

let ensure_private_file path =
  match
    Unix.openfile
      path
      [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC ]
      0o600
  with
  | fd -> Unix.close fd
  | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ()
;;

let open_persistent_db ~keepers_dir ~keeper_id f =
  let path = db_path ~keepers_dir ~keeper_id in
  let dir = Filename.dirname path in
  match Fs_compat.mkdir_p dir with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Index_unavailable (Printexc.to_string exn))
  | () ->
    (match ensure_private_file path with
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn -> Error (Index_unavailable (Printexc.to_string exn))
     | () ->
       (match Sqlite3.db_open ~mode:`NO_CREATE path with
        | exception Sqlite3.Error detail -> Error (Index_unavailable detail)
        | db ->
          with_database db (fun db ->
            let* () = init_persistent_schema db in
            f db)))
;;

let sync_snapshot ~keepers_dir ~keeper_id (snapshot : Keeper_memory_os_current_types.t) =
  (* The persistent index has no account or conversation scope, so personal
     facts never enter it. Indexing the ordinary projection also keeps the
     stored content hash equal to the one [rank_persistent_for_facts] computes
     from ordinary reads, so its read-only fast path stays valid. *)
  let facts = List.filter Keeper_memory_os_types.is_ordinary snapshot.facts in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    open_persistent_db ~keepers_dir ~keeper_id (fun db ->
      sync_facts_on_db db ~keeper_id ~revision:snapshot.revision facts))
;;

let query_persistent_db db ~query ~limit =
  match compile_query query with
  | None -> Ok []
  | Some compiled when limit <= 0 ->
    let (_ : compiled_query) = compiled in
    Ok []
  | Some compiled ->
    (* A short term (< 3 code points) cannot match FTS5 trigrams. Each row is
       judged in OCaml with [String_util.contains_query_term_ci], the
       judgement the transient index uses (RFC
       curator-ranks-each-short-term-once), so the two indexes answer alike
       for any claim bytes and no query depends on a SQL LIKE expression
       whose depth grows with its terms. *)
    let* sql =
      match compiled.trigram_expr, compiled.short_terms with
      | None, [] -> Error (Index_unavailable "empty search query")
      | Some _, [] ->
        Ok
          "SELECT ordinal, memory_id, category, claim, bm25(keeper_memory_fts) \
           FROM keeper_memory_fts WHERE keeper_memory_fts MATCH ?1 \
           ORDER BY bm25(keeper_memory_fts), ordinal LIMIT ?2"
      | None, _ :: _ ->
        Ok "SELECT ordinal, memory_id, category, claim, NULL FROM keeper_memory_fts ORDER BY ordinal"
      | Some _, _ :: _ ->
        Ok
          (Printf.sprintf
             "%sSELECT m.ordinal, m.memory_id, m.category, m.claim, f.score \
              FROM keeper_memory_fts AS m \
              LEFT JOIN f ON m.rowid = f.rowid"
             (matched_once ~table:"keeper_memory_fts" ~match_param:1))
    in
    with_statement db sql (fun stmt ->
      let* () =
        match compiled.trigram_expr, compiled.short_terms with
        | Some expr, [] ->
          let* () = check db "bind match" (Sqlite3.bind stmt 1 (Sqlite3.Data.TEXT expr)) in
          check db "bind limit" (Sqlite3.bind stmt 2 (Sqlite3.Data.INT (Int64.of_int limit)))
        | None, (_ : string list) -> Ok ()
        | Some expr, _ :: _ -> check db "bind match" (Sqlite3.bind stmt 1 (Sqlite3.Data.TEXT expr))
      in
      let rec collect acc =
        let rc = Sqlite3.step stmt in
        if rc = Sqlite3.Rc.ROW
        then (
          let ordinal = Sqlite3.column_int stmt 0 in
          let memory_id = Sqlite3.column_text stmt 1 in
          let category = Sqlite3.column_text stmt 2 in
          let claim = Sqlite3.column_text stmt 3 in
          match compiled.trigram_expr, compiled.short_terms with
          | _, [] ->
            let score = Sqlite3.column_double stmt 4 in
            collect ((ordinal, { memory_id; claim; category; score }) :: acc)
          | None, short_terms ->
            let short_hits = count_short_term_hits claim short_terms in
            if short_hits > 0
            then
              collect
                ((ordinal, { memory_id; claim; category; score = -.float_of_int short_hits }) :: acc)
            else collect acc
          | Some _, short_terms ->
            let* trigram_score = column_opt_double stmt 4 in
            let short_hits = count_short_term_hits claim short_terms in
            if Option.is_some trigram_score || short_hits > 0
            then (
              let score = Option.value trigram_score ~default:0.0 -. float_of_int short_hits in
              collect ((ordinal, { memory_id; claim; category; score }) :: acc))
            else collect acc)
        else if rc = Sqlite3.Rc.DONE
        then (
          match compiled.short_terms with
          | [] -> Ok (List.rev acc)
          | _ :: _ ->
            let sorted =
              List.sort
                (fun (oa, ha) (ob, hb) ->
                   match Float.compare ha.score hb.score with
                   | 0 -> Int.compare oa ob
                   | c -> c)
                acc
            in
            Ok (take_prefix limit sorted))
        else Error (sqlite_error db "search persistent memory")
      in
      collect [])
;;

(* Opens through Sqlite_file.open_reader with the journal
   the writer sets (#36195). *)
let open_persistent_db_ro ~keepers_dir ~keeper_id f =
  let path = db_path ~keepers_dir ~keeper_id in
  if not (Sys.file_exists path)
  then Ok None
  else (
    match Sqlite_file.open_reader (Sqlite_file.Owned sqlite_journal) path with
    | Error detail -> Error (Index_unavailable detail)
    | Ok db ->
      with_database db (fun db ->
        let* v = f db in
        Ok (Some v)))
;;

let search_persistent ~keepers_dir ~keeper_id ~query ~limit =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* rows_opt =
      open_persistent_db_ro ~keepers_dir ~keeper_id (fun db ->
        query_persistent_db db ~query ~limit)
    in
    match rows_opt with
    | None -> Ok []
    | Some rows -> Ok (List.map snd rows))
;;

let rank_cached_facts ~keepers_dir ~keeper_id ~query (facts : Keeper_memory_os_types.fact list) =
  let expected_sha = facts_content_sha256 facts in
  (* Fast path: pure read-only MVCC query inside a single DEFERRED read
     transaction so [fts_meta] and [keeper_memory_fts] read one consistent
     snapshot (zero write locks, zero rebuilds). *)
  let ro_attempt =
    open_persistent_db_ro ~keepers_dir ~keeper_id (fun db ->
      with_transaction db ~begin_op:"begin deferred" ~begin_sql:"BEGIN DEFERRED;" (fun () ->
        let* stored = read_stored_meta db in
        match stored with
        | Some (_, sha) when String.equal sha expected_sha ->
          let* rows = query_persistent_db db ~query ~limit:(List.length facts) in
          Ok (Some (List.map (fun (ordinal, hit) -> ordinal, hit.score) rows))
        | Some _ | None -> Ok None))
  in
  match ro_attempt with
  | Ok (Some (Some hits)) -> Ok hits
  | Ok (Some None) | Ok None | Error _ ->
    open_persistent_db ~keepers_dir ~keeper_id (fun db ->
      let* hits, rebuilt =
        with_transaction db ~begin_op:"begin immediate" ~begin_sql:"BEGIN IMMEDIATE;" (fun () ->
          let* (_ : int), rebuilt = sync_facts_in_transaction db ~expected_sha facts in
          let* rows = query_persistent_db db ~query ~limit:(List.length facts) in
          Ok (List.map (fun (ordinal, hit) -> ordinal, hit.score) rows, rebuilt))
      in
      if rebuilt then run_post_rebuild_maintenance db ~keeper_id;
      Ok hits)
;;

let rank_persistent_for_facts ~keepers_dir ~keeper_id ~query (facts : Keeper_memory_os_types.fact list) =
  match compile_query query, facts with
  | None, _ | _, [] -> Ok []
  | Some _, _ :: _ ->
    let cached = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      try rank_cached_facts ~keepers_dir ~keeper_id ~query facts with
      | Sqlite3.Error detail | Sqlite3.SqliteError detail -> Error (Index_unavailable detail)) in
    match cached with
    | Ok _ as ranked -> ranked
    | Error cache_error ->
      Log.Keeper.debug ~keeper_name:keeper_id "ranking the supplied memory snapshot after cache failure: %s"
        (error_to_string cache_error);
      Result.map_error (fun transient_error ->
        Index_unavailable (Printf.sprintf "persistent index: %s; transient index: %s"
          (error_to_string cache_error) (error_to_string transient_error)))
        (rank_by ~query ~claim_of:(fun (fact : Keeper_memory_os_types.fact) -> fact.claim) facts)
;;
