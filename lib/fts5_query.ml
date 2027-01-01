(* A quote inside an FTS5 string is written twice. *)
let phrase text = "\"" ^ String.concat "\"\"" (String.split_on_char '"' text) ^ "\""

type words =
  { indexed : string list
  ; counted : string list
  ; forms : string list Set_util.StringMap.t
  }

(* The trigram tokenizer writes no token for a shorter word. *)
let trigram_length = 3

let words = function
  | [] -> None
  | _ :: _ as words ->
    let indexed, counted =
      List.partition (fun word -> String_util.utf8_length word >= trigram_length) words
    in
    Some { indexed; counted; forms = Set_util.StringMap.empty }
;;

let matching words =
  match words.indexed with
  | [] -> None
  | indexed -> Some (String.concat " OR " (List.map phrase indexed))
;;

module Vocabulary = struct
  module Sql = Sqlite_statement.Text
  open Result.Syntax

  (* Restrict stemming to complete alphabetic words. The short-term
     index owns abbreviations below the trigram minimum. *)
  let alphabetic token =
    String.length token >= trigram_length &&
    String.for_all (function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false) token
  ;;

  let needed words = List.exists alphabetic words.indexed

  let replace db documents =
    let* () = Sql.exec db ~operation:"create memory vocabulary"
      "CREATE VIRTUAL TABLE IF NOT EXISTS memory_vocabulary USING fts5(word, tokenize='porter ascii')" in
    let* () = Sql.exec db ~operation:"clear memory vocabulary" "DELETE FROM memory_vocabulary" in
    let tokens = Hashtbl.create 128 in
    let add word = if alphabetic word then Hashtbl.replace tokens word () in
    Seq.iter (String_util.Memory_term.iter_words add) documents;
    Sql.run_each db ~operation:"index memory vocabulary"
      "INSERT INTO memory_vocabulary(word) VALUES (?1)"
      (Seq.map (fun word -> [Sqlite3.Data.TEXT word]) (Hashtbl.to_seq_keys tokens))
  ;;

  let related db word =
    Sql.rows db ~operation:"read related memory words"
      "SELECT word FROM memory_vocabulary WHERE memory_vocabulary MATCH ?1 AND word <> ?2"
      [Sqlite3.Data.TEXT (phrase word); Sqlite3.Data.TEXT word]
      (fun stmt -> Ok (Sqlite3.column_text stmt 0))
  ;;
end

type plan = { literal : words; related : words option }

(* SQLite records every trigram occurrence. A term with an interior
   occurrence needs a new document frequency, even if the offending row
   will never be shown. Porter can also equate different words, such
   as operator and operation. Keep its scores out of the first ranking. *)
let for_corpus words ~related ~probe =
  let module Terms = Set_util.StringMap in
  let open Result.Syntax in
  let rec loop seen indexed counted forms = function
    | [] ->
      let literal = { words with indexed = List.rev indexed; counted } in
      let related =
        if Terms.is_empty forms then None
        else
          let counted = List.filter (fun term -> Terms.mem (String.lowercase_ascii term) forms)
              words.indexed in
          Some { indexed = []; counted; forms }
      in
      Ok { literal; related }
    | term :: rest when not (String_util.Memory_term.needs_boundaries term) ->
      loop seen (term :: indexed) counted forms rest
    | term :: rest ->
      let key = String.lowercase_ascii term in
      let* verify, seen, forms =
        match Terms.find_opt key seen with
        | Some verify -> Ok (verify, seen, forms)
        | None ->
          let* occurrences = probe key in
          let open String_util.Memory_term in
          let+ variants = if Vocabulary.alphabetic key then related key else Ok [] in
          let verify = occurrences = Both || occurrences = Interior_only in
          let forms = if variants = [] then forms else Terms.add key variants forms in
          verify, Terms.add key verify seen, forms
      in
      if verify then loop seen indexed (term :: counted) forms rest
      else loop seen (term :: indexed) counted forms rest
  in
  loop Terms.empty [] words.counted words.forms words.indexed
;;

(* The scores from two queries cannot be compared. Only the identity
   crosses this boundary, never a score bonus or a combined frequency. *)
let ordered ~key ~compare literal related =
  let primary = List.sort compare literal in
  match related with
  | [] -> primary
  | _ :: _ ->
    let seen = Hashtbl.create (List.length primary) in
    List.iter (fun hit -> Hashtbl.replace seen (key hit) ()) primary;
    let additional = List.filter (fun hit -> not (Hashtbl.mem seen (key hit))) related in
    primary @ List.sort compare additional
;;

(* SQLite's trigram tokenizer also folds non-ASCII letters. Preserve
   single-scalar case variants when a second document makes us recount
   a term. Expanding a scalar would change the number of trigrams. *)
let fold_indexed text =
  let length = String.length text in
  let rec walk buffer start at =
    if at >= length then
      if start = 0 then text
      else (Buffer.add_substring buffer text start (length - start); Buffer.contents buffer)
    else if Char.code text.[at] < 0x80 then walk buffer start (at + 1)
    else
      let decoded = String.get_utf_8_uchar text at in
      let scalar = Uchar.utf_decode_uchar decoded in
      let next = at + Uchar.utf_decode_length decoded in
      match Uucp.Case.Fold.fold scalar with
      | `Uchars [one] ->
        Buffer.add_substring buffer text start (at - start);
        Buffer.add_utf_8_uchar buffer one;
        walk buffer next next
      | `Self | `Uchars _ -> walk buffer start next
  in
  if String.for_all (fun ch -> Char.code ch < 0x80) text then text
  else walk (Buffer.create length) 0 0
;;

let indexed predicate ~term =
  let test = predicate ~term:(fold_indexed term) in
  fun text -> test (fold_indexed text)
;;

let probe_field ~term =
  let observe = String_util.Memory_term.observe_ci ~term:(fold_indexed term) in
  fun seen text ->
    if seen = String_util.Memory_term.Both then seen
    else observe seen (fold_indexed text)
;;

let occurrences words ~term =
  match Set_util.StringMap.find_opt term words.forms with
  | None when String_util.utf8_length term >= trigram_length ->
    indexed String_util.Memory_term.frequency_ci ~term
  | None -> String_util.Memory_term.frequency_ci ~term
  | Some variants ->
    let forms = Set_util.StringSet.of_list variants in
    fun text ->
      let hits = ref 0 in
      String_util.Memory_term.iter_words
        (fun word -> if Set_util.StringSet.mem word forms then incr hits) text;
      !hits
;;

(* Materialize MATCH once (#57194). A LEFT JOIN can still scan its entire
   result for each document. Visit scores first, looking up each hit by
   rowid, then include the disjoint complement via SQLite's IN index.
   FTS5 rowids are unique and non-null. Keep the two reads in one statement
   so they see the same documents. *)
let scored_documents ~table ~select words =
  match matching words with
  | None -> select ^ ", NULL FROM " ^ table, []
  | Some expression ->
    let needs_hits =
      if words.counted = [] && not (Vocabulary.needed words)
      then "EXISTS (SELECT 1 FROM f) AND " else "" in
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

(* Phrases without exact postings in SQLite. Count their matches
   ourselves, using the same document sizes, constants and BM25 as the
   indexed phrases. See fts5Bm25GetData and fts5Bm25Function in
   https://github.com/sqlite/sqlite/blob/master/ext/fts5/fts5_aux.c *)
let term_weight ~documents ~holding ~copies =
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
let counted_terms words =
  let module Terms = Set_util.StringMap in
  List.fold_left
    (fun seen term ->
       Terms.update (String.lowercase_ascii term)
         (fun n -> Some (1 + Option.value ~default:0 n)) seen)
    Terms.empty words.counted
  |> Terms.bindings
;;

let add_counted_scores words ~lengths ~postings scores =
  let documents = Array.length scores in
  List.iter
    (fun (term, copies) ->
       let rows = postings term in
       let weight = term_weight ~documents ~holding:(Array.length rows) ~copies in
       Array.iter (fun { ordinal; frequency } ->
         let score = contribution ~weight ~factor:lengths.(ordinal) frequency in
         scores.(ordinal) <- Some (Option.value ~default:0. scores.(ordinal) -. score)) rows)
    (counted_terms words)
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

type 'a tally =
  { terms : counted_term array
  ; mutable documents : int
  ; mutable total : int
  ; mutable hits : 'a hit list
  }

let tally words =
  let counter (term, copies) =
    { count = occurrences words ~term; copies; holding = 0 }
  in
  let terms = Array.of_list (List.map counter (counted_terms words)) in
  { terms; documents = 0; total = 0; hits = [] }
;;

let rec count_columns count total = function
  | [] -> total
  | field :: rest -> count_columns count (total + count field) rest
;;

let add_row scan ~full_text ~columns row =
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

let scores scan ~make =
  let weights =
    Array.map (fun term ->
      term_weight ~documents:scan.documents ~holding:term.holding ~copies:term.copies) scan.terms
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

type 'a scan = 'a tally * 'a tally option

let scan plan = tally plan.literal, Option.map tally plan.related

let observe (primary, secondary) ~full_text ~columns row =
  add_row primary ~full_text ~columns row;
  match secondary with
  | None -> ()
  | Some facts -> add_row facts ~full_text:None ~columns row
;;

let scored (primary, secondary) ~make ~key ~compare =
  let extra = match secondary with None -> [] | Some facts -> scores facts ~make in
  ordered ~key ~compare (scores primary ~make) extra
;;
