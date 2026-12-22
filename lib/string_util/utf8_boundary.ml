let is_continuation byte = Char.code byte land 0xC0 = 0x80

let at_or_before text offset =
  let rec back i =
    if i > 0 && is_continuation text.[i] then back (i - 1) else i in
  if offset >= String.length text then String.length text else back (max 0 offset)

let at_or_after text offset =
  let length = String.length text in
  let rec forward i =
    if i < length && is_continuation text.[i] then forward (i + 1) else i in
  forward (min length (max 0 offset))
