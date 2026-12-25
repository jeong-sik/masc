open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui

let unicode = Presenter.default_capabilities.unicode_blocks

(* Bars and sparklines: longer ones say no more, shorter ones say nothing. *)
let longest_chart = 12
let shortest_chart = 4

(* Each returns how many columns the word took. *)

let put_left grid (line : Rect.t) ~most (word : Pulse_hero_cells.word) =
  Cell_grid.put_text ~clip:line grid ~x:line.x ~y:line.y ~style:word.style
    (Grapheme.truncate_to_width ~max_width:most word.text)

let put_right grid (line : Rect.t) ~most (word : Pulse_hero_cells.word) =
  let text = Grapheme.truncate_to_width ~max_width:most word.text in
  Cell_grid.put_text ~clip:line grid
    ~x:(Rect.right line - Grapheme.display_width text)
    ~y:line.y ~style:word.style text

let draw_row grid ~(theme : Theme.t) ~(line : Rect.t) (row : Pulse_hero_cells.row)
    =
  let bg = Color.of_rgb theme.surface_1 in
  match row with
  | Ends (left, right) ->
      Render_util.put_left_right grid ~clip:line ~y:line.y ~left_text:left.text
        ~left_style:left.style ~right_text:right.text ~right_style:right.style
  | Alert (left, right) ->
      let taken = put_right grid line ~most:line.w right in
      ignore (put_left grid line ~most:(line.w - taken - 1) left : int)
  | Bar (share, note) ->
      let taken = put_right grid line ~most:(line.w * 2 / 3) note in
      let width = Int.min longest_chart (line.w - taken - 2) in
      Option.iter
        (fun ratio ->
          if width >= shortest_chart then
            ignore
              (Chart.draw_ratio_bar_run ~clip:line grid ~x:line.x ~y:line.y
                 ~width ~theme ~bg ~unicode ~gradient:Chart.Gradient.Efficiency
                 ~ratio
                : int))
        share
  | Trend (word, samples) ->
      let taken = put_left grid line ~most:(line.w / 2) word in
      let width = Int.min longest_chart (line.w - taken - 2) in
      if width >= shortest_chart then
        ignore
          (Chart.draw_sparkline_run ~clip:line grid
             ~x:(Rect.right line - width) ~y:line.y ~width ~theme ~bg ~unicode
             ~gradient:Chart.Gradient.Cool_flow samples
            : int)

let draw_cell grid ~theme ~bp (cell : Rect.t) rows =
  let pad = Layout.card_pad_x_for_width bp cell.w in
  let inner = Rect.inset ~left:pad ~right:pad cell in
  List.iteri
    (fun i row ->
      if i < inner.h then
        let line = Rect.make ~x:inner.x ~y:(inner.y + i) ~w:inner.w ~h:1 in
        draw_row grid ~theme ~line row)
    rows

let render_kpi_hero_band grid ~(rect : Rect.t) ~theme ~model ~groups ~bp =
  if not (Rect.is_empty rect) then begin
    Cell_grid.fill_rect ~clip:rect grid ~rect ~style:(Typography.primary theme)
      ();
    let read = Pulse_hero_cells.read ~model ~theme ~groups in
    let small =
      match bp with
      | Layout.Compact | Layout.Micro -> true
      | Layout.Wide | Layout.Standard -> rect.h <= 3
    in
    let h, cells =
      if small then (Int.min 2 rect.h, Pulse_hero_cells.two read)
      else (rect.h - 1, Pulse_hero_cells.four read)
    in
    let band = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h in
    let places =
      Layout.split_h ~gap:1 band (List.map (fun _ -> Layout.Flex 1) cells)
    in
    List.iter2 (draw_cell grid ~theme ~bp) places cells;
    List.iteri
      (fun i (cell : Rect.t) ->
        if i > 0 && cell.x <= Rect.right rect then
          Card.draw_v_hairline grid ~x:(cell.x - 1) ~y:cell.y ~h:cell.h ~theme)
      places;
    if rect.h >= 3 then
      Card.draw_hairline grid ~rect ~y:(Rect.bottom rect - 1) ~theme
  end
