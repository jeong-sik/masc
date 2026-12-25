let ( let* ) = Option.bind
let digit = function '0' .. '9' -> true | _ -> false

let are ~least ~most text =
  let length = String.length text in
  least <= length && length <= most && String.for_all digit text

let read ~least ~most text = if are ~least ~most text then int_of_string_opt text else None

let tenths text =
  let* whole, tenth = match String.split_on_char '.' text with
    | [ whole ] -> Some (whole, "0")
    | [ whole; tenth ] -> Some (whole, tenth)
    | [] | _ :: _ :: _ :: _ -> None in
  let* whole = read ~least:1 ~most:2 whole in
  let* tenth = read ~least:1 ~most:1 tenth in
  Some ((10 * whole) + tenth)
