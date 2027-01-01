(* A quote inside an FTS5 string is written twice. *)
let phrase text = "\"" ^ String.concat "\"\"" (String.split_on_char '"' text) ^ "\""

type words =
  { matching : string option
  ; short : string list
  }

(* The trigram tokenizer writes no token for a shorter word. *)
let trigram_length = 3

let words = function
  | [] -> None
  | _ :: _ as words ->
    let long, short =
      List.partition (fun word -> String_util.utf8_length word >= trigram_length) words
    in
    let matching =
      match long with
      | [] -> None
      | _ :: _ -> Some (String.concat " OR " (List.map phrase long))
    in
    Some { matching; short }
;;

(* Materialize MATCH once (#57194). A LEFT JOIN can still scan its entire
   result for each document. Visit scores first, looking up each hit by
   rowid, then include the disjoint complement via SQLite's IN index.
   FTS5 rowids are unique and non-null. Keep the two reads in one statement
   so they see the same documents. *)
let scored_documents ~table ~select words =
  match words.matching with
  | None -> select ^ ", NULL FROM " ^ table, []
  | Some expression ->
    let needs_hits = if words.short = [] then "EXISTS (SELECT 1 FROM f) AND " else "" in
    let matched =
      Printf.sprintf
        "WITH f AS MATERIALIZED (SELECT rowid, bm25(%s) AS score FROM %s WHERE %s MATCH ?1) "
        table table table
    in
    let rowid = table ^ ".rowid" in
    let sql =
      matched ^ select ^ ", f.score FROM f CROSS JOIN " ^ table ^ " ON " ^ rowid ^ " = f.rowid"
      ^ " UNION ALL " ^ select ^ ", NULL FROM " ^ table ^ " WHERE " ^ needs_hits
      ^ rowid ^ " NOT IN (SELECT rowid FROM f)"
    in
    sql, [ Sqlite3.Data.TEXT expression ]
;;

let full_text_score statement column =
  match Sqlite3.column statement column with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.FLOAT score -> Ok (Some score)
  | Sqlite3.Data.INT score -> Ok (Some (Int64.to_float score))
  | Sqlite3.Data.(NONE | TEXT _ | BLOB _) -> Error "the full-text score is not a number"
;;

(* The short phrases have no postings in SQLite. Count their matches
   ourselves, using the same document sizes, constants and BM25 as the
   indexed phrases. See fts5Bm25GetData and fts5Bm25Function in
   https://github.com/sqlite/sqlite/blob/master/ext/fts5/fts5_aux.c *)
let short_weight ~documents ~holding ~copies =
  let half_count = 0.5 and common_idf = 1e-6 in
  let idf =
    log ((Float.of_int (documents - holding) +. half_count)
         /. (Float.of_int holding +. half_count))
  in
  Float.of_int copies *. (if idf <= 0. then common_idf else idf)
;;

let tokens text = max 0 (String_util.utf8_length text - trigram_length + 1)

let average ~documents ~total =
  if documents = 0 then 0. else Float.of_int total /. Float.of_int documents
;;

let k1 = 1.2
let b = 0.75

let length_factor ~average size =
  (* A short term can occur even if the entire table has zero trigrams.
     With all documents the same length there is no relative penalty. *)
  if average = 0. then k1
  else k1 *. (1. -. b +. b *. Float.of_int size /. average)
;;

let contribution ~weight ~factor frequency =
  let f = Float.of_int frequency in
  weight *. (f *. (k1 +. 1.) /. (f +. factor))
;;

type lengths = float array

let lengths claims =
  let sizes = Array.map tokens claims in
  let average = average ~documents:(Array.length sizes) ~total:(Array.fold_left ( + ) 0 sizes) in
  Array.map (length_factor ~average) sizes
;;

type posting = { ordinal : int; frequency : int }

(* Match each distinct spelling once. The stable order also makes the
   sum identical for the SQLite scan and the Curator's cached postings. *)
let short_terms words =
  let module Terms = Set_util.StringMap in
  List.fold_left
    (fun seen term ->
       Terms.update (String.lowercase_ascii term)
         (fun n -> Some (1 + Option.value ~default:0 n)) seen)
    Terms.empty words.short
  |> Terms.bindings
;;

let add_short_scores words ~lengths ~postings scores =
  let documents = Array.length scores in
  List.iter
    (fun (term, copies) ->
       let rows = postings term in
       let weight = short_weight ~documents ~holding:(Array.length rows) ~copies in
       Array.iter (fun { ordinal; frequency } ->
         let score = contribution ~weight ~factor:lengths.(ordinal) frequency in
         scores.(ordinal) <- Some (Option.value ~default:0. scores.(ordinal) -. score)) rows)
    (short_terms words)
;;

(* A scan learns average size and document frequencies only at the end.
   Retain each hit's size and occurrence counts, never an unmatched body
   or a SQLite statement. Long-only queries need just the FTS hits. *)
type 'a hit =
  { row : 'a
  ; initial : float
  ; size : int
  ; occurrences : (int * int) list
  }

type counted_term =
  { count : string -> int
  ; copies : int
  ; mutable holding : int
  }

type 'a scan =
  { terms : counted_term array
  ; mutable documents : int
  ; mutable total : int
  ; mutable hits : 'a hit list
  }

let scan words =
  let counter (term, copies) =
    { count = String_util.query_term_frequency_ci ~term; copies; holding = 0 }
  in
  let terms = Array.of_list (List.map counter (short_terms words)) in
  { terms; documents = 0; total = 0; hits = [] }
;;

let rec count_columns count total = function
  | [] -> total
  | field :: rest -> count_columns count (total + count field) rest
;;

let observe scan ~full_text ~columns row =
  let save size occurrences =
    if Option.is_some full_text || occurrences <> [] then
      let hit = { row = row (); initial = Option.value ~default:0. full_text; size; occurrences } in
      scan.hits <- hit :: scan.hits
  in
  if Array.length scan.terms = 0 then save 0 []
  else (
    let size = List.fold_left (fun n field -> n + tokens field) 0 columns in
    scan.documents <- scan.documents + 1;
    scan.total <- scan.total + size;
    let held = ref [] in
    for i = Array.length scan.terms - 1 downto 0 do
      let term = scan.terms.(i) in
      let frequency = count_columns term.count 0 columns in
      if frequency > 0 then (
        term.holding <- term.holding + 1;
        held := (i, frequency) :: !held)
    done;
    save size !held)
;;

let scored scan ~make =
  let weights =
    Array.map (fun term ->
      short_weight ~documents:scan.documents ~holding:term.holding ~copies:term.copies) scan.terms
  in
  let average = average ~documents:scan.documents ~total:scan.total in
  List.rev_map
    (fun { row; initial; size; occurrences } ->
       let factor = length_factor ~average size in
       let score = List.fold_left (fun score (i, frequency) ->
         score -. contribution ~weight:weights.(i) ~factor frequency) initial occurrences in
       make row ~score)
    scan.hits
;;
