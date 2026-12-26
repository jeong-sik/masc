module Block = Cmarkit.Block
module Cell_grid = Masc_tui_term.Cell_grid
module Color = Masc_tui_term.Color
module Glyph = Masc_tui_core.Glyph
module Grapheme = Masc_tui_term.Grapheme
module Graphics = Masc_tui_term.Graphics
module Style = Masc_tui_term.Style
module Theme = Masc_tui_core.Theme
module Line = Markdown_line
module Page = Markdown_page
module Source = Markdown_source

(* ------------------------------------------------------------------ *)
(* Images *)

let whisper (page : Page.t) = Line.span (Typography.whisper ~bg:page.bg page.theme)

let draw_embedded_image page layout (image : Graphics.embedded_png) =
  let cols = Page.room page layout in
  (* A cell is about twice as high as it is wide. *)
  let rows = Int.min 8 (Int.max 3 (((cols * image.height / image.width) + 1) / 2)) in
  Page.reserve page layout (Cell_grid.Embedded_png image) ~rows
    (whisper page (Printf.sprintf "%d×%d px" image.width image.height))

(* The embed list carries no MIME type, so the graphics layer asks the server
   for a PNG rendition where the terminal needs one. *)
let draw_retained_image page layout (image : Markdown_inline.embed_image) =
  Page.rows page layout [ [ whisper page image.label ] ];
  Page.reserve page layout
    (Cell_grid.Retained_image { path = image.path; mime_type = None })
    ~rows:image.rows
    (whisper page image.fallback)

let draw_paragraph (page : Page.t) layout text =
  match Markdown_inline.alone ~source:page.source ~embeds:page.embeds text with
  | Some image -> draw_retained_image page layout image
  | None ->
      Page.inline page layout text;
      Option.iter
        (draw_embedded_image page layout)
        (Source.embedded_png page.source text)

(* ------------------------------------------------------------------ *)
(* What stands around a block *)

let behind_rail page layout style =
  let rail = Line.span style (Glyph.to_utf8 Glyph.Left_rail ^ " ") in
  Page.inset page layout ~first:rail ~rest:rail

(* The text begins the block, and the rows below stand under its end. *)
let hanging page layout style text =
  let under = String.make (Grapheme.display_width text) ' ' in
  Page.inset page layout ~first:(Line.span style text)
    ~rest:(Line.span (Page.base layout) under)

let callout_name (page : Page.t) kind =
  let status = Typography.status ~bg:page.bg ~bold:true page.theme in
  match kind with
  | Source.Callout_note -> (status Theme.Status_active, "ℹ Note")
  | Source.Callout_tip -> (status Theme.Status_ok, "✦ Tip")
  | Source.Callout_important ->
      (Typography.accent ~bg:page.bg ~bold:true page.theme, "◈ Important")
  | Source.Callout_warning -> (status Theme.Status_attention, "⚠ Warning")
  | Source.Callout_caution -> (status Theme.Status_critical, "⛔ Caution")

let item_marker (page : Page.t) item =
  let { Page.bg; theme; _ } = page in
  let quiet = Typography.whisper ~bg ~italic:false theme in
  match Block.List_item.ext_task_marker item with
  | Some (marker, _) -> (
      match Block.List_item.task_status_of_task_marker marker with
      | `Checked ->
          ( Typography.status ~bg ~bold:true theme Theme.Status_ok,
            Glyph.to_utf8 Glyph.Check_mark )
      | `Unchecked -> (quiet, Glyph.to_utf8 Glyph.Live_idle)
      | `Cancelled -> (quiet, "−")
      | `Other marker ->
          let text = Buffer.create 4 in
          Buffer.add_utf_8_uchar text marker;
          (quiet, Buffer.contents text))
  | None -> (
      match fst (Block.List_item.marker item) with
      | "-" | "*" | "+" ->
          (Typography.accent ~bg ~bold:true theme, Glyph.to_utf8 Glyph.Separator_dot)
      | number -> (Typography.structure ~bg theme, number))

(* ------------------------------------------------------------------ *)

let draw_heading (page : Page.t) layout heading =
  let level = Block.Heading.level heading and text = Block.Heading.inline heading in
  let style =
    if level <= 2 then Typography.anchor ~bg:page.bg page.theme
    else Typography.structure ~bg:page.bg ~bold:true page.theme
  in
  Page.inline page (Page.with_base style layout) text;
  if level = 1 then
    Page.rule page layout
      (Int.max 12 (Grapheme.display_width (Source.plain_text text) + 2))

let draw_source page layout lines =
  Page.rows page layout
    (List.map (fun text -> [ Line.span (Page.base layout) text ]) lines)

let rec draw (page : Page.t) layout = function
  | Block.Blocks (blocks, _) -> List.iter (draw page layout) blocks
  | Block.Blank_line _ -> Page.rows page layout [ [] ]
  | Block.Paragraph (paragraph, meta) -> (
      match Source.table_of_paragraph page.source meta with
      | Some table -> draw page layout table
      | None -> draw_paragraph page layout (Block.Paragraph.inline paragraph))
  | Block.Block_quote (quote, _) -> draw_quote page layout (Block.Block_quote.block quote)
  | Block.Heading (heading, _) -> draw_heading page layout heading
  | Block.Thematic_break _ -> Page.rule page layout page.width
  | Block.Code_block (code, _) | Block.Ext_math_block (code, _) ->
      Markdown_fence.draw page layout code
  | Block.Html_block (lines, _) -> draw_source page layout (List.map fst lines)
  | Block.List (items, _) ->
      List.iter (fun (item, _) -> draw_item page layout item) (Block.List'.items items)
  | Block.Ext_table (table, _) -> Markdown_table.draw page layout table
  | Block.Ext_footnote_definition (footnote, _) ->
      let label = Cmarkit.Label.text_to_string (Block.Footnote.label footnote) in
      let style = Typography.structure ~bg:page.bg page.theme in
      draw page
        (hanging page layout style ("[" ^ label ^ "]: "))
        (Block.Footnote.block footnote)
  | Block.Link_reference_definition (definition, meta) ->
      (* Log lines such as "[ERROR]: timeout" also parse as definitions. *)
      if not (Source.is_referenced page.source definition) then
        draw_source page layout (Source.lines page.source meta)
  | _ -> ()

and draw_quote (page : Page.t) layout quoted =
  match Source.callout_of_quote quoted with
  | Some { Source.kind; first; rest } ->
      let style, name = callout_name page kind in
      let inside = behind_rail page layout style in
      Page.rows page inside [ [ Line.span style name ] ];
      let body = Page.with_base (Typography.primary ~bg:page.bg page.theme) inside in
      Option.iter (Page.inline page body) first;
      List.iter (draw page body) rest
  | None ->
      let rail =
        Style.make ~fg:(Color.of_rgb page.theme.border_inactive) ~bg:page.bg ()
      in
      let inside = behind_rail page layout rail in
      let quiet = Typography.whisper ~bg:page.bg page.theme in
      draw page (Page.with_base quiet inside) quoted

and draw_item page layout item =
  let style, marker = item_marker page item in
  let inside = hanging page layout style (marker ^ " ") in
  match Block.List_item.block item with
  | Block.Blocks ([], _) -> Page.rows page inside [ [] ]
  | block -> draw page inside block

let lines ~theme ~width ~osc8 ~embeds ~base source =
  let page, layout = Page.create ~source ~theme ~width ~osc8 ~embeds ~base in
  draw page layout (Source.block source);
  Page.lines page
