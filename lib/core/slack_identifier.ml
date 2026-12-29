let max_length = 64
let within_limit s = String.length s <= max_length

let first_invalid_byte s =
  let rec scan i =
    if i = String.length s then None
    else
      match s.[i] with
      | 'A' .. 'Z' | '0' .. '9' -> scan (i + 1)
      | _ -> Some i
  in
  scan 0

let token s = not (String.equal s "") && Option.is_none (first_invalid_byte s)

let prefixed prefixes s =
  String.length s >= 2 && String.contains prefixes s.[0] && token s

let member = prefixed "UW"
let subteam = prefixed "S"
let conversation = prefixed "CDG"
let channel = prefixed "CG"
