let max_display_bytes = 240

(* Collapse runs of ASCII whitespace, drop C0/C1/BiDi control characters, replace
   invalid UTF-8 bytes with U+FFFD, and truncate on a valid UTF-8 codepoint
   boundary so an HTML error page never buries the actionable diagnosis or
   injects terminal escape sequences. *)
let display text =
  let len = String.length text in
  let buf = Buffer.create (min len max_display_bytes) in
  let is_dropped_codepoint cp =
    (cp >= 0x80 && cp <= 0x9F)
    || cp = 0x061C
    || cp = 0x200E
    || cp = 0x200F
    || (cp >= 0x202A && cp <= 0x202E)
    || (cp >= 0x2066 && cp <= 0x2069)
  in
  let rec loop i in_space =
    if i >= len then false
    else
      let decode = String.get_utf_8_uchar text i in
      let step = max 1 (Uchar.utf_decode_length decode) in
      let valid = Uchar.utf_decode_is_valid decode in
      let cp = if valid then Uchar.to_int (Uchar.utf_decode_uchar decode) else -1 in
      let is_ascii_ws =
        (step = 1 && Char.Ascii.is_white text.[i])
        || (valid && (cp = 0x2028 || cp = 0x2029))
      in
      let is_dropped_control =
        if step = 1 then (not is_ascii_ws) && Char.Ascii.is_control text.[i]
        else valid && is_dropped_codepoint cp
      in
      if is_ascii_ws then
        loop (i + step) (Buffer.length buf > 0)
      else if is_dropped_control then
        loop (i + step) in_space
      else
        let need_space = in_space && Buffer.length buf > 0 in
        (* U+FFFD replacement character encodes as 3 bytes in UTF-8. *)
        let emitted_bytes = if valid then step else 3 in
        let added = emitted_bytes + if need_space then 1 else 0 in
        if Buffer.length buf + added > max_display_bytes then true
        else (
          if need_space then Buffer.add_char buf ' ';
          if valid then Buffer.add_substring buf text i step
          else Buffer.add_utf_8_uchar buf Uchar.rep;
          loop (i + step) false)
  in
  let truncated = loop 0 false in
  if truncated then Buffer.add_string buf "...";
  Buffer.contents buf

let description pairs =
  match List.assoc_opt "error_description" pairs with
  | Some (`String value) ->
    let cleaned = display value in
    if String.equal cleaned "" then None else Some cleaned
  | Some _ | None -> None

let refusal ~code ~description ~raw_summary =
  match code, description with
  | Some code, Some description -> Printf.sprintf "%s (%s)" code description
  | Some code, None -> code
  | None, Some description -> description
  | None, None -> if String.equal raw_summary "" then "empty response body" else raw_summary
