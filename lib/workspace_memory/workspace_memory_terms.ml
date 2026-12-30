let max_query_bytes = 2_048
let max_words = 16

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

type t = { words : string list; shortened : bool }

let bounded query =
  let all = distinct_words query in
  { words = List.take max_words all; shortened = List.length all > max_words }
;;

let world query =
  let parsed = bounded (sanitized query) in
  if String.length query > max_query_bytes then { parsed with shortened = true }
  else parsed
;;

let curator query =
  if String.length query > max_query_bytes then { words = []; shortened = true }
  else bounded query
;;

type evidence = Omitted | Matched of string list

let partial query ~text =
  if query.shortened then Omitted
  else Matched (List.filter (String_util.contains_query_term_ci text) query.words)
;;

let field = "matched_terms"

let fields = function
  | Omitted -> []
  | Matched words -> [ field, `List (List.map (fun term -> `String term) words) ]
;;

let recorded query ~partial row =
  (* A proper subsequence needs no new word, duplicate or case variant.
     The old receipt is authoritative even after the fact has changed. *)
  let rec collect kept rest = function
    | [] -> Some (Matched (List.rev kept))
    | `String word :: tail ->
      (match List.drop_while (fun term -> not (String.equal word term)) rest with
       | [] -> None
       | term :: remaining -> collect (term :: kept) remaining tail)
    | _ :: _ -> None
  in
  match List.assoc_opt field row with
  | None -> Some Omitted
  | Some (`List terms)
    when partial && not query.shortened && List.length terms < List.length query.words ->
    collect [] query.words terms
  | Some _ -> None
;;
