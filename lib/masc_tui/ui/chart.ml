open Masc_tui_core
open Masc_tui_term
module Time_window = Chart_spec.Time_window
module Gradient = Chart_spec.Gradient
module Scale = Chart_spec.Scale
module Series = Chart_spec.Series
module Spec = Chart_spec.Spec

let draw_sparkline_run = Chart_marks.sparkline
let draw_ratio_bar_run = Chart_marks.ratio_bar

(* ---------- What fits ---------- *)

(* The columns before a plot, for the values of its axis. *)
let axis_w = 8

type time_series_layout =
  | Area of { cols : int; rows : int; axis : bool; ticks : bool }
  | Line of { cols : int }
  | Number

(* A row for the header, and one for the ticks where they fit. *)
let time_series_layout ~w ~h =
  if w >= 36 && h >= 6 then
    Area { cols = w - axis_w; rows = h - 2; axis = true; ticks = true }
  else if w >= 20 && h >= 3 then
    let axis = w >= 28 in
    Area { cols = (if axis then w - axis_w else w); rows = h - 1; axis; ticks = false }
  else if w >= 12 then Line { cols = Int.min 32 (w / 2) }
  else Number

type mirror_layout =
  | Mirror of { cols : int; half_rows : int; zero_line : bool; ticks : bool }
  | Lines of { cols : int }
  | Numbers

let mirror_layout ~w ~h =
  if w >= 36 && h >= 6 then
    let half_rows = Int.max 2 ((h - 3) / 2) in
    let plots = 1 + (2 * half_rows) in
    let zero_line = plots + 2 <= h in
    let ticks = plots + Bool.to_int zero_line < h in
    Mirror { cols = w - axis_w; half_rows; zero_line; ticks }
  else if w >= 20 && h >= 2 then Lines { cols = Int.min 28 (w - 14) }
  else Numbers

(* Narrower than this, a gauge or a stacked bar is a number. *)
let least_bar_w = 24

(* ---------- What every chart needs ---------- *)

type frame = {
  grid : Cell_grid.t;
  rect : Rect.t;
  theme : Theme.t;
  bg : Color.t;
  caps : Presenter.capabilities;
  lang : Say.lang;
  title : string option;  (* [None] when it is not shown here *)
  keys : string option;  (* that act on the chart, after its title *)
  end_label : string option;
}

let unless_blank text = match String.trim text with "" -> None | _ -> Some text
let whisper f = Typography.whisper ~bg:f.bg f.theme
let structure f = Typography.structure ~bg:f.bg f.theme
let anchor f = Typography.anchor ~bg:f.bg f.theme
let dot f = (Typography.sep_dot, Typography.whisper ~bg:f.bg ~italic:false f.theme)

(* At [row] of the chart, cut at its right edge. Returns the columns drawn. *)
let put ?(row = 0) f ~x ~style text =
  Chart_marks.runs f.grid ~clip:f.rect ~x ~y:(f.rect.y + row) [ (text, style) ]

let put_number f text =
  ignore (put f ~x:f.rect.x ~style:(anchor f) text);
  1

let current f (series : Series.t) =
  Format_val.format_observed series.unit series.current ~lang:f.lang

let delta (series : Series.t) =
  Option.map (fun pct -> (pct, " " ^ Format_val.format_delta_pct pct)) series.delta_pct

let sparkline f ~x ~row ~cols (series : Series.t) =
  Chart_marks.sparkline ~clip:f.rect f.grid ~x ~y:(f.rect.y + row) ~width:cols
    ~theme:f.theme ~bg:f.bg ~unicode:f.caps.unicode_blocks ~gradient:series.gradient
    series.samples

let ratio_bar f ~x ~cols ~gradient ~ratio =
  Chart_marks.ratio_bar ~clip:f.rect f.grid ~x ~y:f.rect.y ~width:cols ~theme:f.theme
    ~bg:f.bg ~unicode:f.caps.unicode_blocks ~gradient ~ratio

let area f ~growth ~ceiling ~y ~cols ~rows series =
  let x = Rect.right f.rect - cols in
  Chart_marks.area f.grid
    ~rect:(Rect.make ~x ~y ~w:cols ~h:rows)
    ~theme:f.theme ~bg:f.bg
    ~tier:(Chart_marks.tier_of f.caps)
    ~growth ~ceiling series

let axis_label f ~y text =
  Chart_marks.axis_label f.grid ~rect:f.rect ~y ~w:axis_w ~theme:f.theme ~bg:f.bg text

let ticks f ~cols ~y window =
  Chart_marks.ticks f.grid ~clip:f.rect
    ~x:(Rect.right f.rect - cols)
    ~y ~cols ~theme:f.theme ~bg:f.bg
    (Time_window.ticks ?now:f.end_label window)

let no_data f ~loading =
  let _, plot = Rect.split_v f.rect ~top_h:1 in
  Chart_marks.no_data f.grid ~rect:plot ~theme:f.theme ~bg:f.bg ~lang:f.lang ~loading

(* The title and the window it covers, or [otherwise] where a card shows the
   title. *)
let heading f ~window ~otherwise =
  let title =
    match (f.title, f.keys) with
    | Some title, Some keys -> Some (title ^ " " ^ keys)
    | (Some _ as one), None | None, one -> one
  in
  match title with
  | None -> otherwise
  | Some title -> [ (title, anchor f); dot f; (Time_window.label window, whisper f) ]

(* ---------- A series over time ---------- *)

let legend f (series : Series.t) =
  let say ~ko ~en = Say.resolve f.lang (Say.make ~ko ~en) in
  let value observed = Format_val.format_observed series.unit observed ~lang:f.lang in
  let now = Option.value f.end_label ~default:(say ~ko:"현재" ~en:"Now") in
  let change =
    match delta series with
    | None -> []
    | Some (pct, text) ->
        let tone =
          if pct > 0.0 then Theme.Status_ok
          else if pct < 0.0 then Theme.Status_critical
          else Theme.Status_historical
        in
        [ (text, Typography.status ~bg:f.bg f.theme tone) ]
  in
  [ (now ^ " ", whisper f); (current f series, anchor f) ]
  @ change
  @ [
      dot f;
      (say ~ko:"최대" ~en:"Peak" ^ " ", whisper f);
      (value series.peak, structure f);
      dot f;
      (say ~ko:"평균" ~en:"Avg" ^ " ", whisper f);
      (value series.avg, structure f);
    ]

let draw_area f ~cols ~rows ~axis ~with_ticks ~scale ~window (series : Series.t) =
  let otherwise =
    match unless_blank (Say.resolve f.lang series.label) with
    | None -> []
    | Some label ->
        [ (String.trim label, structure f); dot f; (Time_window.label window, whisper f) ]
  in
  Chart_marks.header f.grid ~rect:f.rect
    ~left:(heading f ~window ~otherwise)
    ~right:(legend f series);
  if not (Series.has_data series.samples) then
    no_data f ~loading:(Series.all_unread series.samples)
  else begin
    let y = f.rect.y + 1 in
    let ceiling = Scale.ceiling scale ~highest:(Series.highest series.samples) in
    let label row value =
      axis_label f ~y:(y + row) (Format_val.format_value series.unit value)
    in
    if axis then begin
      label 0 ceiling;
      if rows >= 3 then label (rows / 2) (ceiling /. 2.0);
      label (rows - 1) 0.0
    end;
    area f ~growth:Chart_marks.Up ~ceiling ~y ~cols ~rows series;
    if with_ticks then ticks f ~cols ~y:(y + rows) window
  end

let draw_line f ~cols (series : Series.t) =
  let now = current f series in
  let label = Option.value f.title ~default:(Say.resolve f.lang series.label) in
  let label_w = f.rect.w - cols - Grapheme.display_width now - 2 in
  let x =
    match unless_blank label with
    | Some label when label_w > 0 ->
        let label = Grapheme.truncate_to_width ~max_width:label_w label in
        f.rect.x + put f ~x:f.rect.x ~style:(structure f) label + 1
    | Some _ | None -> f.rect.x
  in
  let drawn = sparkline f ~x ~row:0 ~cols series in
  ignore (put f ~x:(x + drawn + 1) ~style:(anchor f) now);
  if f.rect.h >= 2 then
    let figures = String.concat "" (List.map fst (legend f series)) in
    ignore (put ~row:1 f ~x:f.rect.x ~style:(whisper f) figures)

let draw_time_series f ~scale ~window series =
  match time_series_layout ~w:f.rect.w ~h:f.rect.h with
  | Area { cols; rows; axis; ticks = with_ticks } ->
      draw_area f ~cols ~rows ~axis ~with_ticks ~scale ~window series;
      f.rect.h
  | Line { cols } ->
      draw_line f ~cols series;
      Int.min 2 f.rect.h
  | Number ->
      put_number f
        (current f series ^ Option.fold ~none:"" ~some:snd (delta series))

(* ---------- Two series that mirror each other ---------- *)

let up = Glyph.to_utf8 Glyph.Delta_up
let down = Glyph.to_utf8 Glyph.Delta_down

(* Small and large sums of money lose their cents or gain a digit, to fit the
   axis. *)
let mirror_axis_value unit value =
  match unit with
  | Format_val.Usd when value >= 100.0 -> Printf.sprintf "$%.0f" value
  | Format_val.Usd when value < 0.01 -> Printf.sprintf "$%.3f" value
  | Format_val.Usd | Format_val.Count | Format_val.Rate_per_sec | Format_val.Percent
  | Format_val.Share_percent | Format_val.Milliseconds | Format_val.Bytes | Format_val.Tokens | Format_val.Candles ->
      Format_val.format_value unit value

(* How far along its gradient a series is named. *)
let name_share = 0.65

let mirror_header f ~window ~(upper : Series.t) ~(lower : Series.t) =
  let bold (series : Series.t) =
    let rgb = Theme.gradient_sample f.theme series.gradient name_share in
    Style.make ~fg:(Color.of_rgb rgb) ~bg:f.bg ~attrs:Attr.bold ()
  in
  let named arrow (series : Series.t) =
    Option.map
      (fun label -> (arrow ^ " " ^ String.trim label, bold series))
      (unless_blank (Say.resolve f.lang series.label))
  in
  let otherwise =
    match (named up upper, named down lower) with
    | Some upper, Some lower -> [ upper; dot f; lower ]
    | (Some _ as one), None | None, one -> Option.to_list one
  in
  let now arrow series = [ (arrow ^ " ", bold series); (current f series, anchor f) ] in
  Chart_marks.header f.grid ~rect:f.rect
    ~left:(heading f ~window ~otherwise)
    ~right:(now up upper @ (dot f :: now down lower))

let draw_mirror f ~cols ~half_rows ~zero_line ~with_ticks ~scale ~window
    ~(upper : Series.t) ~(lower : Series.t) =
  mirror_header f ~window ~upper ~lower;
  if not (Series.has_data upper.samples || Series.has_data lower.samples) then
    no_data f
      ~loading:(Series.all_unread upper.samples && Series.all_unread lower.samples)
  else begin
    let upper_y = f.rect.y + 1 in
    let zero_y = upper_y + half_rows in
    let lower_y = zero_y + Bool.to_int zero_line in
    let upper_ceiling, lower_ceiling =
      Scale.ceilings scale
        ~upper:(Series.highest upper.samples)
        ~lower:(Series.highest lower.samples)
    in
    axis_label f ~y:upper_y (up ^ mirror_axis_value upper.unit upper_ceiling);
    axis_label f
      ~y:(lower_y + half_rows - 1)
      (down ^ mirror_axis_value lower.unit lower_ceiling);
    area f ~growth:Chart_marks.Up ~ceiling:upper_ceiling ~y:upper_y ~cols ~rows:half_rows
      upper;
    if zero_line then begin
      axis_label f ~y:zero_y "0";
      Card.draw_hairline ~unicode:f.caps.unicode_blocks ~bg:f.bg f.grid
        ~rect:(Rect.make ~x:(Rect.right f.rect - cols) ~y:zero_y ~w:cols ~h:1)
        ~y:zero_y ~theme:f.theme
    end;
    area f ~growth:Chart_marks.Down ~ceiling:lower_ceiling ~y:lower_y ~cols
      ~rows:half_rows lower;
    if with_ticks then ticks f ~cols ~y:(lower_y + half_rows) window
  end

let line_name_w = 8

let draw_named_line f ~row ~cols arrow (series : Series.t) =
  let name =
    Grapheme.truncate_to_width ~max_width:line_name_w
      (arrow ^ " " ^ Say.resolve f.lang series.label)
  in
  let x = f.rect.x + line_name_w + 1 in
  ignore (put ~row f ~x:f.rect.x ~style:(structure f) name);
  ignore (sparkline f ~x ~row ~cols series);
  ignore
    (put ~row f ~x:(x + cols + 1)
       ~style:(Typography.primary ~bg:f.bg f.theme)
       (current f series))

let draw_mirrored f ~scale ~window ~upper ~lower =
  match mirror_layout ~w:f.rect.w ~h:f.rect.h with
  | Mirror { cols; half_rows; zero_line; ticks = with_ticks } ->
      draw_mirror f ~cols ~half_rows ~zero_line ~with_ticks ~scale ~window ~upper ~lower;
      1 + (2 * half_rows) + Bool.to_int zero_line + Bool.to_int with_ticks
  | Lines { cols } ->
      draw_named_line f ~row:0 ~cols up upper;
      draw_named_line f ~row:1 ~cols down lower;
      2
  | Numbers ->
      put_number f (Printf.sprintf "%s%s %s%s" up (current f upper) down (current f lower))

(* ---------- Bars ---------- *)

let second_row f draw =
  if f.rect.h >= 2 then begin
    draw ();
    2
  end
  else 1

let draw_ratio f ~used ~limit ~unit ~gradient ~reset_hint =
  let measured =
    match (Observed.to_option used, Observed.to_option limit) with
    | Some used, Some limit
      when Float.is_finite used && Float.is_finite limit && limit > 0.0 ->
        Some (used, limit)
    | Some _, Some _ | Some _, None | None, (Some _ | None) -> None
  in
  let value observed = Format_val.format_observed unit observed ~lang:f.lang in
  let percent =
    match measured with
    | Some (used, limit) ->
        Format_val.format_value Format_val.Percent (100.0 *. used /. limit)
    | None -> value used
  in
  if f.rect.w < least_bar_w then
    put_number f
      (match measured with
      | Some (used, limit) ->
          Printf.sprintf "%s (%s/%s)" percent
            (Format_val.format_value unit used)
            (Format_val.format_value unit limit)
      | None -> percent)
  else begin
    let percent_w = Grapheme.display_width percent in
    let widest = Int.min 40 (f.rect.w / 2) in
    let label_w = f.rect.w - widest - percent_w - 2 in
    let labelled =
      match f.title with
      | Some title when label_w > 0 ->
          let title = Grapheme.truncate_to_width ~max_width:label_w title in
          let style = Typography.primary ~bg:f.bg f.theme in
          Some (put f ~x:f.rect.x ~style title + 1)
      | Some _ | None -> None
    in
    let x = f.rect.x + Option.value labelled ~default:0 in
    let room = Rect.right f.rect - x - percent_w - 1 in
    (* With no label the bar takes the whole row. *)
    let cols = if Option.is_some labelled then Int.min widest room else room - 1 in
    let ratio = Option.fold ~none:0.0 ~some:(fun (used, limit) -> used /. limit) measured in
    let drawn = ratio_bar f ~x ~cols ~gradient ~ratio in
    let x = if drawn > 0 then x + drawn + 1 else x in
    ignore (put f ~x ~style:(anchor f) percent);
    second_row f (fun () ->
        let hint =
          Option.fold ~none:""
            ~some:(fun hint -> Typography.sep_dot ^ Say.resolve f.lang hint)
            reset_hint
        in
        let used_text = value used and limit_text = value limit in
        (* Two figures that are both missing the same way are said once. *)
        let same_gap =
          (not (Observed.is_value used))
          && (not (Observed.is_value limit))
          && String.equal used_text limit_text
        in
        let detail = if same_gap then used_text else used_text ^ " / " ^ limit_text in
        ignore (put ~row:1 f ~x:f.rect.x ~style:(whisper f) (detail ^ hint)))
  end

let draw_stacked f ~segments ~total_label ~unit =
  let weights = List.map (fun (_, weight, _) -> weight) segments in
  let total = List.fold_left ( +. ) 0.0 weights in
  if f.rect.w < least_bar_w then put_number f (Format_val.format_value unit total)
  else begin
    let shares = Chart_marks.shares ~width:f.rect.w weights in
    if List.for_all (Int.equal 0) shares then
      ignore
        (ratio_bar f ~x:f.rect.x ~cols:f.rect.w ~gradient:Gradient.Cool_flow ~ratio:0.0)
    else begin
      let block = if f.caps.unicode_blocks then "█" else "#" in
      let run (_, _, tone) cells =
        let style = Style.make ~fg:(Color.of_rgb (Theme.status_color f.theme tone)) ~bg:f.bg () in
        (String.concat "" (List.init cells (fun _ -> block)), style)
      in
      ignore
        (Chart_marks.runs f.grid ~clip:f.rect ~x:f.rect.x ~y:f.rect.y
           (List.map2 run segments shares))
    end;
    second_row f (fun () ->
        let bullet =
          if f.caps.unicode_blocks then Glyph.to_utf8 Glyph.Live_healthy ^ " " else "* "
        in
        let segment index (label, weight, tone) =
          let text = Say.resolve f.lang label ^ " " ^ Format_val.format_value unit weight in
          (if index = 0 then [] else [ dot f ])
          @ [ (bullet, Typography.status ~bg:f.bg f.theme tone); (text, structure f) ]
        in
        let total =
          match unless_blank (Say.resolve f.lang total_label) with
          | None -> []
          | Some label -> [ (String.trim label ^ ": ", whisper f) ]
        in
        ignore
          (Chart_marks.runs f.grid ~clip:f.rect ~x:f.rect.x ~y:(f.rect.y + 1)
             (total @ List.concat (List.mapi segment segments))))
  end

(* ---------- Any chart ---------- *)

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ~caps ~lang ?(show_title = true) ?end_label
    (spec : Spec.t) =
  if Rect.is_empty rect then 0
  else begin
    let bg = Color.of_rgb theme.surface_1 in
    let f =
      {
        grid;
        rect;
        theme;
        bg;
        caps;
        lang;
        title = (if show_title then unless_blank (Say.resolve lang spec.title) else None);
        keys = (if show_title then Option.bind spec.hotkey_hint unless_blank else None);
        end_label = Option.map (Say.resolve lang) end_label;
      }
    in
    Cell_grid.fill_rect ~clip:rect grid ~rect ~style:(Typography.primary ~bg theme) ();
    match spec.kind with
    | Spec.Time_series { series; scale; window } -> draw_time_series f ~scale ~window series
    | Spec.Dual_inverted { upper; lower; scale; window } ->
        draw_mirrored f ~scale ~window ~upper ~lower
    | Spec.Ratio_gauge { used; limit; unit; gradient; reset_hint } ->
        draw_ratio f ~used ~limit ~unit ~gradient ~reset_hint
    | Spec.Stacked_bar { segments; total_label; unit } ->
        draw_stacked f ~segments ~total_label ~unit
  end
