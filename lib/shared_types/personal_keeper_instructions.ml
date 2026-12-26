type t = string

type error =
  | Blank
  | Too_long of { bytes : int }

let max_bytes = 12 * 1024

let of_string text =
  let bytes = String.length text in
  if String.equal (String.trim text) "" then Error Blank
  else if bytes > max_bytes then Error (Too_long { bytes })
  else Ok text
;;

let to_string text = text
