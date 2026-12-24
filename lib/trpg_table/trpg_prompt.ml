let ( let* ) = Result.bind

type part = Words of string | Token of string
type t = part list

let opened = "{{" and closed = "}}"

let find text ~from mark =
  let width = String.length mark in
  let rec go at =
    if at + width > String.length text then None
    else if String.equal (String.sub text at width) mark then Some at
    else go (at + 1) in
  go from

(* What no token opened must not close one: a brace that was lost would leave
   the token to the model. *)
let words text = match find text ~from:0 closed with
  | None -> Ok (Words text)
  | Some _ -> Trpg_json.refuse "the prompt closes a token that it did not open"

let rec parts text from =
  match find text ~from opened with
  | None -> Result.map (fun last -> [ last ]) (words (String.sub text from (String.length text - from)))
  | Some start ->
    let inside = start + String.length opened in
    (match find text ~from:inside closed with
     | None -> Trpg_json.refuse "a token of the prompt has no end"
     | Some stop ->
       let* before = words (String.sub text from (start - from)) in
       let* rest = parts text (stop + String.length closed) in
       Ok (before :: Token (String.sub text inside (stop - inside)) :: rest))

let read text names =
  let* parts = parts text 0 in
  let used = List.filter_map (function Token name -> Some name | Words _ -> None) parts in
  let missing = List.find_opt (fun name -> not (List.exists (String.equal name) used)) names in
  let unknown = List.find_opt (fun name -> not (List.exists (String.equal name) names)) used in
  match missing, unknown with
  | Some name, (Some _ | None) -> Trpg_json.refuse "the prompt names no {{%s}}" name
  | None, Some name -> Trpg_json.refuse "the prompt's {{%s}} stands for nothing" name
  | None, None -> Ok parts

let fill prompt words =
  String.concat "" (List.map (function Words words -> words | Token name -> words name) prompt)
