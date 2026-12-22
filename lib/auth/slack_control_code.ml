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

(* Slack writes text that was set as code between backticks, and bold, italic
   and struck text between its own marks. *)
let around_a_code = function
  | '`' | '*' | '_' | '~' | ' ' | '\t' | '\n' | '\r' | '\012' -> true
  | _ -> false
;;

let whole kind text =
  let rec first at =
    if at < String.length text && around_a_code text.[at] then first (at + 1) else at
  in
  let start = first 0 in
  let rec last at = if at > start && around_a_code text.[at - 1] then last (at - 1) else at in
  let code = String.sub text start (last (String.length text) - start) in
  if String.length code = String.length (prefix kind) + hex_length && contains kind code
  then Some code
  else None
;;
