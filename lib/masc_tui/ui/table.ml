module Glyph = Masc_tui_core.Glyph
module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Grapheme = Masc_tui_term.Grapheme
module Cell_grid = Masc_tui_term.Cell_grid
module Presenter = Masc_tui_term.Presenter

type align =
  | Left
  | Right
  | Center

type column = {
  id : string;
  header : Say.t;
  priority : int;
  min_width : int;
  max_width : int option;
  weight : int;
  align : align;
}

type cell_content =
  | Text of { text : string; fg : Color.t option; attrs : Attr.t }
  | Badge of { glyph : Glyph.t option; text : string; tone : Theme.status_token }
  | Sparkline of { samples : Chart.Series.sample array; gradient : Chart.Gradient.t }
  | Gauge of { ratio : float; gradient : Chart.Gradient.t; label : string option }

type row = {
  id : string;
  cells : (string * cell_content) list;
}

type layout_result = {
  visible_columns : (column * int) list;
  dropped_columns : column list;
  viewport_start : int;
  viewport_rows : int;
  total_rows : int;
  selected_visible : bool;
}

let column ?max_width ?(align = Left) ~header ~priority ~min_width ~weight id : column =
  { id; header; priority; min_width; max_width; weight; align }

let text_cell ?fg ?(attrs = Attr.none) text = Text { text; fg; attrs }

let selection_gutter = 2

let right_pad_for ~avail_w = if avail_w >= 20 then 1 else 0

let min_needed ~gap cols =
  let n = List.length cols in
  if n = 0 then 0
  else
    let mins = List.fold_left (fun acc c -> acc + Int.max 1 c.min_width) 0 cols in
    mins + (gap * (n - 1))

let drop_lowest_priority cols =
  (* Highest [priority] value (> 0) drops first; break ties by rightmost column. *)
  let indexed = List.mapi (fun idx c -> (idx, c)) cols in
  let droppable = List.filter (fun (_, c) -> c.priority > 0) indexed in
  match droppable with
  | [] -> None
  | first :: rest ->
      let victim_idx, victim_col =
        List.fold_left
          (fun ((best_i, best_c) as best) ((i, c) as cur) ->
            if c.priority > best_c.priority then cur
            else if c.priority = best_c.priority && i > best_i then cur
            else best)
          first rest
      in
      let remaining =
        List.filter_map
          (fun (i, c) -> if i = victim_idx then None else Some c)
          indexed
      in
      Some (remaining, victim_col)

let resolve_columns_with_gap ?col_gap ~avail_w columns =
  let rpad = right_pad_for ~avail_w in
  let content_w = Int.max 0 (avail_w - selection_gutter - rpad) in
  if content_w <= 0 || columns = [] then (1, [], columns)
  else
    let prune_with ~gap =
      let rec prune active dropped =
        if min_needed ~gap active <= content_w then (active, List.rev dropped)
        else
          match drop_lowest_priority active with
          | Some (next_active, victim) -> prune next_active (victim :: dropped)
          | None -> (active, List.rev dropped)
      in
      prune columns []
    in
    let gap, visible, dropped =
      match col_gap with
      | Some g ->
          let g = Int.max 1 g in
          let v, d = prune_with ~gap:g in
          (g, v, d)
      | None ->
          let v1, d1 = prune_with ~gap:1 in
          let n = List.length v1 in
          let extra_for_gap2 = Int.max 0 (n - 1) in
          let comfort_headroom = Int.max 8 (3 * n) in
          if avail_w >= 52
             && min_needed ~gap:1 v1 + extra_for_gap2 + comfort_headroom <= content_w
          then (2, v1, d1)
          else (1, v1, d1)
    in
    let constraints =
      List.map
        (fun c ->
          let lo = Int.max 1 c.min_width in
          let hi =
            match c.max_width with
            | Some m -> Int.max lo m
            | None -> content_w
          in
          Layout.Min_max { min = lo; max = hi; weight = Int.max 1 c.weight })
        visible
    in
    let widths = Layout.allocate ~total:content_w ~gap constraints in
    (gap, List.combine visible widths, dropped)

(* The rows that are not data: the header, the rule under it and, when a column
   had no room, the notice that says so. *)
type frame = {
  gap : int;
  shown : (column * int) list;
  dropped : column list;
  header_rows : int;
  sep_rows : int;
  data_rows : int;
  notice_rows : int;
}

let frame ?col_gap ~header_separator ~(rect : Rect.t) columns =
  let gap, shown, dropped =
    resolve_columns_with_gap ?col_gap ~avail_w:rect.w columns
  in
  let notice_rows = if dropped <> [] && rect.h >= 3 then 1 else 0 in
  let header_rows = if rect.h >= 2 then 1 else 0 in
  let below_header = rect.h - header_rows - notice_rows in
  let sep_rows =
    if header_separator && header_rows = 1 && below_header >= 3 then 1 else 0
  in
  {
    gap;
    shown;
    dropped;
    header_rows;
    sep_rows;
    data_rows = Int.max 0 (below_header - sep_rows);
    notice_rows;
  }

let data_rows ?col_gap ?(header_separator = true) ~(rect : Rect.t) columns =
  if Rect.is_empty rect then 0
  else (frame ?col_gap ~header_separator ~rect columns).data_rows

let compute_viewport ~total_rows ~viewport_rows ~scroll ~selected =
  if total_rows <= 0 || viewport_rows <= 0 then (0, false)
  else
    let max_start = Int.max 0 (total_rows - viewport_rows) in
    let base = Int.max 0 (Int.min max_start scroll) in
    match selected with
    | None -> (base, false)
    | Some idx ->
        let clamped_idx = Int.max 0 (Int.min (total_rows - 1) idx) in
        let start =
          if clamped_idx < base then clamped_idx
          else if clamped_idx >= base + viewport_rows then
            Int.max 0 (clamped_idx - viewport_rows + 1)
          else base
        in
        let start = Int.min max_start start in
        let visible = clamped_idx >= start && clamped_idx < start + viewport_rows in
        (start, visible)

let put_aligned grid ~clip ~x ~y ~w ~align ~style text =
  if w > 0 then
    let fitted = Grapheme.truncate_to_width ~max_width:w text in
    let dx =
      match align with
      | Left -> 0
      | Right -> Int.max 0 (w - Grapheme.display_width fitted)
      | Center -> Int.max 0 ((w - Grapheme.display_width fitted) / 2)
    in
    ignore (Cell_grid.put_text ~clip grid ~x:(x + dx) ~y ~style fitted)

(* What every part of one table is drawn with. *)
type pen = {
  grid : Cell_grid.t;
  rect : Rect.t;
  theme : Theme.t;
  caps : Presenter.capabilities;
  lang : Say.lang;
}

(* A column that has room, and where it starts. *)
type placed = {
  column : column;
  x : int;
  w : int;
}

let place ~gap ~(rect : Rect.t) shown =
  List.fold_left_map
    (fun x (column, w) -> (x + w + gap, { column; x; w }))
    (rect.x + selection_gutter) shown
  |> snd

let line_of (rect : Rect.t) ~y = Rect.make ~x:rect.x ~y ~w:rect.w ~h:1
let card (theme : Theme.t) = Color.of_rgb theme.surface_1

let draw_header { grid; rect; theme; caps = _; lang } placed =
  let line = line_of rect ~y:rect.y in
  let style =
    Typography.structure ~bg:(Color.of_rgb theme.surface_2) ~bold:true theme
  in
  Cell_grid.fill_rect ~clip:rect grid ~rect:line ~style ();
  List.iter
    (fun { column; x; w } ->
      put_aligned grid ~clip:line ~x ~y:rect.y ~w ~align:column.align ~style
        (Say.resolve lang column.header))
    placed

(* The rule under the header also says how many rows are out of sight. *)
let draw_rule { grid; rect; theme; caps; lang = _ } ~y ~above ~below =
  let bg = card theme in
  Card.draw_hairline ~unicode:caps.unicode_blocks ~bg grid ~rect ~y ~theme;
  let up, down = if caps.unicode_blocks then ("▲", "▼") else ("^", "v") in
  let cue =
    match (above > 0, below > 0) with
    | true, true -> Printf.sprintf " %s%d %s%d " up above down below
    | true, false -> Printf.sprintf " %s+%d " up above
    | false, true -> Printf.sprintf " %s+%d " down below
    | false, false -> ""
  in
  let x = Rect.right rect - Grapheme.display_width cue - 1 in
  if cue <> "" && rect.w >= 24 && x >= rect.x + 2 then
    ignore
      (Cell_grid.put_text ~clip:rect grid ~x ~y
         ~style:(Typography.whisper ~bg theme) cue)

(* How a row stands among the others. *)
type standing =
  | Plain
  | Striped
  | Chosen
  | Chosen_out_of_focus  (* The keys go to another panel. *)

let ground (theme : Theme.t) standing =
  Color.of_rgb
    (match standing with
     | Plain -> theme.surface_1
     | Striped -> theme.surface_0
     | Chosen -> theme.selection_bg
     | Chosen_out_of_focus -> theme.surface_2)

let draw_cell { grid; rect; theme; caps; lang = _ } standing ~y
    { column; x; w } cell =
  let bg = ground theme standing in
  let chosen =
    match standing with
    | Chosen -> true
    | Plain | Striped | Chosen_out_of_focus -> false
  in
  let put = put_aligned grid ~clip:rect ~y in
  let unicode = caps.unicode_blocks in
  match cell with
  | Text { text; fg; attrs } ->
      (* The name of the chosen row is the brightest thing on it. *)
      let ink, attrs =
        if chosen && column.priority = 0 then
          (theme.text_bright, Attr.(bold lor attrs))
        else (theme.text_primary, attrs)
      in
      let fg =
        match fg with
        | Some given -> given
        | None -> Color.of_rgb ink
      in
      put ~x ~w ~align:column.align ~style:(Style.make ~fg ~bg ~attrs ()) text
  | Badge { glyph; text; tone } ->
      (* A badge keeps the color of what it says on a chosen row too. *)
      let label =
        match glyph with
        | None -> text
        | Some glyph when text = "" -> Glyph.to_utf8 glyph
        | Some glyph -> Glyph.to_utf8 glyph ^ " " ^ text
      in
      put ~x ~w ~align:column.align
        ~style:(Typography.status ~bg ~bold:true theme tone)
        label
  | Sparkline { samples; gradient } ->
      ignore
        (Chart.draw_sparkline_run ~clip:rect grid ~x ~y ~width:w ~theme ~bg
           ~unicode ~gradient samples)
  | Gauge { ratio; gradient; label } -> (
      let draw_bar ~width =
        ignore
          (Chart.draw_ratio_bar_run ~clip:rect grid ~x ~y ~width ~theme ~bg
             ~unicode ~gradient ~ratio)
      in
      match label with
      | None -> draw_bar ~width:w
      | Some label ->
          let style =
            if chosen then Typography.anchor ~bg theme
            else Typography.primary ~bg theme
          in
          let bar_w = w - Grapheme.display_width label - 1 in
          if bar_w >= 3 then begin
            draw_bar ~width:bar_w;
            put ~x:(x + bar_w + 1) ~w:(w - bar_w - 1) ~align:Right ~style label
          end
          else put ~x ~w ~align:column.align ~style label)

let draw_row ({ grid; rect; theme; caps; lang = _ } as pen) placed standing ~y
    (row : row) =
  let line = line_of rect ~y in
  (match standing with
   | Plain -> ()
   | Striped | Chosen | Chosen_out_of_focus ->
       Cell_grid.fill_rect ~clip:rect grid ~rect:line
         ~style:(Typography.primary ~bg:(ground theme standing) theme)
         ());
  (match standing with
   | Plain | Striped | Chosen_out_of_focus -> ()
   | Chosen ->
       let style =
         Typography.accent ~bg:(ground theme standing) ~bold:true theme
       in
       if caps.unicode_blocks then
         Cell_grid.put_glyph ~clip:line grid ~x:rect.x ~y ~style Glyph.Left_rail
       else Cell_grid.put_ascii ~clip:line grid ~x:rect.x ~y ~style '|');
  List.iter
    (fun at ->
      match List.assoc_opt at.column.id row.cells with
      | None -> ()
      | Some cell -> draw_cell pen standing ~y at cell)
    placed

(* A line of the table's own words, where a row would be. *)
let draw_note { grid; rect; theme; caps = _; lang = _ } ~y text =
  let room = rect.w - selection_gutter in
  if room > 0 then
    ignore
      (Cell_grid.put_text ~clip:(line_of rect ~y) grid
         ~x:(rect.x + selection_gutter) ~y
         ~style:(Typography.whisper ~bg:(card theme) theme)
         (Grapheme.truncate_to_width ~max_width:room text))

let draw_dropped ({ grid; rect; theme; caps = _; lang } as pen) dropped =
  let y = Rect.bottom rect - 1 in
  let count = List.length dropped in
  let names =
    dropped
    |> List.map (fun (column : column) -> Say.resolve lang column.header)
    |> String.concat ", "
  in
  let dot = Glyph.to_utf8 Glyph.Separator_dot in
  Cell_grid.fill_rect ~clip:rect grid ~rect:(line_of rect ~y)
    ~style:(Typography.whisper ~bg:(card theme) theme)
    ();
  draw_note pen ~y
    (match lang with
     | Say.Lang_ko -> Printf.sprintf "%s 외 %d열 숨김: %s" dot count names
     | Say.Lang_en -> Printf.sprintf "%s +%d hidden cols: %s" dot count names)

let draw_virtual grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(caps : Presenter.capabilities) ~lang ?(scroll = 0) ?selected
    ?(focused = true) ?(zebra = false) ?col_gap ?(header_separator = true)
    ?empty_label ~columns ~total_rows row_at =
  if Rect.is_empty rect then
    {
      visible_columns = [];
      dropped_columns = columns;
      viewport_start = 0;
      viewport_rows = 0;
      total_rows;
      selected_visible = false;
    }
  else
    let { gap; shown; dropped; header_rows; sep_rows; data_rows; notice_rows } =
      frame ?col_gap ~header_separator ~rect columns
    in
    let start, selected_visible =
      compute_viewport ~total_rows ~viewport_rows:data_rows ~scroll ~selected
    in
    let pen = { grid; rect; theme; caps; lang } in
    let placed = place ~gap ~rect shown in
    let body_y = rect.y + header_rows + sep_rows in
    let below = total_rows - start - data_rows in
    if header_rows = 1 then draw_header pen placed;
    if sep_rows = 1 then
      draw_rule pen ~y:(rect.y + header_rows) ~above:start ~below;
    if data_rows > 0 then
      Cell_grid.fill_rect ~clip:rect grid
        ~rect:(Rect.make ~x:rect.x ~y:body_y ~w:rect.w ~h:data_rows)
        ~style:(Typography.primary ~bg:(card theme) theme)
        ();
    let standing index =
      if Option.equal Int.equal selected (Some index) then
        if focused then Chosen else Chosen_out_of_focus
      else if zebra && index land 1 = 1 then Striped
      else Plain
    in
    for index = start to Int.min total_rows (start + data_rows) - 1 do
      draw_row pen placed (standing index) ~y:(body_y + index - start)
        (row_at index)
    done;
    (match empty_label with
     | Some label when total_rows = 0 && data_rows > 0 ->
         draw_note pen ~y:body_y (Say.resolve lang label)
     | Some _ | None -> ());
    if notice_rows = 1 then draw_dropped pen dropped;
    {
      visible_columns = shown;
      dropped_columns = dropped;
      viewport_start = start;
      viewport_rows = data_rows;
      total_rows;
      selected_visible;
    }

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~(caps : Presenter.capabilities)
    ~lang ?scroll ?selected ?focused ?zebra ?col_gap ?header_separator
    ?empty_label ~columns rows =
  let rows_arr = Array.of_list rows in
  let total_rows = Array.length rows_arr in
  draw_virtual grid ~rect ~theme ~caps ~lang ?scroll ?selected ?focused ?zebra
    ?col_gap ?header_separator ?empty_label ~columns ~total_rows
    (fun idx -> Array.unsafe_get rows_arr idx)
