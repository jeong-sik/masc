open Result.Syntax
open Mermaid_ast
module Grapheme = Masc_tui_term.Grapheme

type stroke =
  | Plain of line_style
  | Double
  | Cylinder

type cell = int * int

type box = {
  top : int;
  left : int;
  bottom : int;
  right : int;
}

(* The neighbours a line cell reaches toward. *)
type arms = {
  up : bool;
  down : bool;
  before : bool;
  after : bool;
}

let no_arms = { up = false; down = false; before = false; after = false }

type ink =
  | Reading  (* covers a line, and a line passes under it *)
  | On_an_edge  (* neither hides a line nor is hidden by one *)

type content =
  | Empty
  | Line of {
      arms : arms;
      stroke : stroke;
      rounded : bool;
    }
  | Glyph of ink * string
  | Rest_of_glyph of ink  (* the second cell of a two-cell glyph *)

type issue =
  | Unattached_text
  | Overlapping_text
  | Text_outside_canvas
  | Adjacent_graphemes
  | Control_bytes
  | Edge_label_collision

type t = {
  cells : content array array;
  cols : int;
  mutable issue : issue option;  (* the first one *)
}

let create ~rows ~cols = { cells = Array.make_matrix rows cols Empty; cols; issue = None }

let inside canvas (row, col) =
  row >= 0 && row < Array.length canvas.cells && col >= 0 && col < canvas.cols

let refuse canvas issue = if Option.is_none canvas.issue then canvas.issue <- Some issue

let failure_of_issue issue =
  Unsupported
    (match issue with
     | Unattached_text -> "a standalone zero-width character in a label"
     | Overlapping_text -> "overlapping text in a diagram"
     | Text_outside_canvas -> "text outside the diagram canvas"
     | Adjacent_graphemes -> "adjacent diagram text that combines across cells"
     | Control_bytes -> "invalid UTF-8 or terminal control characters in a diagram"
     | Edge_label_collision -> "a diagram with an edge label crossing a line")

(* ── Lines ─────────────────────────────────────────────────────────────── *)

let glyph_of_line { up; down; before; after } ~stroke ~rounded =
  let junction ~plain ~double ~cylinder =
    match stroke with
    | Plain (Solid | Dotted | Thick) -> plain
    | Double -> double
    | Cylinder -> cylinder
  in
  match (up, down, before, after) with
  | false, false, false, false -> " "
  | _, _, false, false -> (
      match stroke with
      | Plain Solid -> "│"
      | Plain Dotted -> "┆"
      | Plain Thick -> "┃"
      | Double | Cylinder -> "║")
  | false, false, _, _ -> (
      match stroke with
      | Plain Solid | Cylinder -> "─"
      | Plain Dotted -> "┄"
      | Plain Thick -> "━"
      | Double -> "═")
  | true, false, true, false ->
      junction ~plain:(if rounded then "╯" else "┘") ~double:"╝" ~cylinder:"╜"
  | true, false, false, true ->
      junction ~plain:(if rounded then "╰" else "└") ~double:"╚" ~cylinder:"╙"
  | false, true, true, false ->
      junction ~plain:(if rounded then "╮" else "┐") ~double:"╗" ~cylinder:"╖"
  | false, true, false, true ->
      junction ~plain:(if rounded then "╭" else "┌") ~double:"╔" ~cylinder:"╓"
  | true, true, true, false -> junction ~plain:"┤" ~double:"╣" ~cylinder:"╢"
  | true, true, false, true -> junction ~plain:"├" ~double:"╠" ~cylinder:"╟"
  | true, false, true, true -> junction ~plain:"┴" ~double:"╩" ~cylinder:"┴"
  | false, true, true, true -> junction ~plain:"┬" ~double:"╦" ~cylinder:"┬"
  | true, true, true, true -> junction ~plain:"┼" ~double:"╬" ~cylinder:"┼"

(* Two strokes that share a cell and differ meet as a solid one. *)
let add_arms canvas ((row, col) as cell) ~stroke ~rounded arms =
  if inside canvas cell then
    match canvas.cells.(row).(col) with
    | Empty -> canvas.cells.(row).(col) <- Line { arms; stroke; rounded }
    | Line there ->
        canvas.cells.(row).(col) <-
          Line
            { arms =
                { up = there.arms.up || arms.up
                ; down = there.arms.down || arms.down
                ; before = there.arms.before || arms.before
                ; after = there.arms.after || arms.after
                }
            ; stroke = (if there.stroke = stroke then stroke else Plain Solid)
            ; rounded = there.rounded || rounded
            }
    | Glyph (Reading, _) | Rest_of_glyph Reading -> ()
    | Glyph (On_an_edge, _) | Rest_of_glyph On_an_edge -> refuse canvas Edge_label_collision

(* Each cell reaches toward its neighbours on the run, so an end reaches one
   way and merges into whatever it touches. *)
let line canvas stroke (row, col) (last_row, last_col) =
  let add cell arms = add_arms canvas cell ~stroke ~rounded:false arms in
  if row = last_row then
    let first = Int.min col last_col and last = Int.max col last_col in
    for col = first to last do
      add (row, col) { no_arms with before = col > first; after = col < last }
    done
  else if col = last_col then
    let first = Int.min row last_row and last = Int.max row last_row in
    for row = first to last do
      add (row, col) { no_arms with up = row > first; down = row < last }
    done
  else invalid_arg "Mermaid_canvas.line: not a straight run"

let frame canvas stroke ~rounded { top; left; bottom; right } =
  let corner cell arms = add_arms canvas cell ~stroke ~rounded arms in
  corner (top, left) { no_arms with down = true; after = true };
  corner (top, right) { no_arms with down = true; before = true };
  corner (bottom, left) { no_arms with up = true; after = true };
  corner (bottom, right) { no_arms with up = true; before = true };
  let side cell arms = add_arms canvas cell ~stroke ~rounded:false arms in
  for col = left + 1 to right - 1 do
    let across = { no_arms with before = true; after = true } in
    side (top, col) across;
    side (bottom, col) across
  done;
  for row = top + 1 to bottom - 1 do
    let along = { no_arms with up = true; down = true } in
    side (row, left) along;
    side (row, right) along
  done

(* ── Text ──────────────────────────────────────────────────────────────── *)

type piece = {
  glyph : string;
  width : int;
  stop : int;  (* the byte after it *)
}

(* The grapheme clusters of a text, left to right. Bytes that no cluster of
   at least one cell covers are a piece of width 0, so they are refused and
   not dropped. *)
let pieces text =
  let found = ref [] and reached = ref 0 in
  let add stop width =
    found := { glyph = String.sub text !reached (stop - !reached); width; stop } :: !found;
    reached := stop
  in
  Grapheme.iter_sanitized_clusters text (fun ~start_offset ~end_offset ~cell_width ->
      if start_offset > !reached then add start_offset 0;
      add end_offset cell_width);
  if !reached < String.length text then add (String.length text) 0;
  List.rev !found

let has_seam_at pieces offset = List.exists (fun piece -> piece.stop = offset) pieces

(* Whether two glyphs side by side stay two once the row is a string, even
   if the one they would form takes as many cells. *)
let stay_apart left right = has_seam_at (pieces (left ^ right)) (String.length left)

(* What a reader sees on a cell, [None] off the canvas. *)
let rec shown canvas ((row, col) as cell) =
  if not (inside canvas cell) then None
  else
    match canvas.cells.(row).(col) with
    | Empty -> Some " "
    | Line { arms; stroke; rounded } -> Some (glyph_of_line arms ~stroke ~rounded)
    | Glyph (_, glyph) -> Some glyph
    | Rest_of_glyph _ -> shown canvas (row, col - 1)

let takes ink = function
  | Empty -> Ok ()
  | Line _ -> (
      match ink with
      | Reading -> Ok ()
      | On_an_edge -> Error Edge_label_collision)
  | Glyph _ | Rest_of_glyph _ -> Error Overlapping_text

let check holds issue = if holds then Ok () else Error issue

(* The seams between the parts, as offsets into the text they make. *)
let seams parts =
  List.fold_left_map
    (fun offset part ->
      let stop = offset + String.length part in
      (stop, stop))
    0 parts
  |> snd
  |> List.filter (fun offset -> offset > 0)

let write canvas ink (row, col) parts =
  let text = String.concat "" parts in
  let* () = check (String.equal (Grapheme.sanitize_controls text) text) Control_bytes in
  match pieces text with
  | [] -> Ok ()
  | first :: _ as pieces ->
      let last = List.fold_left (fun _ piece -> piece) first pieces in
      let width = List.fold_left (fun cells piece -> cells + piece.width) 0 pieces in
      let* () = check (List.for_all (fun piece -> piece.width > 0) pieces) Unattached_text in
      let* () = check (List.for_all (has_seam_at pieces) (seams parts)) Adjacent_graphemes in
      let* () =
        check (inside canvas (row, col) && col + width <= canvas.cols) Text_outside_canvas
      in
      let* () =
        Masc_result_list.iter (takes ink) (List.init width (fun k -> canvas.cells.(row).(col + k)))
      in
      let apart_from_left =
        match shown canvas (row, col - 1) with
        | None -> true
        | Some left -> stay_apart left first.glyph
      and apart_from_right =
        match shown canvas (row, col + width) with
        | None -> true
        | Some right -> stay_apart last.glyph right
      in
      let* () = check (apart_from_left && apart_from_right) Adjacent_graphemes in
      let place col piece =
        canvas.cells.(row).(col) <- Glyph (ink, piece.glyph);
        for k = 1 to piece.width - 1 do
          canvas.cells.(row).(col + k) <- Rest_of_glyph ink
        done;
        col + piece.width
      in
      let (_ : int) = List.fold_left place col pieces in
      Ok ()

let put canvas ink cell parts =
  match canvas.issue with
  | Some _ -> ()
  | None -> Result.iter_error (refuse canvas) (write canvas ink cell parts)

let text canvas cell parts = put canvas Reading cell parts

let edge_label canvas cell label = put canvas On_an_edge cell [ label ]

let glyph canvas ((row, col) as cell) glyph =
  let already_there =
    inside canvas cell
    &&
    match canvas.cells.(row).(col) with
    | Glyph (Reading, there) -> String.equal there glyph
    | Glyph (On_an_edge, _) | Rest_of_glyph _ | Line _ | Empty -> false
  in
  if not already_there then put canvas Reading cell [ glyph ]

(* ── Rows ──────────────────────────────────────────────────────────────── *)

let row_text cells =
  let written = Buffer.create (Array.length cells) in
  Array.iter
    (function
      | Empty -> Buffer.add_char written ' '
      | Line { arms; stroke; rounded } ->
          Buffer.add_string written (glyph_of_line arms ~stroke ~rounded)
      | Glyph (_, glyph) -> Buffer.add_string written glyph
      | Rest_of_glyph _ -> ())
    cells;
  let text = Buffer.contents written in
  let rec trimmed length =
    if length > 0 && text.[length - 1] = ' ' then trimmed (length - 1) else length
  in
  String.sub text 0 (trimmed (String.length text))

let rows canvas =
  match canvas.issue with
  | Some issue -> Error (failure_of_issue issue)
  | None -> Ok (Array.to_list (Array.map row_text canvas.cells))
