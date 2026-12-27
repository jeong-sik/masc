open Mermaid_ast
module Canvas = Mermaid_canvas

let display_width = Masc_tui_term.Grapheme.display_width

let box_height = 3
let box_padding = 4 (* a border and a space on each side of a text *)
let text_inset = 2 (* the border and the space before that text *)
let column_gap = 3 (* cells between two participants, before a text needs more *)

(* A message to oneself loops out to the right of its lifeline: the line
   goes three cells out and back, its text sits one cell past that. *)
let loop_reach = 3
let loop_text = loop_reach + 1

(* Message text starts two cells past the near lifeline and ends one before
   the far one. *)
let message_inset = 2
let message_margin = message_inset + 1

(* ── Columns ───────────────────────────────────────────────────────────── *)

(* The first cell of each participant's box and how many it takes. *)
type columns = {
  lefts : int array;
  widths : int array;
}

let lifeline columns k = columns.lefts.(k) + (columns.widths.(k) / 2)
let right_edge columns k = columns.lefts.(k) + columns.widths.(k)

let line_up ~widths ~gaps =
  let lefts = Array.make (Array.length widths) 0 in
  for k = 1 to Array.length widths - 1 do
    lefts.(k) <- lefts.(k - 1) + widths.(k - 1) + gaps.(k - 1)
  done;
  { lefts; widths }

(* The participants far enough apart for every text between and beside them,
   and the cells the texts take past the last one. A gap only grows, so the
   room made for one event still holds after the next. *)
let columns_for ~widths events =
  let last = Array.length widths - 1 in
  let gaps = Array.make (last + 1) column_gap in
  let past_last = ref 0 in
  let widen k missing = gaps.(k) <- gaps.(k) + Int.max 0 missing in
  (* A text beside participant [k] ends before [stop]. The next participant
     starts at least [margin] after it. *)
  let ends_beside columns k stop ~margin =
    if k = last then past_last := Int.max !past_last (stop - right_edge columns k)
    else widen k (stop + margin - columns.lefts.(k + 1))
  in
  let rec make_room event =
    let columns = line_up ~widths ~gaps in
    match event with
    | Message { m_from; m_to; m_text; _ } when m_from = m_to ->
        ends_beside columns m_from ~margin:0
          (lifeline columns m_from + loop_text + display_width m_text + 1)
    | Message { m_from; m_to; m_text; _ } ->
        let near = Int.min m_from m_to and far = Int.max m_from m_to in
        let between = lifeline columns far - lifeline columns near in
        widen (far - 1) (display_width m_text + message_margin - between)
    | Note { n_first; n_last; n_text } ->
        ends_beside columns n_last ~margin:column_gap
          (columns.lefts.(n_first) + display_width n_text + box_padding)
    | Block { opening; more } ->
        List.iter (fun section -> List.iter make_room section.s_events) (opening :: more)
  in
  List.iter make_room events;
  (line_up ~widths ~gaps, !past_last)

(* ── Frames ────────────────────────────────────────────────────────────── *)

let heading { s_word; s_label; s_events = _ } =
  if String.equal s_label "" then [ " "; s_word; " " ] else [ " "; s_word; " "; s_label; " " ]

(* The cells of a frame's edge that its heading leaves free: two before it
   and one after. *)
let heading_margin = text_inset + 1

(* How deep the frames nest, and the cells the longest heading needs. A frame
   stands one cell inside the one around it, on both sides. *)
let rec frames ~depth found = function
  | Message _ | Note _ -> found
  | Block { opening; more } ->
      List.fold_left
        (fun (deepest, cells) section ->
          let heading_cells = display_width (String.concat "" (heading section)) in
          List.fold_left
            (frames ~depth:(depth + 1))
            ( Int.max deepest (depth + 1)
            , Int.max cells ((2 * depth) + heading_margin + heading_cells) )
            section.s_events)
        found (opening :: more)

(* ── Events ────────────────────────────────────────────────────────────── *)

let message_rows = 2 (* its text, then its line *)
let loop_rows = 3 (* its text, then the way out and the way back *)

let rec rows_of = function
  | Message { m_from; m_to; _ } -> if m_from = m_to then loop_rows else message_rows
  | Note _ -> box_height
  | Block { opening; more } ->
      (* A row for each heading and one for the end. *)
      List.fold_left (fun rows section -> rows + 1 + rows_of_all section.s_events) 1 (opening :: more)

and rows_of_all events = List.fold_left (fun rows event -> rows + rows_of event) 0 events

type sheet = {
  canvas : Canvas.t;
  width : int;
  columns : columns;  (* where they stand on the canvas *)
}

let head_glyph head ~rightward =
  match (head, rightward) with
  | Head_arrow, true -> ">"
  | Head_arrow, false -> "<"
  | Head_cross, _ -> "x"

let draw_loop canvas row ~at ~style ~head text =
  let line = Canvas.line canvas (Plain style) in
  Canvas.text canvas (row, at + loop_text) [ text ];
  line (row + 1, at) (row + 1, at + loop_reach);
  line (row + 1, at + loop_reach) (row + 2, at + loop_reach);
  line (row + 2, at + 1) (row + 2, at + loop_reach);
  Canvas.glyph canvas (row + 2, at + 1) (head_glyph head ~rightward:false)

let draw_message canvas row ~from ~target ~style ~head text =
  Canvas.text canvas (row, Int.min from target + message_inset) [ text ];
  Canvas.line canvas (Plain style) (row + 1, from) (row + 1, target);
  let rightward = target > from in
  let beside_target = if rightward then target - 1 else target + 1 in
  Canvas.glyph canvas (row + 1, beside_target) (head_glyph head ~rightward)

let repeat count glyph = String.concat "" (List.init count (fun _ -> glyph))

(* A note covers the lifelines it sits over, so its border is text and not
   lines, which would merge with them. *)
let draw_note { canvas; columns; _ } row ~first ~last text =
  let left = columns.lefts.(first) in
  let words = display_width text in
  let width = Int.max (right_edge columns last - left) (words + box_padding) in
  let edge start stop = [ start; repeat (width - 2) "─"; stop ] in
  Canvas.text canvas (row, left) (edge "┌" "┐");
  Canvas.text canvas (row + 1, left)
    [ "│ "; text; String.make (width - text_inset - words - 1) ' '; "│" ];
  Canvas.text canvas (row + 2, left) (edge "└" "┘")

(* Draws an event from [row] down and answers with the row after it. *)
let rec draw_event sheet ~depth row event =
  let { canvas; columns; _ } = sheet in
  match event with
  | Message { m_from; m_to; m_text; m_style = style; m_head = head } ->
      let from = lifeline columns m_from in
      if m_from = m_to then draw_loop canvas row ~at:from ~style ~head m_text
      else draw_message canvas row ~from ~target:(lifeline columns m_to) ~style ~head m_text;
      row + rows_of event
  | Note { n_first; n_last; n_text } ->
      draw_note sheet row ~first:n_first ~last:n_last n_text;
      row + rows_of event
  | Block { opening; more } ->
      let left = depth and right = sheet.width - 1 - depth in
      let draw_section style row section =
        Canvas.line canvas (Plain style) (row, left) (row, right);
        Canvas.text canvas (row, left + text_inset) (heading section);
        List.fold_left (draw_event sheet ~depth:(depth + 1)) (row + 1) section.s_events
      in
      let last = List.fold_left (draw_section Dotted) (draw_section Solid row opening) more in
      Canvas.line canvas (Plain Solid) (row, left) (last, left);
      Canvas.line canvas (Plain Solid) (row, right) (last, right);
      Canvas.line canvas (Plain Solid) (last, left) (last, right);
      last + 1

let draw_participant canvas columns ~rows k { alias; pid = _ } =
  let left = columns.lefts.(k) in
  Canvas.frame canvas (Plain Solid) ~rounded:false
    { top = 0; left; bottom = box_height - 1; right = right_edge columns k - 1 };
  Canvas.text canvas (1, left + text_inset) [ alias ];
  let at = lifeline columns k in
  Canvas.line canvas (Plain Solid) (box_height - 1, at) (rows - 1, at)

let render ~cols { participants; events } =
  match (participants, events) with
  | [], [] -> Ok []
  | [], _ :: _ -> Error (Unsupported "a sequence diagram with events but no participants")
  | _ :: _, _ ->
      let widths =
        Array.of_list
          (List.map (fun person -> display_width person.alias + box_padding) participants)
      in
      let columns, past_last = columns_for ~widths events in
      let margin, heading_cells = List.fold_left (frames ~depth:0) (0, 0) events in
      let width =
        Int.max heading_cells
          (margin + right_edge columns (Array.length widths - 1) + past_last + margin)
      in
      if width > cols then Error (Too_wide { cells = width; cols; turning_it_fits = None })
      else
        let first_row = box_height + 1 in
        let rows = first_row + rows_of_all events + 1 in
        let canvas = Canvas.create ~rows ~cols:width in
        let columns =
          { columns with lefts = Array.map (fun left -> margin + left) columns.lefts }
        in
        List.iteri (draw_participant canvas columns ~rows) participants;
        let (_ : int) =
          List.fold_left (draw_event { canvas; width; columns } ~depth:0) first_row events
        in
        Canvas.rows canvas
