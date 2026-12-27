open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let missing = Glyph.to_utf8 Glyph.Missing_absent

(* ---------- The four figures ---------- *)

(* [short] stands in for [label] in a narrow cell. *)
type figure = { label : string; short : string; value : string }

type figures = { context : figure; turns : figure; cost : figure; candles : figure }

let context_of (k : Wire_keepers_roster.keeper_summary) =
  Observed.map Fleet_live_state.context_display k.context

(* A measured fill, the server's estimate marked with "~", or the tokens alone
   when the server knows no window. *)
let context_value k =
  match context_of k with
  | Observed.Value { data = Fleet_live_state.Context_fill { ratio; estimated }; _ } ->
      Fleet_live_state.context_fill_label ~estimated ratio
  | Observed.Value { data = Fleet_live_state.Context_tokens_only tokens; _ } ->
      Format_val.format_value Format_val.Tokens (Float.of_int tokens)
  | Observed.Value { data = Fleet_live_state.Context_unavailable _; _ }
  | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
      missing

(* The turns of the last day, or of all time for a Keeper with no record of the
   day. The label says which. *)
let turns_figure (model : Model.t) (k : Wire_keepers_roster.keeper_summary) =
  let say = Ops_common.say model in
  match
    Fleet_roster.keeper_turns_24h ~now_unix:model.freshness.last_wall_unix ~keeper:k.name
      model.fleet
  with
  | Some turns ->
      {
        label = say ~ko:"24h 턴" ~en:"24h Turns";
        short = "24h";
        value = Format_val.format_value Format_val.Count (Float.of_int turns);
      }
  | None ->
      {
        label = say ~ko:"누적 턴" ~en:"Total turns";
        short = say ~ko:"누적" ~en:"Tot";
        value =
          Format_val.format_observed Format_val.Count
            (Observed.map Float.of_int k.total_turns)
            ~lang:model.lang;
      }

let figures_of (model : Model.t) (k : Wire_keepers_roster.keeper_summary) =
  let say = Ops_common.say model in
  let window =
    match Runtime_spend_store.keeper_costs_window_label model.runtime with
    | Some window -> window ^ " "
    | None -> ""
  in
  let candles =
    Option.fold ~none:missing ~some:Ops_common.format_milli_candles
      (Ops_common.keeper_candle_milli ~model k.name)
  in
  {
    context =
      { label = say ~ko:"컨텍스트" ~en:"Ctx"; short = "Ctx"; value = context_value k };
    turns = turns_figure model k;
    cost =
      {
        label = window ^ say ~ko:"비용" ~en:"Cost";
        short = say ~ko:"비용" ~en:"$";
        value =
          Format_val.format_observed Format_val.Usd
            (Runtime_spend_store.keeper_cost_usd ~keeper:k.name model.runtime)
            ~lang:model.lang;
      };
    candles =
      { label = "Candle"; short = ""; value = Glyph.to_utf8 Glyph.Ai_spark ^ " " ^ candles };
  }

(* ---------- One row ---------- *)

(* The narrowest runtime name that still says something. *)
let least_runtime_w = 4

let draw_line grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    (k : Wire_keepers_roster.keeper_summary) =
  let bg = Color.of_rgb theme.surface_2 in
  Cell_grid.fill_rect ~clip:rect grid ~rect ~style:(Typography.primary ~bg theme) ();
  let content = Card.pad_inner ~pad_x:(Ops_common.pad_x_for ~model rect) rect in
  if not (Rect.is_empty content) then begin
    let { context; turns; cost; candles } = figures_of model k in
    let separator = (Typography.whisper ~bg ~italic:false theme, Typography.sep_dot) in
    let figures =
      String.concat Typography.sep_dot
        [ context.short ^ " " ^ context.value; turns.label ^ " " ^ turns.value; cost.value ]
    in
    let runtime = Ops_common.human_runtime_label ~model k in
    let runtime_w =
      content.w - Grapheme.display_width (figures ^ candles.value)
      - (2 * Grapheme.display_width Typography.sep_dot)
    in
    let runtime_part =
      if runtime_w >= least_runtime_w && not (String.equal runtime "") then
        [
          ( Typography.structure ~bg theme,
            Grapheme.truncate_to_width ~max_width:runtime_w runtime );
          separator;
        ]
      else []
    in
    let put x (style, text) =
      x
      + Ops_common.put_line ~clip:content grid ~x ~y:content.y
          ~max_w:(Rect.right content - x) ~style text
    in
    ignore
      (List.fold_left put content.x
         (runtime_part
         @ [
             (Typography.anchor ~bg theme, figures);
             separator;
             (Typography.ai ~bg ~bold:true theme, candles.value);
           ]))
  end

(* ---------- Five rows ---------- *)

let draw_band grid ~rect ~theme ~(model : Model.t) (k : Wire_keepers_roster.keeper_summary) =
  let sandbox, _ = Ops_common.keeper_sandbox_label ~model k.name in
  let age =
    Option.map
      (fun at ->
        Ops_common.format_age ~now_unix:model.freshness.last_wall_unix at ~lang:model.lang)
      k.last_turn_at_unix
  in
  let joined = String.concat Typography.sep_dot in
  Card.draw_section_band ~pad_x:(Ops_common.pad_x_for ~model rect) grid ~rect ~theme
    ~left_title:k.name
    ~right_meta:(joined [ k.company; sandbox ])
    ~subtitle:
      (joined
         (Ops_common.human_runtime_label ~model k
         :: Ops_common.keeper_turn_summary ~model k
         :: Option.to_list age))
    ()

(* What stands under a figure. *)
type below = Note of string | Fill of float | Trend of Chart.Series.sample array

let below_context (model : Model.t) k =
  let say = Ops_common.say model in
  match context_of k with
  | Observed.Value { data = Fleet_live_state.Context_fill { ratio; estimated = _ }; _ } ->
      Fill ratio
  | Observed.Value { data = Fleet_live_state.Context_tokens_only _; _ } ->
      Note (say ~ko:"컨텍스트 크기 미보고" ~en:"window unreported")
  | Observed.Value { data = Fleet_live_state.Context_unavailable reason; _ } ->
      Note (Say.resolve model.lang (Fleet_live_state.context_unavailable_label reason))
  | Observed.Loading _ -> Note (Glyph.to_utf8 Glyph.Ellipsis)
  | Observed.Absent -> Note missing
  | Observed.Unreported -> Note (say ~ko:"미보고" ~en:"unreported")
  | Observed.Failed _ -> Note (say ~ko:"조회 실패" ~en:"fetch failed")

let below_turns (model : Model.t) (k : Wire_keepers_roster.keeper_summary) =
  let day =
    Fleet_roster.sparkline_24h ~now_unix:model.freshness.last_wall_unix ~keeper:k.name
      model.fleet
  in
  match Ops_common.samples_of_floats day with
  | [||] -> Note (Ops_common.say model ~ko:"누적 합계" ~en:"lifetime total")
  | samples -> Trend samples

let below_cost (model : Model.t) (k : Wire_keepers_roster.keeper_summary) =
  Note
    (Format_val.format_observed Format_val.Tokens
       (Observed.map Float.of_int
          (Runtime_spend_store.keeper_tokens ~keeper:k.name model.runtime))
       ~lang:model.lang)

let widest_bar = 12

(* A context this full is drawn in warm colours. *)
let nearly_full = 0.80

let draw_figure grid ~(rect : Rect.t) ~(theme : Theme.t) ~value_style figure below =
  let bg = Color.of_rgb theme.surface_1 in
  let { label; short; value } = figure in
  Ops_common.draw_kpi_line grid ~rect ~y:rect.y ~theme ~bg ~label ~short_label:short ~value
    ~val_style:value_style;
  if rect.h >= 2 then
    let y = rect.y + 1 in
    let width = Int.min widest_bar rect.w in
    match below with
    | Note text ->
        ignore
          (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y ~max_w:rect.w
             ~style:(Typography.whisper ~bg theme) text)
    | Fill ratio ->
        let gradient =
          if ratio >= nearly_full then Chart.Gradient.Thermal else Chart.Gradient.Cool_flow
        in
        ignore
          (Chart.draw_ratio_bar_run ~clip:rect grid ~x:rect.x ~y ~width ~theme ~bg
             ~unicode:true ~gradient ~ratio)
    | Trend samples ->
        ignore
          (Chart.draw_sparkline_run ~clip:rect grid ~x:rect.x ~y ~width ~theme ~bg
             ~unicode:true ~gradient:Chart.Gradient.Cool_flow samples)

let draw_figures grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    (k : Wire_keepers_roster.keeper_summary) =
  let figures = figures_of model k in
  let measured = Typography.anchor theme in
  let cells =
    [
      (figures.context, measured, below_context model k);
      (figures.turns, measured, below_turns model k);
      (figures.cost, measured, below_cost model k);
      ( figures.candles,
        Typography.ai ~bold:true theme,
        Note (Say.resolve model.lang (Ops_common.activation_label k.activation_mode)) );
    ]
  in
  let gap = if rect.w >= 72 then 3 else 2 in
  let draw_cell index ((cell : Rect.t), (figure, value_style, below)) =
    if not (Rect.is_empty cell) then begin
      let rule_x = cell.x - 2 in
      if index > 0 && rule_x >= rect.x && rule_x < Rect.right rect then
        Card.draw_v_hairline grid ~x:rule_x ~y:cell.y ~h:cell.h ~theme;
      draw_figure grid ~rect:cell ~theme ~value_style figure below
    end
  in
  let rects = Layout.split_h ~gap rect (List.map (fun _ -> Layout.Flex 1) cells) in
  Seq.iteri draw_cell (Seq.zip (List.to_seq rects) (List.to_seq cells))

let draw_full grid ~(rect : Rect.t) ~theme ~model k =
  let pad_x = Ops_common.pad_x_for ~model rect in
  let band, below = Rect.split_v rect ~top_h:2 in
  let figures, _ = Rect.split_v below ~top_h:2 in
  let figures = Card.pad_inner ~pad_x figures in
  draw_band grid ~rect:band ~theme ~model k;
  if not (Rect.is_empty figures) then draw_figures grid ~rect:figures ~theme ~model k;
  Card.draw_hairline ~pad_x grid ~rect ~y:(rect.y + 4) ~theme
