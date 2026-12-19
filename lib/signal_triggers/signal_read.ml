type ('a, 'e) t = Read of 'a * int | Short of int | Refused of 'e | Bad_offset of int

let from raw offset decode = if offset < 0 || offset > String.length raw then Bad_offset offset else decode ()
