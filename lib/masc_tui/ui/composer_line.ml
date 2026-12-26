module Grapheme = Masc_tui_term.Grapheme

let locate text ~cursor =
  let before = String.sub text 0 cursor in
  match String.rindex_opt before '\n' with
  | None -> (0, cursor)
  | Some newline ->
      let line =
        String.fold_left
          (fun count char -> if Char.equal char '\n' then count + 1 else count)
          0 before
      in
      (line, cursor - newline - 1)

(* The clusters from column [from] on, up to the first that does not fit
   [width], and the column they start at: a wide cluster that straddles [from]
   is left out. *)
let slice line ~from ~width =
  let taken = Buffer.create width in
  let column = ref 0 in
  let start = ref None in
  let room = ref (Some width) in
  Grapheme.iter_clusters line
    (fun ~text ~start_offset ~end_offset ~cell_width ->
      (match !room with
       | Some left when !column >= from ->
           if Option.is_none !start then start := Some !column;
           if cell_width <= left then begin
             Buffer.add_substring taken text start_offset (end_offset - start_offset);
             room := Some (left - cell_width)
           end
           else room := None
       | Some _ | None -> ());
      column := !column + cell_width);
  (Buffer.contents taken, Option.value !start ~default:from)

(* Below this width an arrow would cost more than it tells. *)
let least_width_with_arrows = 8

let pan ~max_width ~cursor_byte line =
  if max_width <= 0 then ("", 0)
  else
    let cursor_byte = Int.max 0 (Int.min (String.length line) cursor_byte) in
    let cursor = Grapheme.display_width (String.sub line 0 cursor_byte) in
    let line_width = Grapheme.display_width line in
    let start_of_line ~width =
      Grapheme.truncate_to_width ~max_width:width ~ellipsis:"" line
    in
    (* The cursor stands in the last of [width] columns. *)
    let up_to_cursor ~least ~width =
      let text, start =
        slice line ~from:(Int.max least (cursor - (width - 1))) ~width
      in
      (text, Int.max 0 (Int.min (width - 1) (cursor - start)))
    in
    if line_width <= max_width then (line, cursor)
    else if max_width < least_width_with_arrows then
      if cursor < max_width then (start_of_line ~width:max_width, cursor)
      else up_to_cursor ~least:0 ~width:max_width
    else if cursor < max_width - 1 then
      (start_of_line ~width:(max_width - 1) ^ "›", cursor)
    else
      let more_right =
        Int.max 1 (cursor - (max_width - 2)) + (max_width - 1) < line_width
      in
      let text, at =
        up_to_cursor ~least:1
          ~width:(if more_right then max_width - 2 else max_width - 1)
      in
      ("‹" ^ text ^ (if more_right then "›" else ""), at + 1)
