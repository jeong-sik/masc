let insert ~text ~cursor added =
  let c = Text_util.clamp_utf8_cursor text cursor in
  ( String.sub text 0 c ^ added ^ String.sub text c (String.length text - c)
  , c + String.length added )

(* What is left of [text] without the bytes from [first] up to [last], with the
   cursor where they were. *)
let cut text ~first ~last =
  ( String.sub text 0 first ^ String.sub text last (String.length text - last)
  , first )

let backspace ~text ~cursor =
  let c = Text_util.clamp_utf8_cursor text cursor in
  cut text ~first:(Text_util.prev_utf8_boundary text c) ~last:c

let delete ~text ~cursor =
  let c = Text_util.clamp_utf8_cursor text cursor in
  cut text ~first:c ~last:(Text_util.next_utf8_boundary text c)

let between_words = function
  | ' ' | '\t' | '\n' | '\r' | '/' -> true
  | _ -> false

let word_left ~text ~cursor =
  let rec skip_gap i =
    if i > 0 && between_words text.[i - 1] then skip_gap (i - 1) else i
  in
  let rec skip_word i =
    if i > 0 && not (between_words text.[i - 1]) then
      skip_word (Text_util.prev_utf8_boundary text i)
    else i
  in
  skip_word (skip_gap (Text_util.clamp_utf8_cursor text cursor))

let word_right ~text ~cursor =
  let len = String.length text in
  let rec skip_word i =
    if i < len && not (between_words text.[i]) then
      skip_word (Text_util.next_utf8_boundary text i)
    else i
  in
  let rec skip_gap i =
    if i < len && between_words text.[i] then skip_gap (i + 1) else i
  in
  skip_gap (skip_word (Text_util.clamp_utf8_cursor text cursor))

let kill_word ~text ~cursor =
  let c = Text_util.clamp_utf8_cursor text cursor in
  cut text ~first:(word_left ~text ~cursor:c) ~last:c

let line_start ~text ~cursor =
  let rec scan i =
    if i > 0 && not (Char.equal text.[i - 1] '\n') then scan (i - 1) else i
  in
  scan (Text_util.clamp_utf8_cursor text cursor)

let line_end ~text ~cursor =
  let len = String.length text in
  let rec scan i =
    if i < len && not (Char.equal text.[i] '\n') then scan (i + 1) else i
  in
  scan (Text_util.clamp_utf8_cursor text cursor)

let kill_line_start ~text ~cursor =
  let c = Text_util.clamp_utf8_cursor text cursor in
  let start = line_start ~text ~cursor:c in
  if start = c then backspace ~text ~cursor:c else cut text ~first:start ~last:c

let move dir ~text ~cursor =
  match dir with
  | `Left ->
      Text_util.prev_utf8_boundary text (Text_util.clamp_utf8_cursor text cursor)
  | `Right ->
      Text_util.next_utf8_boundary text (Text_util.clamp_utf8_cursor text cursor)
  | `Home -> 0
  | `End -> String.length text
