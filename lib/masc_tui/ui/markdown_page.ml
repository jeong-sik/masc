module Cell_grid = Masc_tui_term.Cell_grid
module Color = Masc_tui_term.Color
module Glyph = Masc_tui_core.Glyph
module Grapheme = Masc_tui_term.Grapheme
module Style = Masc_tui_term.Style
module Theme = Masc_tui_core.Theme
module Line = Markdown_line

type t = {
  source : Markdown_source.t;
  theme : Theme.t;
  width : int;
  osc8 : bool;
  embeds : Markdown_inline.embed list;
  bg : Color.t;
  mutable rev_rows : Line.t list;
  mutable height : int;
}

type prefix = { first : Line.span; rest : Line.span; first_row : int }

type layout = {
  base : Style.t;
  prefixes : prefix list;  (* innermost first *)
}

let create ~source ~theme ~width ~osc8 ~embeds ~(base : Style.t) =
  ( { source; theme; width; osc8; embeds; bg = base.bg; rev_rows = []; height = 0 },
    { base; prefixes = [] } )

let lines page =
  match page.rev_rows with
  | [] -> [ Line.of_spans [] ]
  | rows -> List.rev rows

let push page rows =
  page.height <- page.height + List.length rows;
  page.rev_rows <- List.rev_append rows page.rev_rows

let base layout = layout.base
let with_base base layout = { layout with base }

let inset page layout ~first ~rest =
  { layout with prefixes = { first; rest; first_row = page.height } :: layout.prefixes }

let fitting page layout select =
  let rec fit left shown = function
    | prefix :: outer when left > 0 ->
        let span = select prefix in
        let used = Grapheme.display_width span.Line.text in
        if used <= left then fit (left - used) (span :: shown) outer else shown
    | [] | _ :: _ -> shown
  in
  fit (page.width - Line.least_width) [] layout.prefixes

let prefix page layout =
  fitting page layout (fun prefix ->
      if prefix.first_row = page.height then prefix.first else prefix.rest)

let continuation page layout = fitting page layout (fun prefix -> prefix.rest)
let room page layout = page.width - Line.width_of (continuation page layout)

let wrap page layout spans =
  Line.wrap ~width:page.width ~prefix:(prefix page layout)
    ~continuation:(continuation page layout) spans

(* One at a time: the first row of a layout begins unlike the next. *)
let rows page layout rows = List.iter (fun row -> push page (wrap page layout row)) rows

let inline_rows { source; theme; osc8; embeds; _ } ~base text =
  Markdown_inline.rows ~source ~theme ~osc8 ~embeds ~base text

let inline page layout text = rows page layout (inline_rows page ~base:layout.base text)

let hairline page =
  Style.make ~fg:(Color.of_rgb page.theme.border_subtle) ~bg:page.bg ()

let rule page layout length =
  let prefix = prefix page layout in
  let length = Int.max 0 (Int.min length (page.width - Line.width_of prefix)) in
  let dashes = String.concat "" (List.init length (fun _ -> Glyph.to_utf8 Glyph.Box_h)) in
  push page [ Line.of_spans (prefix @ [ Line.span (hairline page) dashes ]) ]

let cover page layout source ~from =
  let count = page.height - from in
  let rows : Cell_grid.document_image_rows = { source; count } in
  let left_inset = page.width - room page layout in
  let rec attach index = function
    | (row : Line.t) :: above when index >= 0 ->
        { row with image_part = Some { rows; index; left_inset } }
        :: attach (index - 1) above
    | above -> above
  in
  page.rev_rows <- attach (count - 1) page.rev_rows

let reserve page layout image ~rows:count shown =
  let from = page.height in
  rows page layout ([ shown ] :: List.init (count - 1) (fun _ -> []));
  cover page layout image ~from
