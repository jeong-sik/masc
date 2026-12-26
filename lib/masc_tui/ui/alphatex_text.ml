let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false
let is_digit = function '0' .. '9' -> true | _ -> false
let is_letter = function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false
let is_number text = (not (String.equal text "")) && String.for_all is_digit text

let words text =
  String.map (fun char -> if is_space char then ' ' else char) text
  |> String.split_on_char ' '
  |> List.filter (fun word -> not (String.equal word ""))

let rec stop_of accepts text index =
  if index < String.length text && accepts text.[index] then
    stop_of accepts text (index + 1)
  else index
