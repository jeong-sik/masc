(* See the interface. *)

type t = string

type error =
  | Empty
  | Untrimmed
  | Control_character of { index : int }

let error_to_string = function
  | Empty -> "the name is empty"
  | Untrimmed -> "the name starts or ends with white space"
  | Control_character { index } ->
    Printf.sprintf "the name holds a control character at byte %d" index
;;

let is_control byte = Char.code byte < 0x20 || Char.code byte = 0x7f

let first_control text =
  let rec from index =
    if index >= String.length text
    then None
    else if is_control text.[index]
    then Some index
    else from (index + 1)
  in
  from 0
;;

let of_string text =
  if String.equal text ""
  then Error Empty
  else if not (String.equal text (String.trim text))
  then Error Untrimmed
  else (
    match first_control text with
    | Some index -> Error (Control_character { index })
    | None -> Ok text)
;;

let to_string name = name
let equal = String.equal
