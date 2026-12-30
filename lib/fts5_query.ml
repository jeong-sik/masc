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

(* One or two characters form no trigram. Their evidence is binary per
   document, so use the FTS5 IDF for one occurrence at neutral length.
   The half-count correction and non-positive IDF floor are SQLite's,
   not a tuned bonus for a spelling or a language. See fts5Bm25GetData:
   https://github.com/sqlite/sqlite/blob/master/ext/fts5/fts5_aux.c *)
let short_weight ~documents ~holding ~copies =
  let half_count = 0.5 and common_idf = 1e-6 in
  let idf =
    log ((Float.of_int (documents - holding) +. half_count)
         /. (Float.of_int holding +. half_count))
  in
  Float.of_int copies *. (if idf <= 0. then common_idf else idf)
;;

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

let add_short_scores words ~postings scores =
  let documents = Array.length scores in
  List.iter
    (fun (term, copies) ->
       let rows = postings term in
       let weight = short_weight ~documents ~holding:(Array.length rows) ~copies in
       Array.iter (fun row ->
         scores.(row) <- Some (Option.value ~default:0. scores.(row) -. weight)) rows)
    (short_terms words)
;;

(* A SQL scan learns document frequencies only at the end. Hold the
   matching rows and their phrase indices, never an unmatched body or a
   SQLite statement. The empty set of short terms needs only the FTS hits. *)
type 'a scan =
  { terms : (string * int) array
  ; holding : int array
  ; mutable documents : int
  ; mutable hits : ('a * float * int list) list
  }

let scan words =
  let terms = Array.of_list (short_terms words) in
  { terms; holding = Array.make (Array.length terms) 0; documents = 0; hits = [] }
;;

let observe scan ~full_text ~text row =
  scan.documents <- scan.documents + 1;
  let held = ref [] in
  for i = Array.length scan.terms - 1 downto 0 do
    if String_util.contains_query_term_ci text (fst scan.terms.(i)) then (
      scan.holding.(i) <- scan.holding.(i) + 1;
      held := i :: !held)
  done;
  if Option.is_some full_text || !held <> [] then
    scan.hits <- (row (), Option.value ~default:0. full_text, !held) :: scan.hits
;;

let scored scan ~make =
  let weights =
    Array.mapi (fun i (_, copies) ->
      short_weight ~documents:scan.documents ~holding:scan.holding.(i) ~copies) scan.terms
  in
  List.rev_map
    (fun (row, initial, held) ->
       let score = List.fold_left (fun score i -> score -. weights.(i)) initial held in
       make row ~score)
    scan.hits
;;
