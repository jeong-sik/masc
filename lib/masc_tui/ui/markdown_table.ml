module Color = Masc_tui_term.Color
module Glyph = Masc_tui_core.Glyph
module Grapheme = Masc_tui_term.Grapheme
module Style = Masc_tui_term.Style
module Line = Markdown_line
module Page = Markdown_page
module Table = Cmarkit.Block.Table

(* A row, with its cells as ['cell]. *)
type 'cell row = Rule | Cells of Style.t * 'cell list

let rows (page : Page.t) layout table =
  let header =
    Typography.structure ~bg:(Color.of_rgb page.theme.surface_2) ~bold:true page.theme
  in
  List.map
    (fun ((row, _), _) ->
      match row with
      | `Header cells -> Cells (header, List.map fst cells)
      | `Sep _ -> Rule
      | `Data cells -> Cells (Page.base layout, List.map fst cells))
    (Table.rows table)

let draw_below page layout rows =
  let marker = Line.span (Page.hairline page) (Glyph.to_utf8 Glyph.Box_v ^ " ") in
  List.iter
    (function
      | Rule -> ()
      | Cells (style, cells) ->
          Page.rule page layout (Page.room page layout);
          List.iter
            (fun cell ->
              let around = Page.inset page layout ~first:marker ~rest:(Line.span style "  ") in
              Page.inline page (Page.with_base style around) cell)
            cells)
    rows

(* Each cell's unwrapped rows, one cell for each column. *)
let read page ~columns = function
  | Rule -> Rule
  | Cells (style, cells) ->
      let cells = List.take columns cells in
      let missing = List.init (columns - List.length cells) (fun _ -> []) in
      Cells (style, List.map (Page.inline_rows page ~base:style) cells @ missing)

let widest (one : Layout.content_width) (other : Layout.content_width) :
    Layout.content_width =
  {
    min_content = Int.max one.min_content other.min_content;
    max_content = Int.max one.max_content other.max_content;
  }

(* As {!Line.wrap} breaks it: at spaces inside a span and between spans. *)
let size_of_cell rows : Layout.content_width =
  let word_width (span : Line.span) =
    String.split_on_char ' ' span.text
    |> List.fold_left (fun width word -> Int.max width (Grapheme.display_width word)) 0
  in
  List.fold_left
    (fun size spans ->
      widest size
        {
          Layout.min_content =
            List.fold_left (fun width span -> Int.max width (word_width span)) 0 spans;
          max_content = Line.width_of spans;
        })
    { Layout.min_content = 1; max_content = 1 }
    rows

(* A column that has to wrap keeps the wrapper's least width, so its rows never
   spill into the next column. *)
let widths ~room ~gap ~columns rows =
  let size_of_row = function
    | Rule -> List.init columns (fun _ -> size_of_cell [])
    | Cells (_, cells) -> List.map size_of_cell cells
  in
  List.fold_left
    (fun sizes row -> List.map2 widest sizes (size_of_row row))
    (size_of_row Rule) rows
  |> List.map (fun (size : Layout.content_width) ->
         let least = Int.min size.max_content Line.least_width in
         { size with min_content = Int.max size.min_content least })
  |> Layout.fit_content ~total:room ~gap

let rec separated separator = function
  | ([] | [ _ ]) as cells -> List.concat cells
  | cell :: rest -> cell @ (separator :: separated separator rest)

let draw_beside page layout ~columns ~separator ~gap rows =
  let rows = List.map (read page ~columns) rows in
  let widths = widths ~room:(Page.room page layout) ~gap ~columns rows in
  let table_width = List.fold_left ( + ) (gap * (columns - 1)) widths in
  let wrap width rows =
    List.concat_map (Line.wrap ~width ~prefix:[] ~continuation:[]) rows
  in
  let rec draw_cells style cells =
    if List.exists (fun lines -> not (List.is_empty lines)) cells then begin
      let top width = function
        | [] -> Line.pad ~width style []
        | (line : Line.t) :: _ -> Line.pad ~width style line.spans
      in
      let spans = separated separator (List.map2 top widths cells) in
      Page.push page [ Line.of_spans (Page.prefix page layout @ spans) ];
      draw_cells style (List.map (List.drop 1) cells)
    end
  in
  List.iter
    (function
      | Rule -> Page.rule page layout table_width
      | Cells (style, cells) -> draw_cells style (List.map2 wrap widths cells))
    rows

let draw page layout table =
  let columns = Table.col_count table in
  let separator =
    Line.span (Page.hairline page) (" " ^ Glyph.to_utf8 Glyph.Box_v ^ " ")
  in
  let gap = Line.width_of [ separator ] in
  let share = (Page.room page layout - (gap * (columns - 1))) / Int.max 1 columns in
  let rows = rows page layout table in
  if share < Line.least_width then draw_below page layout rows
  else draw_beside page layout ~columns ~separator ~gap rows
