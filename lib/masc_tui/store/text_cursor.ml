open Masc_tui_core

let drop_last_utf8 = Text_util.drop_last_utf8
let clamp_utf8_cursor = Text_util.clamp_utf8_cursor
let prev_utf8_boundary = Text_util.prev_utf8_boundary
let next_utf8_boundary = Text_util.next_utf8_boundary

let insert_at_cursor ~text ~cursor ~insert =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  let before = String.sub text 0 c in
  let after = String.sub text c (len - c) in
  (before ^ insert ^ after, c + String.length insert)

let backspace_at_cursor ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c <= 0 then (text, 0)
  else
    let prev = prev_utf8_boundary text c in
    (String.sub text 0 prev ^ String.sub text c (len - c), prev)

let delete_at_cursor ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c >= len then (text, c)
  else
    let next = next_utf8_boundary text c in
    (String.sub text 0 c ^ String.sub text next (len - next), c)

let move_cursor_utf8 dir ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  match dir with
  | `Left -> prev_utf8_boundary text c
  | `Right -> next_utf8_boundary text c
  | `Home -> 0
  | `End -> len

let kill_to_start ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c <= 0 then (text, 0) else (String.sub text c (len - c), 0)

let kill_word_back ~text ~cursor =
  let len = String.length text in
  let c = clamp_utf8_cursor text cursor in
  if c <= 0 then (text, 0)
  else
    let is_sep ch = Char.equal ch ' ' || Char.equal ch '\t' || Char.equal ch '/' in
    let rec skip_sep i =
      if i > 0 && is_sep text.[i - 1] then skip_sep (i - 1) else i
    in
    let rec skip_word i =
      if i > 0 && not (is_sep text.[i - 1]) then
        skip_word (prev_utf8_boundary text i)
      else i
    in
    let start = skip_word (skip_sep c) in
    (String.sub text 0 start ^ String.sub text c (len - c), start)
