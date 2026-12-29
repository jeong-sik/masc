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

type slice = {
  text : string;
  start : int;  (* the columns of the line that [text] takes *)
  stop : int;
}

(* The clusters from column [from] on, up to the first that does not fit
   [width]. A wide cluster that straddles [from] is left out, so the slice
   starts at the next one, or at the end of the line. *)
let slice line ~from ~width =
  let taken = Buffer.create width in
  let column = ref 0 in
  let span = ref None in
  let full = ref false in
  Grapheme.iter_clusters line
    (fun ~text ~start_offset ~end_offset ~cell_width ->
      let here = !column in
      column := here + cell_width;
      if here >= from && not !full then begin
        let start, stop = Option.value !span ~default:(here, here) in
        full := !column - start > width;
        if not !full then
          Buffer.add_substring taken text start_offset (end_offset - start_offset);
        span := Some (start, if !full then stop else !column)
      end);
  let start, stop = Option.value !span ~default:(!column, !column) in
  { text = Buffer.contents taken; start; stop }

(* The columns of the cluster the cursor stands before. At the end of the line
   the cursor takes a column of its own. *)
let width_at_cursor line ~cursor_byte =
  let width = ref None in
  Grapheme.iter_clusters
    (String.sub line cursor_byte (String.length line - cursor_byte))
    (fun ~text:_ ~start_offset:_ ~end_offset:_ ~cell_width ->
      if Option.is_none !width then width := Some (Int.max 1 cell_width));
  Option.value !width ~default:1

(* Below this width an arrow would cost more than it tells. *)
let least_width_with_arrows = 8

let pan ~max_width ~cursor_byte line =
  let cursor_byte = Int.max 0 (Int.min (String.length line) cursor_byte) in
  let cursor = Grapheme.display_width (String.sub line 0 cursor_byte) in
  let line_width = Grapheme.display_width line in
  if max_width <= 0 then ("", 0)
  else
    let past_cursor = cursor + width_at_cursor line ~cursor_byte in
    if line_width <= max_width && past_cursor <= max_width then (line, cursor)
    else
      (* From the start of the line, or from as far on as shows the cluster at
         the cursor in the last columns. *)
      let up_to_cursor ~width =
        slice line ~from:(Int.max 0 (Int.min cursor (past_cursor - width))) ~width
      in
      let cursor_in shown = Int.max 0 (cursor - shown.start) in
      if max_width < least_width_with_arrows then
        let shown = up_to_cursor ~width:max_width in
        (shown.text, cursor_in shown)
      else
        let shown = up_to_cursor ~width:(max_width - 1) in
        if shown.start = 0 then (shown.text ^ "›", cursor)
        else
          let shown =
            if shown.stop = line_width then shown
            else up_to_cursor ~width:(max_width - 2)
          in
          let more = if shown.stop = line_width then "" else "›" in
          ("‹" ^ shown.text ^ more, cursor_in shown + 1)
