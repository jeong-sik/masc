module Json = Addon_records.Json
module Laws = Radio_web_laws
module Text = Radio_station.Text

let decimal_digit c =
  match Uucp.Num.numeric_type c, Uucp.Num.numeric_value c with
  | `De, `Nums [ `Num d ] -> Some (Int64.to_int d)
  | _ -> None

(* Identical digit and separator rules for an integer and a timestamp.
   Only the latter accepts a decimal point or an exponent. In particular
   OCaml's hexadecimal float syntax is not in this protocol. *)
let decimal text =
  if not (String.is_valid_utf_8 text) then None
  else
    let buffer = Buffer.create (String.length text) in
    let rec read digit_before = function
      | [] -> Some (Buffer.contents buffer)
      | c :: rest ->
        match decimal_digit c with
        | Some n -> Buffer.add_char buffer (Char.chr (Char.code '0' + n)); read true rest
        | None when Uchar.is_char c ->
          (match Uchar.to_char c, rest with
           | '_', next :: _ when digit_before && Option.is_some (decimal_digit next) -> read false rest
           | (('+' | '-' | '.' | 'e' | 'E') as token), _ ->
             Buffer.add_char buffer token; read false rest
           | _ -> None)
        | None -> None in
    read false (Text.scalars (Json.stripped text))

let count = function
  | None -> Laws.Unspecified
  | Some raw ->
    match decimal raw with
    | None | Some "" -> Laws.Malformed
    | Some text ->
      let first = match text.[0] with '+' | '-' -> 1 | _ -> 0 in
      let rec read i amount =
        if i = String.length text then
          if i = first then Laws.Malformed else if text.[0] = '-' then Laws.Negative else Laws.Given amount
        else match text.[i] with
          | '0' .. '9' as c ->
            let d = Char.code c - Char.code '0' in
            let next = if amount > (max_int - d) / 10 then max_int else amount * 10 + d in
            read (i + 1) next
          | _ -> Laws.Malformed in
      read first 0

let before = function
  | None | Some "" -> Ok None
  | Some raw ->
    match Option.bind (decimal raw) float_of_string_opt with
    | Some at when Float.is_finite at -> Ok (Some at)
    | Some _ -> Error "before timestamp must be finite"
    | None -> Error "Invalid before timestamp"
