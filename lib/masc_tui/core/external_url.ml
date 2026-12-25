type t = string

let is_of_the_web address =
  String.starts_with ~prefix:"http://" address
  || String.starts_with ~prefix:"https://" address

let of_string text =
  let address = String.trim text in
  if is_of_the_web address && String.for_all (fun c -> c > ' ' && c <> '\x7F') address
  then Some address
  else None
