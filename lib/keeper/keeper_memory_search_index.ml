(* Lexical ranking of memory texts.
   The SQLite plumbing follows [Keeper_capability_search]; see the interface
   for what the ranking is and is not. *)

type error = Index_unavailable of string
type batch_stats =
  { index_builds : int
  ; indexed_rows : int
  ; queries_executed : int
  ; eligibility_lookups : int
  }

let error_to_string (Index_unavailable detail) = detail
open Result.Syntax

module Vocabulary = Fts5_query.Vocabulary
let vocabulary_result result = Result.map_error (fun detail -> Index_unavailable detail) result

module Sql = Sqlite_statement.Make (struct
    type t = error

    let sqlite ~operation ~detail = Index_unavailable (operation ^ ": " ^ detail)
  end)

(* The database is closed whatever the body did. Its result is already made,
   so a failed close is written to the log. *)
let log_cleanup what outcome = Log.Keeper.warn "memory search index: %s failed: %s" what outcome

let with_database db f =
  Fun.protect
    ~finally:(fun () ->
      match Sqlite3.db_close db with
      | true -> ()
      | false -> log_cleanup "close" (Sqlite3.errmsg db)
      | exception Sqlite3.Error detail -> log_cleanup "close" detail)
    (fun () -> f db)
;;

(* Both indexes judge the short words alike: the transient index once per word
   and index ([short_term_rows]), the persistent index over the Keeper's rows
   on each query. *)
let compile_query query = Fts5_query.words (String_util.query_tokens query)

module Query_key = struct
  type t = (string option * (string * int) list) option

  let of_text text =
    compile_query text |> Option.map (fun (words : Fts5_query.words) ->
      (* Our trigram table is case insensitive. Preserve phrase order
         and multiplicity. For short words use the scorer's exact counts.
         The key is for comparison only, never an expression to execute. *)
      Option.map String.lowercase_ascii (Fts5_query.matching words), Fts5_query.counted_terms words)
  ;;

  let compare : t -> t -> int = Stdlib.compare
end

(* Exclusions change the candidates, never the corpus used by BM25. *)
type row_filter =
  | All_rows
  | Excluding of { owner : string; selected : int; limit : int }

let compare_hit (oa, sa) (ob, sb) =
  match Float.compare sa sb with
  | 0 -> Int.compare oa ob
  | c -> c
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

  (* Visit each occurrence at its original byte offset. Bytes that are
     not UTF-8 separate the code points around them and form no gram. *)
  let iter f text =
    let length = String.length text in
    let rec from at previous previous_at =
      if at < length
      then (
        let decoded = String.get_utf_8_uchar text at in
        let next = at + Uchar.utf_decode_length decoded in
        if Uchar.utf_decode_is_valid decoded
        then (
          let code = code decoded in
          f at (single code);
          if previous <> no_code_point then f previous_at (pair previous code);
          from next code at)
        else from next no_code_point at)
    in
    from 0 no_code_point 0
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

(* Outside sources outlast every subject. Keep already ordered input
   in either direction: reversing a long run of equal scores would
   repeatedly displace the lowest ordinal during the top-k scan. *)
type traversal = Forward | Backward

let compare_lifetime a b =
  match a, b with
  | Some i, Some j -> Int.compare i j
  | Some _, None -> -1
  | None, Some _ -> 1
  | None, None -> 0
;;

let ordered positions direction =
  let rec check i =
    i >= Array.length positions
    || (let c = compare_lifetime positions.(i - 1) positions.(i) in
        (match direction with Forward -> c >= 0 | Backward -> c <= 0) && check (i + 1))
  in
  check 1
;;

(* Matching rows and their term counts for the life of one in-memory
   index (RFC curator-ranks-each-short-term-once). A term shorter than three
   code points cannot match FTS5 trigrams, so it is compared with the claims
   here. The curator ranks many queries against one index and the same short
   terms recur across them, so each term is looked up once and every later
   query that holds it reads the postings. Both paths count the same starts
   with the query token boundaries from String_util. The table
   is keyed by the lower-case term. The jobs that use one index run one after
   another on the domain pool, so the table is never written by two at once. *)
type short_term_rows =
  { claims : string array
  ; owners : string array
  ; positions : int option array
  ; longest_first : traversal option
  ; mutable eligibility_probes : int
  ; mutable lengths : Fts5_query.lengths option
  ; probes : (string, String_util.Memory_term.occurrences) Hashtbl.t
  ; mutable vocabulary_ready : bool
  ; related : (string, string list) Hashtbl.t
  ; related_rows : (string, Fts5_query.posting array) Hashtbl.t
  ; rows_of_term : (string, Fts5_query.posting array) Hashtbl.t
  }

let short_term_rows ~track_remainder ~subject_position texts =
  let positions = Array.init (List.length texts) subject_position in
  { claims = Array.of_list (List.map snd texts)
  ; owners = Array.of_list (List.map fst texts)
  ; positions
  ; longest_first =
      (if not track_remainder then None
       else Some (if ordered positions Forward then Forward else Backward))
  ; eligibility_probes = 0
  ; lengths = None
  ; probes = Hashtbl.create 64
  ; vocabulary_ready = false
  ; related = Hashtbl.create 64
  ; related_rows = Hashtbl.create 64
  ; rows_of_term = Hashtbl.create 1024
  }
;;

(* The serialized rank jobs own this cache and the postings together.
   Long-only queries leave all length calculations to SQLite. *)
let lengths memo =
  match memo.lengths with
  | Some sizes -> sizes
  | None ->
    let sizes = Fts5_query.lengths memo.claims in
    memo.lengths <- Some sizes;
    sizes
;;

type sought_term =
  { term : string
  ; mutable current : int
  ; mutable count : int
  ; mutable rows_rev : Fts5_query.posting list
  }

let save_row entry =
  if entry.count > 0 then
    entry.rows_rev <- { Fts5_query.ordinal = entry.current; frequency = entry.count } :: entry.rows_rev
;;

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
              Short_gram.Table.replace sought gram { term; current = 0; count = 0; rows_rev = [] })
           (Short_gram.of_term term))
    terms;
  if Short_gram.Table.length sought > 0
  then (
    Array.iteri
      (fun ordinal claim ->
         Short_gram.iter
           (fun at gram ->
              match Short_gram.Table.find_opt sought gram with
              | Some entry when String_util.Memory_term.aligned_at claim ~token:entry.term ~at ->
                if entry.current <> ordinal then (
                  save_row entry;
                  entry.current <- ordinal;
                  entry.count <- 0);
                entry.count <- entry.count + 1
              | Some _ | None -> ())
           claim)
      memo.claims;
    Short_gram.Table.iter
      (fun _ entry ->
         save_row entry;
         Hashtbl.replace memo.rows_of_term entry.term (Array.of_list (List.rev entry.rows_rev)))
      sought)
;;

(* The matching claims in ascending ordinal order. *)
let rows_holding memo words term =
  let term = String.lowercase_ascii term in
  match Hashtbl.find_opt memo.rows_of_term term with
  | Some rows -> rows
  | None ->
    let occurrences = Fts5_query.occurrences words ~term in
    let rows = ref [] in
    for ordinal = Array.length memo.claims - 1 downto 0 do
      let frequency = occurrences memo.claims.(ordinal) in
      if frequency > 0 then rows := { Fts5_query.ordinal; frequency } :: !rows
    done;
    let rows = Array.of_list !rows in
    Hashtbl.replace memo.rows_of_term term rows;
    rows
;;

module Remainder = struct
  type t = Empty | Through of int | Outside

  let empty = Empty
  let union a b =
    match a, b with
    | Outside, _ | _, Outside -> Outside
    | Empty, rest | rest, Empty -> rest
    | Through i, Through j -> Through (max i j)
  ;;

  let add rest = function None -> Outside | Some position -> union rest (Through position)
  let has_more ~selected = function
    | Empty -> false
    | Outside -> true
    | Through last -> selected <= last
  ;;
end

type page = { hits : (int * float) list; remainder : Remainder.t }
let complete hits = { hits; remainder = Remainder.empty }

let checked_ordinal ~count row =
  let ordinal = Sqlite3.column_int row 0 in
  if ordinal < 0 || ordinal >= count
  then Error (Index_unavailable "memory index returned an ordinal outside its input")
  else Ok ordinal
;;

(* Every row one statement returns, as (ordinal, BM25 score). *)
let select_scored db ~count sql values =
  Sql.rows db ~operation:"search memory" sql values (fun row ->
    let+ ordinal = checked_ordinal ~count row in
    ordinal, Sqlite3.column_double row 1)
;;

let eligible_rows =
  " FROM memory_search WHERE memory_search MATCH ?1 \
   AND owner != ?2 AND (subject_position IS NULL OR subject_position >= ?3)"
;;

let page_sql =
  "SELECT ordinal, bm25(memory_search)" ^ eligible_rows
  ^ " ORDER BY bm25(memory_search), ordinal LIMIT ?4"
;;

(* A page of k has more exactly while at least k+1 rows qualify. The
   (k+1)st longest-lived match gives the last prefix with more. Only
   check that position if the first unshown hit can leave before the
   page changes. *)
let lifetime_sql =
  let scan order = "SELECT ordinal" ^ eligible_rows ^ " ORDER BY rowid " ^ order ^ " LIMIT 1 OFFSET ?4" in
  let forward = scan "ASC" and backward = scan "DESC" in
  function Forward -> forward | Backward -> backward
;;

let select_page db ~memo ~limit ~bind =
  let count = Array.length memo.claims in
  let depth = match memo.longest_first with None -> limit | Some _ -> min count limit + 1 in
  let* ranked = select_scored db ~count page_sql (bind depth) in
  match memo.longest_first, List.drop limit ranked with
  | None, _ | Some _, [] -> Ok (complete ranked)
  | Some direction, (extra, _) :: _ ->
    let hits = List.take limit ranked in
    let+ remainder =
      match memo.positions.(extra) with
      | None -> Ok Remainder.Outside
      | Some last ->
        let leaves_first (ordinal, _) =
          match memo.positions.(ordinal) with Some pos -> pos <= last | None -> false
        in
        if List.exists leaves_first hits then Ok (Remainder.Through last)
        else (
          memo.eligibility_probes <- memo.eligibility_probes + 1;
          let* witness = Sql.first db ~operation:"check remaining memory matches"
              (lifetime_sql direction) (bind limit) (checked_ordinal ~count) in
          match witness with
          | Some ordinal -> Ok (Remainder.add Remainder.empty memo.positions.(ordinal))
          | None -> Error (Index_unavailable "memory index lost an eligible match"))
    in
    { hits; remainder }
;;

(* Walk only the term's FTS postings. Reuse the decision for every
   subsequent question on this immutable index. If the term needs a
   correction, keep its verified frequencies for the same lifetime. *)
let matching_ordinals db memo expression =
  Sql.rows db ~operation:"check memory term boundaries"
    "SELECT ordinal FROM memory_search WHERE memory_search MATCH ?1"
    [Sqlite3.Data.TEXT expression]
    (checked_ordinal ~count:(Array.length memo.claims))
;;

let frequencies memo words term ordinals =
  let occurrences = Fts5_query.occurrences words ~term in
  let rows = List.filter_map (fun ordinal ->
    let frequency = occurrences memo.claims.(ordinal) in
    if frequency = 0 then None else Some { Fts5_query.ordinal; frequency }) ordinals in
  Array.of_list rows
;;

let probe db memo plan term =
  match Hashtbl.find_opt memo.probes term with
  | Some found -> Ok found
  | None ->
    let inspect = Fts5_query.probe_field ~term in
    let* ordinals = matching_ordinals db memo (Fts5_query.phrase term) in
    let found = List.fold_left (fun seen i -> inspect seen memo.claims.(i))
        String_util.Memory_term.Absent ordinals in
    (match found with
     | Both -> Hashtbl.add memo.rows_of_term term (frequencies memo plan term ordinals)
     | Interior_only -> Hashtbl.replace memo.rows_of_term term [||]
     | Aligned_only | Absent -> ());
    Hashtbl.add memo.probes term found;
    Ok found
;;

let related db memo term =
  match Hashtbl.find_opt memo.related term with
  | Some variants -> Ok variants
  | None ->
    let* () =
      if memo.vocabulary_ready then Ok ()
      else
        let+ () = Sql.transaction db Write (fun () ->
            vocabulary_result (Vocabulary.replace db (Array.to_seq memo.claims))) in
        memo.vocabulary_ready <- true
    in
    let+ variants = vocabulary_result (Vocabulary.related db term) in
    Hashtbl.add memo.related term variants;
    variants
;;

(* Both postings survive across owners and frame cuts. Which rows are
   currently eligible never affects either spelling's document frequency. *)
let related_scores db memo (words : Fts5_query.words) =
  let+ () =
    Set_util.StringMap.fold (fun term variants saved ->
      let* () = saved in
      if Hashtbl.mem memo.related_rows term then Ok ()
      else
        let expression = String.concat " OR " (List.map Fts5_query.phrase variants) in
        let+ ordinals = matching_ordinals db memo expression in
        Hashtbl.add memo.related_rows term (frequencies memo words term ordinals))
      words.forms (Ok ())
  in
  let scores = Array.make (Array.length memo.claims) None in
  Fts5_query.add_counted_scores words ~lengths:(lengths memo)
    ~postings:(Hashtbl.find memo.related_rows) scores;
  scores
;;

let search db ~(memo : short_term_rows) ~filter (words : Fts5_query.words) =
  let count = Array.length memo.claims in
  let* { Fts5_query.literal = words; related } = Fts5_query.for_corpus words ~related:(related db memo)
      ~probe:(probe db memo words) in
  match Fts5_query.matching words, words.counted, related with
  | None, [], None -> Error (Index_unavailable "empty search query")
  | Some expression, [], None ->
    (match filter with
     | All_rows ->
       select_scored db ~count
         "SELECT ordinal, bm25(memory_search) FROM memory_search WHERE memory_search MATCH ?1 \
          ORDER BY bm25(memory_search), ordinal"
         [ Sqlite3.Data.TEXT expression ]
       |> Result.map complete
     | Excluding { owner; selected; limit } ->
       select_page db ~memo ~limit ~bind:(fun depth ->
         [ Sqlite3.Data.TEXT expression
         ; Sqlite3.Data.TEXT owner
         ; Sqlite3.Data.INT (Int64.of_int selected)
         ; Sqlite3.Data.INT (Int64.of_int depth)
         ]))
  | matching, _ :: _, _ | matching, [], Some _ ->
    (* As with the indexed terms, the corpus determines the scores.
       Narrowing a batch changes eligibility, never document frequency. *)
    let* matched =
      match matching with
      | None -> Ok []
      | Some expression ->
        select_scored db ~count
          "SELECT ordinal, bm25(memory_search) FROM memory_search WHERE memory_search MATCH ?1"
          [ Sqlite3.Data.TEXT expression ]
    in
    let scores = Array.make count None in
    List.iter (fun (ordinal, score) -> scores.(ordinal) <- Some score) matched;
    Fts5_query.add_counted_scores words ~lengths:(lengths memo)
      ~postings:(rows_holding memo words) scores;
    let kept ordinal =
      match filter with
      | All_rows -> true
      | Excluding { owner; selected; limit = (_ : int) } ->
        not (String.equal memo.owners.(ordinal) owner)
        && (match memo.positions.(ordinal) with None -> true | Some pos -> pos >= selected)
    in
    let eligible scores =
      let hits = ref [] in
      for ordinal = count - 1 downto 0 do
        match scores.(ordinal) with
        | Some score when kept ordinal -> hits := (ordinal, score) :: !hits
        | None | Some _ -> ()
      done;
      !hits
    in
    let* extra = match related with
      | None -> Ok []
      | Some forms -> Result.map eligible (related_scores db memo forms)
    in
    let sorted = Fts5_query.ordered ~key:fst ~compare:compare_hit (eligible scores) extra in
    let rec observe rest = function
      | [] -> rest
      | (ordinal, _) :: rows ->
        match Remainder.add rest memo.positions.(ordinal) with
        | Outside -> Remainder.Outside
        | (Empty | Through _) as more -> observe more rows
    in
    Ok
      (match filter with
       | All_rows -> complete sorted
       | Excluding { limit; _ } ->
         let hits = List.take limit sorted in
         if Option.is_none memo.longest_first then complete hits
         else { hits; remainder = observe Remainder.empty (List.drop limit sorted) })
;;

(* SQLite assigns ascending rowids in insertion order. Only unordered
   inputs need a permutation. For those, insert subjects in selection
   order, then outside sources. Source identities and ties use [ordinal]. *)
let populate db memo =
  let count = Array.length memo.claims in
  let ordinals =
    match memo.longest_first with
    | None | Some Forward -> Seq.init count Fun.id
    | Some Backward when ordered memo.positions Backward -> Seq.init count Fun.id
    | Some Backward ->
      let order = Array.init count Fun.id in
      let by_position i j = compare_lifetime memo.positions.(i) memo.positions.(j) in
      Array.stable_sort by_position order;
      Array.to_seq order
  in
  Sql.run_each db ~operation:"insert memory text"
    "INSERT INTO memory_search(ordinal, owner, claim, subject_position) VALUES (?1, ?2, ?3, ?4)"
    (Seq.map (fun ordinal ->
       [ Sqlite3.Data.INT (Int64.of_int ordinal)
       ; Sqlite3.Data.TEXT memo.owners.(ordinal)
       ; Sqlite3.Data.TEXT memo.claims.(ordinal)
       ; (match memo.positions.(ordinal) with
          | None -> Sqlite3.Data.NULL
          | Some position -> Sqlite3.Data.INT (Int64.of_int position))
       ]) ordinals)
;;

let create_table db memo =
  let* () =
    Sql.exec db ~operation:"create memory search index"
      "CREATE VIRTUAL TABLE memory_search USING \
       fts5(ordinal UNINDEXED, owner UNINDEXED, claim, subject_position UNINDEXED, tokenize='trigram')"
  in
  populate db memo
;;

let no_work = { index_builds = 0; indexed_rows = 0; queries_executed = 0; eligibility_lookups = 0 }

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
    let memo = short_term_rows ~track_remainder:false ~subject_position:(fun _ -> None) texts in
    (try
       with_database (Sqlite3.db_open ":memory:") (fun db ->
         let* () = create_table db memo in
         let rec search_all results executed = function
           | [] ->
             Ok
               ( List.rev results
               , { no_work with index_builds = 1; indexed_rows = Array.length memo.claims;
                                queries_executed = executed }
               )
           | (_, None) :: rest -> search_all ([] :: results) executed rest
           | (filter, Some plan) :: rest ->
             let* ranked = search db ~memo ~filter plan in
             search_all (ranked.hits :: results) (executed + 1) rest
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
      ~queries:(List.map (fun (owner, query) -> Excluding { owner; selected = 0; limit = max_results }, query) queries)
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

type neighbor_query = { owner : string; text : string; limit : int }

let with_rankings ~track_remainder ~project ~texts ~subject_position f =
  let memo = short_term_rows ~track_remainder ~subject_position texts in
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
              (match create_table db memo with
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
  let rank ~selected ~init ~visit queries =
    let visit acc key page = visit acc key (project page) in
    let compiled =
      List.map (fun (key, { owner; text; limit }) ->
        key, Excluding { owner; selected; limit }, if limit <= 0 then None else compile_query text) queries
    in
    if selected < 0 then Error (Index_unavailable "negative subject count")
    else if List.exists (fun (_, q) -> q.limit < 0) queries then Error (Index_unavailable "negative result limit")
    else if texts = [] || not (List.exists (fun (_, _, p) -> Option.is_some p) compiled)
    then Ok (List.fold_left (fun acc (key, _) -> visit acc key (complete [])) init queries)
    else
      let* db = table () in
      let* results, executed =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          look_up_together memo
            (List.concat_map
               (fun (_, _, plan) ->
                  Option.fold ~none:[] ~some:(fun (words : Fts5_query.words) -> words.counted) plan)
               compiled);
          let rec search_all acc executed = function
            | [] -> Ok (acc, executed)
            | (key, _, None) :: rest -> search_all (visit acc key (complete [])) executed rest
            | (key, filter, Some plan) :: rest ->
              let* ranked = search db ~memo ~filter plan in
              search_all (visit acc key ranked) (executed + 1) rest
          in
          try search_all init 0 compiled with Sqlite3.Error detail -> Error (Index_unavailable detail))
      in
      stats := { !stats with queries_executed = !stats.queries_executed + executed };
      Ok results
  in
  let value =
    Fun.protect
      ~finally:(fun () -> Option.iter close_db_in_pool !opened; opened := None)
      (fun () -> f ~rank)
  in
  value, { !stats with eligibility_lookups = memo.eligibility_probes }
;;

let with_excluding_owners ~texts ~subject_position f =
  with_rankings ~track_remainder:false ~project:(fun page -> page.hits) ~texts ~subject_position f
;;

let with_neighbor_pages ~texts ~subject_position f =
  with_rankings ~track_remainder:true ~project:Fun.id ~texts ~subject_position f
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

(* The writer creates this file with this journal and readers open it with it. *)
let sqlite_journal = Sqlite_file.Wal

let init_persistent_schema db =
  let* () = Sql.exec db ~operation:"pragma busy_timeout" "PRAGMA busy_timeout=5000;" in
  let* () = Sql.exec db ~operation:"pragma synchronous" "PRAGMA synchronous=NORMAL;" in
  let* ready = Sql.table_exists db "keeper_memory_fts" in
  if ready
  then Ok ()
  else (
    (* auto_vacuum must be set before the first table is created so SQLite
       persists INCREMENTAL (2) in the header; on an already populated database
       this pragma is a silent no-op. *)
    let* () = Sql.exec db ~operation:"pragma auto_vacuum" "PRAGMA auto_vacuum=INCREMENTAL;" in
    let* () =
      Sqlite_file.set_journal db sqlite_journal
      |> Result.map_error (fun error ->
        Index_unavailable ("pragma journal_mode: " ^ Sqlite_file.journal_error_to_string error))
    in
    let* () =
      Sql.exec db ~operation:"create fts_meta"
        "CREATE TABLE IF NOT EXISTS fts_meta (\
           id INTEGER PRIMARY KEY CHECK (id = 1),\
           revision INTEGER NOT NULL,\
           content_sha256 TEXT NOT NULL\
         );"
    in
    Sql.exec db ~operation:"create persistent fts5"
      "CREATE VIRTUAL TABLE IF NOT EXISTS keeper_memory_fts USING \
       fts5(ordinal UNINDEXED, memory_id UNINDEXED, category UNINDEXED, claim, tokenize='trigram');")
;;

let facts_content_sha256 (facts : Keeper_memory_os_types.fact list) =
  (* The copied vocabulary and the trigram rows are one disposable
     projection. A writer predating the vocabulary can replace the
     latter on downgrade, so scope the digest to this projection. *)
  let ctx = Agent_core_sha256.feed_string (Agent_core_sha256.init ())
      "keeper-memory/trigram+porter-v1\000" in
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
  Sql.first db ~operation:"read fts_meta"
    "SELECT revision, content_sha256 FROM fts_meta WHERE id = 1" []
    (fun stmt -> Ok (Sqlite3.column_int stmt 0, Sqlite3.column_text stmt 1))
;;

let incremental_vacuum_pages = 256
let incremental_vacuum_sql = Printf.sprintf "PRAGMA incremental_vacuum(%d);" incremental_vacuum_pages

let run_post_rebuild_maintenance db ~keeper_id =
  (match Sql.exec db ~operation:"incremental_vacuum" incremental_vacuum_sql with
   | Ok () -> ()
   | Error err ->
     Log.Keeper.debug
       ~keeper_name:keeper_id
       "memory search index incremental_vacuum skipped: %s"
       (error_to_string err));
  match Sql.exec db ~operation:"wal_checkpoint" "PRAGMA wal_checkpoint(PASSIVE);" with
  | Ok () -> ()
  | Error err ->
    Log.Keeper.debug
      ~keeper_name:keeper_id
      "memory search index wal_checkpoint skipped: %s"
      (error_to_string err)
;;

let sync_facts_in_transaction db ?revision ~expected_sha (facts : Keeper_memory_os_types.fact list) =
  let* stored = read_stored_meta db in
  let* vocabulary_ready = Sql.table_exists db "memory_vocabulary" in
  match stored with
  | Some (_, sha) when vocabulary_ready && String.equal sha expected_sha -> Ok (List.length facts, false)
  | (Some _ | None) as prior ->
    let stored_revision =
      match revision, prior with
      | Some rev, _ -> rev
      | None, Some (existing_rev, _) -> existing_rev
      | None, None -> 0
    in
    let* () = Sql.exec db ~operation:"clear fts" "DELETE FROM keeper_memory_fts;" in
    let* () =
      Sql.run_each db ~operation:"insert fts row"
        "INSERT INTO keeper_memory_fts(ordinal, memory_id, category, claim) VALUES (?1, ?2, ?3, ?4)"
        (List.to_seq facts
         |> Seq.mapi (fun ordinal (fact : Keeper_memory_os_types.fact) ->
           [ Sqlite3.Data.INT (Int64.of_int ordinal)
           ; Sqlite3.Data.TEXT (Keeper_memory_os_types.memory_id fact)
           ; Sqlite3.Data.TEXT (Keeper_memory_os_types.category_to_string fact.category)
           ; Sqlite3.Data.TEXT fact.claim
           ]))
    in
    let* () = vocabulary_result (Vocabulary.replace db
      (Seq.map (fun (fact : Keeper_memory_os_types.fact) -> fact.claim) (List.to_seq facts))) in
    let+ () =
      Sql.run db ~operation:"upsert fts_meta"
        "INSERT INTO fts_meta(id, revision, content_sha256) VALUES (1, ?1, ?2) \
         ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, content_sha256 = excluded.content_sha256"
        [ Sqlite3.Data.INT (Int64.of_int stored_revision); Sqlite3.Data.TEXT expected_sha ]
    in
    List.length facts, true
;;

let sync_facts_on_db db ~keeper_id ?revision (facts : Keeper_memory_os_types.fact list) =
  let expected_sha = facts_content_sha256 facts in
  let* count, rebuilt =
    Sql.transaction db Write (fun () ->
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
  | Some (_ : Fts5_query.words) when limit <= 0 -> Ok []
  | Some words ->
    let probe term =
      let inspect = Fts5_query.probe_field ~term in
      Sql.fold db ~operation:"check stored memory term boundaries"
        "SELECT claim FROM keeper_memory_fts WHERE keeper_memory_fts MATCH ?1"
        [Sqlite3.Data.TEXT (Fts5_query.phrase term)] ~init:String_util.Memory_term.Absent
        (fun seen stmt -> Ok (inspect seen (Sqlite3.column_text stmt 0))) in
    let related term = vocabulary_result (Vocabulary.related db term) in
    let* plan = Fts5_query.for_corpus words ~related ~probe in
    let words = plan.literal in
    let select = "SELECT ordinal, memory_id, category, claim" in
    let* sql, values =
      match Fts5_query.matching words, words.counted, plan.related with
      | None, [], None -> Error (Index_unavailable "empty search query")
      | Some expr, [], None ->
        Ok
          ( select ^ ", bm25(keeper_memory_fts) \
             FROM keeper_memory_fts WHERE keeper_memory_fts MATCH ?1 \
             ORDER BY bm25(keeper_memory_fts), ordinal LIMIT ?2"
          , [ Sqlite3.Data.TEXT expr; Sqlite3.Data.INT (Int64.of_int limit) ] )
      | _, _ :: _, _ | _, [], Some _ ->
        Ok (Fts5_query.scored_documents ~table:"keeper_memory_fts" ~select words)
    in
    let scan = Fts5_query.scan plan in
    let+ () =
      Sql.fold db ~operation:"search persistent memory" sql values ~init:() (fun () stmt ->
        let claim = Sqlite3.column_text stmt 3 in
        let+ full_text =
          Fts5_query.full_text_score stmt 4
          |> Result.map_error (fun detail -> Index_unavailable detail)
        in
        Fts5_query.observe scan ~full_text ~columns:[claim] (fun () ->
          Sqlite3.column_int stmt 0, Sqlite3.column_text stmt 1, Sqlite3.column_text stmt 2, claim))
    in
    Fts5_query.scored scan ~key:fst
      ~make:(fun (ordinal, memory_id, category, claim) ~score ->
        ordinal, { memory_id; category; claim; score })
      ~compare:(fun (a, hit_a) (b, hit_b) -> compare_hit (a, hit_a.score) (b, hit_b.score))
    |> List.take limit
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
        Sql.transaction db Read (fun () -> query_persistent_db db ~query ~limit))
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
      Sql.transaction db Read (fun () ->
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
        Sql.transaction db Write (fun () ->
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
