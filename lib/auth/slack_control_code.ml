type kind = Link | Guest

let prefix = function
  | Link -> "masc-link-"
  | Guest -> "masc-guest-"
;;

let code_bytes = 16
let hex_length = 2 * code_bytes
let draw kind = Random_id.prefixed ~prefix:(prefix kind) ~bytes:code_bytes

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

let contains kind text =
  let prefix = prefix kind in
  let rec search pos =
    match String_util.find_substring ~pos text prefix with
    | None -> false
    | Some start ->
      let first = start + String.length prefix in
      first <= String.length text - hex_length
      && (String.for_all is_lower_hex (String.sub text first hex_length) || search first)
  in
  search 0
;;

type presentation = Alone of kind | Embedded of kind

let presentation text =
  let inspect kind =
    if not (contains kind text) then None
    else if String.length (String.trim text) = String.length (prefix kind) + hex_length
    then Some (Alone kind)
    else Some (Embedded kind)
  in
  match inspect Link with Some _ as code -> code | None -> inspect Guest
;;
