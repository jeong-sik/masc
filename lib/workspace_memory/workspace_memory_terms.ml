let max_query_bytes = 2_048
let max_words = 16

(* The shared index and the literal matcher split ASCII words. Change
   only separators in the search input, never the evidence it retrieves.
   One wide separator becomes one space for whole-phrase matches too. *)
let for_index text =
  let length = String.length text in
  let buffer = lazy (Buffer.create length) in
  let rec copy start at =
    if at = length then (
      if start = 0 then text
      else
        let out = Lazy.force buffer in
        Buffer.add_substring out text start (at - start);
        Buffer.contents out)
    else
      let decoded = String.get_utf_8_uchar text at in
      let next = at + Uchar.utf_decode_length decoded in
      if text.[at] <> ' ' && Uucp.White.is_white_space (Uchar.utf_decode_uchar decoded)
      then (
        let out = Lazy.force buffer in
        Buffer.add_substring out text start (at - start);
        Buffer.add_char out ' ';
        copy next next)
      else copy start next
  in
  copy 0 0
;;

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

type t = { expression : string; words : string list; shortened : bool }

let bounded expression =
  let all = distinct_words expression in
  { expression; words = List.take max_words all; shortened = List.length all > max_words }
;;

let world_expression ~query expression =
  let parsed = bounded expression in
  if String.length query > max_query_bytes then { parsed with shortened = true }
  else parsed
;;

let world query = world_expression ~query (for_index (sanitized query))

let curator query =
  let expression = for_index query in
  if String.length query > max_query_bytes then { expression; words = []; shortened = true }
  else bounded expression
;;

let searched_as = "searched_as"

let search_fields ~query terms =
  if terms.shortened || String.equal query terms.expression
  then []
  else [ searched_as, `String terms.expression ]
;;

(* A recorded page without a separate expression used the supplied
   words. Never reinterpret that evidence with a new word boundary. *)
let recorded_world ~query row =
  match List.filter (fun (key, _) -> String.equal key searched_as) row with
  | [] -> Some (world_expression ~query (sanitized query))
  | [ _, `String expression ] ->
    let terms = world query in
    if String.equal expression terms.expression then Some terms else None
  | _ -> None
;;

type evidence = Omitted | Matched of string list

let partial query ~text =
  if query.shortened then Omitted
  else Matched (List.filter (String_util.Memory_term.contains_ci text) query.words)
;;

let field = "matched_terms"

let fields = function
  | Omitted -> []
  | Matched words -> [ field, `List (List.map (fun term -> `String term) words) ]
;;

let positions query page =
  if query.shortened then None
  else
    Some (List.mapi (fun i -> function Omitted -> Some i | Matched _ -> None) page
      |> List.filter_map Fun.id)
;;

let positions_key = "all_terms_positions"

let position_fields = function
  | None -> []
  | Some indices -> [ positions_key, `List (List.map (fun n -> `Int n) indices) ]
;;

let recorded_positions ~total ~shown ~complete fields =
  let rec parse prev acc = function
    | [] -> Some (List.rev acc)
    | `Int n :: rest when n > prev && n < shown -> parse n (n :: acc) rest
    | _ :: _ -> None
  in
  match List.filter (fun (key, _) -> String.equal key positions_key) fields, complete with
  | [], _ -> Some None
  | [ _, `List raw ], Some count ->
    let open Option.Syntax in
    let* indices = parse (-1) [] raw in
    let n = List.length indices in
    if n <= count && shown - n <= total - count then Some (Some indices) else None
  | _ :: _, _ -> None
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
