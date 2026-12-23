type kind = Link | Owner | Guest

let prefix = function
  | Link -> "masc-link-"
  | Owner -> "masc-owner-"
  | Guest -> "masc-guest-"
;;

let code_bytes = 16
let hex_length = 2 * code_bytes
let draw kind = Random_id.prefixed ~prefix:(prefix kind) ~bytes:code_bytes

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

let all kind text =
  let prefix = prefix kind in
  let rec search found pos =
    match String_util.find_substring ~pos text prefix with
    | None -> List.rev found
    | Some start ->
      let first = start + String.length prefix in
      if first > String.length text - hex_length
      then List.rev found
      else if String.for_all is_lower_hex (String.sub text first hex_length)
      then search (String.sub text start (String.length prefix + hex_length) :: found) (first + hex_length)
      else search found first
  in
  search [] 0
;;

let contains kind text = not (List.is_empty (all kind text))

type presentation = Alone of kind | Embedded of kind

let presentation text =
  let inspect kind =
    if not (contains kind text) then None
    else if String.length (String.trim text) = String.length (prefix kind) + hex_length
    then Some (Alone kind)
    else Some (Embedded kind)
  in
  List.find_map inspect [ Link; Owner; Guest ]
;;

let is_control text = List.exists (fun kind -> contains kind text) [ Link; Owner; Guest ]
