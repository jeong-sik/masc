(* A type-only import can end its line at [type T], exactly as the start of
   a declaration can. Look for the assignment after that name, optionally
   past a balanced type parameter list. The caller supplies a bounded excerpt. *)
let has_assignment ~name ~line ~following =
  let src = String.concat "\n" (line :: following) in
  let length = String.length src in
  let first_line = String.length line in
  let in_name = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '$' | '\128' .. '\255' -> true
    | _ -> false
  in
  let rec end_of_name i =
    if i < length && in_name src.[i] then end_of_name (i + 1) else i
  in
  let rec after_quote quote i =
    if i >= length then length
    else if src.[i] = quote then i + 1
    else if src.[i] = '\\' then after_quote quote (i + 2)
    else after_quote quote (i + 1)
  in
  let next c i = i + 1 < length && src.[i + 1] = c in
  let rec skip i =
    if i >= length then length
    else
      match src.[i] with
      | ' ' | '\t' | '\r' | '\n' -> skip (i + 1)
      | '/' when next '/' i ->
        (match String.index_from_opt src (i + 2) '\n' with
         | None -> length
         | Some stop -> skip (stop + 1))
      | '/' when next '*' i ->
        (match String_util.find_substring ~pos:(i + 2) src "*/" with
         | None -> length
         | Some stop -> skip (stop + 2))
      | _ -> i
  in
  let equals i =
    let i = skip i in
    i < length && src.[i] = '=' && not (next '>' i || next '=' i)
  in
  let rec parameters depth i =
    let i = skip i in
    if i >= length then false
    else
      match src.[i] with
      | '\'' | '"' | '\x60' as quote -> parameters depth (after_quote quote (i + 1))
      | '=' when next '>' i -> parameters depth (i + 2)
      | '<' -> parameters (depth + 1) (i + 1)
      | '>' when depth = 1 -> equals (i + 1)
      | '>' -> parameters (depth - 1) (i + 1)
      | _ -> parameters depth (i + 1)
  in
  let assigned i =
    let i = skip i in
    if i < length && src.[i] = '<' then parameters 1 (i + 1) else equals i
  in
  let rec find i =
    let i = skip i in
    if i >= first_line then false
    else
      match src.[i] with
      | '\'' | '"' | '\x60' as quote -> find (after_quote quote (i + 1))
      | '/' -> false
      | c when in_name c ->
        let stop = end_of_name i in
        let word = String.sub src i (stop - i) in
        if not (String.equal word "type") then find stop
        else (
          let start = skip stop in
          let last = end_of_name start in
          (start < first_line && String.equal name (String.sub src start (last - start))
           && assigned last)
          || find stop)
      | _ -> find (i + 1)
  in
  find 0
;;
