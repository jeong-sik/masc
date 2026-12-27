let prefix = "artifact-"
let hex_digits = 32

let valid id =
  let start = String.length prefix in
  String.length id = start + hex_digits
  && String.starts_with ~prefix id
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
       (String.sub id start hex_digits)

let fresh () = Random_id.prefixed ~prefix ~bytes:(hex_digits / 2)

let invalid_message =
  Printf.sprintf "invalid artifact id: expected %S followed by %d lowercase hex digits"
    prefix hex_digits
