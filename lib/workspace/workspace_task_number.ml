type t = Number of int | Unnumbered | Out_of_range

let parse id =
  let id = String.trim id in
  let prefix = "task-" in
  let prefix_len = String.length prefix in
  if String.length id <= prefix_len || not (String.starts_with ~prefix id)
  then Unnumbered
  else
    let suffix = String.sub id prefix_len (String.length id - prefix_len) in
    match int_of_string_opt suffix with
    | Some n -> Number n
    | None when String.for_all Char.Ascii.is_digit suffix -> Out_of_range
    | None -> Unnumbered
