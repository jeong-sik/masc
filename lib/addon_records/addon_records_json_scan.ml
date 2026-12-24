let max_depth = 512

let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false
let is_digit = function '0' .. '9' -> true | _ -> false
let is_hex = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false

let skip_space text =
  let length = String.length text in
  let rec spaces at =
    if at < length && is_space text.[at] then spaces (at + 1) else at in
  spaces

(* The index just past the one value that starts at [start], as Python's C
   scanner reads it: RFC 8259 JSON, plus the NaN, Infinity and -Infinity
   tokens json.loads takes by default. A string may not hold a raw control
   character. Objects and arrays may nest [max_depth] deep. *)
let scan text start =
  let length = String.length text in
  let ( let* ) = Result.bind in
  let fail at what = Error (Printf.sprintf "%s at byte %d" what at) in
  let spaces = skip_space text in
  let rec digits at = if at < length && is_digit text.[at] then digits (at + 1) else at in
  let word at token =
    let stop = at + String.length token in
    if stop <= length && String.equal (String.sub text at (String.length token)) token then Ok stop
    else fail at "Expecting value" in
  (* A fraction or exponent counts only when digits follow; otherwise the
     number ends before it and what follows is refused by the caller. *)
  let number at =
    let at = if text.[at] = '-' then at + 1 else at in
    let* at =
      if at < length && text.[at] = '0' then Ok (at + 1)
      else if at < length && text.[at] >= '1' && text.[at] <= '9' then Ok (digits (at + 1))
      else fail at "Expecting value" in
    let at = if at + 1 < length && text.[at] = '.' && is_digit text.[at + 1] then digits (at + 1) else at in
    let exponent = at + (if at + 1 < length && (text.[at + 1] = '+' || text.[at + 1] = '-') then 2 else 1) in
    Ok (if at < length && (text.[at] = 'e' || text.[at] = 'E') && exponent < length && is_digit text.[exponent]
        then digits exponent else at) in
  let rec string at =
    if at >= length then fail at "Unterminated string"
    else
      match text.[at] with
      | '"' -> Ok (at + 1)
      | '\\' when at + 1 < length ->
        (match text.[at + 1] with
         | '"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't' -> string (at + 2)
         | 'u' when at + 5 < length && String.for_all is_hex (String.sub text (at + 2) 4) -> string (at + 6)
         | _ -> fail at "Invalid escape")
      | '\\' -> fail at "Unterminated string"
      | c when Char.code c < 0x20 -> fail at "Invalid control character"
      | _ -> string (at + 1) in
  let rec value at depth =
    if at >= length then fail at "Expecting value"
    else
      match text.[at] with
      | '"' -> string (at + 1)
      | ('{' | '[') when depth >= max_depth -> fail at (Printf.sprintf "Nested deeper than %d" max_depth)
      | '{' -> members (spaces (at + 1)) (depth + 1) true
      | '[' -> items (spaces (at + 1)) (depth + 1) true
      | 'n' -> word at "null"
      | 't' -> word at "true"
      | 'f' -> word at "false"
      | 'N' -> word at "NaN"
      | 'I' -> word at "Infinity"
      | '-' when at + 1 < length && text.[at + 1] = 'I' -> word at "-Infinity"
      | '-' | '0' .. '9' -> number at
      | _ -> fail at "Expecting value"
  and members at depth first =
    if first && at < length && text.[at] = '}' then Ok (at + 1)
    else if at < length && text.[at] = '"' then begin
      let* at = string (at + 1) in
      let at = spaces at in
      if at < length && text.[at] = ':' then begin
        let* at = value (spaces (at + 1)) depth in
        let at = spaces at in
        if at < length && text.[at] = ',' then members (spaces (at + 1)) depth false
        else if at < length && text.[at] = '}' then Ok (at + 1)
        else fail at "Expecting ',' delimiter"
      end
      else fail at "Expecting ':' delimiter"
    end
    else fail at "Expecting property name enclosed in double quotes"
  and items at depth first =
    if first && at < length && text.[at] = ']' then Ok (at + 1)
    else begin
      let* at = value at depth in
      let at = spaces at in
      if at < length && text.[at] = ',' then items (spaces (at + 1)) depth false
      else if at < length && text.[at] = ']' then Ok (at + 1)
      else fail at "Expecting ',' delimiter"
    end in
  Result.map (fun stop -> (stop, spaces stop)) (value (spaces start) 0)
