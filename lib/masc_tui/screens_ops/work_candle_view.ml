open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Candle Economy & Scorecard (ZERO Nested Boxes) --- *)

let tr ~lang ~ko ~en = Say.resolve lang (Say.make ~ko ~en)

let human_policy ~lang = function
  | "enabled" | "decay_enabled" -> tr ~lang ~ko:"반감기 감쇠" ~en:"decay enabled"
  | "off" | "disabled" | "decay_off" -> tr ~lang ~ko:"감쇠 꺼짐" ~en:"decay off"
  | "fixed" -> tr ~lang ~ko:"고정" ~en:"fixed"
  | other -> other

let human_slot ~lang slot =
  match slot with
  | "head" -> tr ~lang ~ko:"머리" ~en:"head"
  | "eyes" | "face" -> tr ~lang ~ko:"얼굴" ~en:slot
  | "neck" -> tr ~lang ~ko:"목" ~en:"neck"
  | "badge" | "pin" -> tr ~lang ~ko:"배지" ~en:slot
  | "aura" | "bg" | "background" -> tr ~lang ~ko:"배경" ~en:slot
  | other -> other

let candle_event_summary ~lang = function
  | Wire_candle.Candle_paid { goal_id; total_milli; allocations } ->
      let amount = Ops_common.format_milli_candles total_milli in
      let count = List.length allocations in
      ( tr ~lang ~ko:"지급" ~en:"paid"
      , Theme.Status_ai
      , tr ~lang
          ~ko:(Printf.sprintf "%s · %s (%d명)" goal_id amount count)
          ~en:(Printf.sprintf "%s · %s (%d keepers)" goal_id amount count) )
  | Wire_candle.Candle_purchased { keeper; item; amount_milli; equipped } ->
      let amount = Ops_common.format_milli_candles amount_milli in
      ( tr ~lang ~ko:"구매" ~en:"purchase"
      , Theme.Status_active
      , tr ~lang
          ~ko:
            (Printf.sprintf "%s · %s %s (%s)" keeper item
               (if equipped then "구매·장착" else "구매")
               amount)
          ~en:
            (Printf.sprintf "%s %s %s (%s)" keeper
               (if equipped then "bought and equipped" else "bought")
               item amount) )
  | Wire_candle.Candle_granted { keeper; amount_milli; reason } ->
      ( tr ~lang ~ko:"부여" ~en:"grant"
      , Theme.Status_ai
      , Printf.sprintf "%s +%s (%s)" keeper
          (Ops_common.format_milli_candles amount_milli)
          reason )
  | Wire_candle.Candle_gifted { from_keeper; to_keeper; amount_milli; _ } ->
      let amount = Ops_common.format_milli_candles amount_milli in
      ( tr ~lang ~ko:"선물" ~en:"gift"
      , Theme.Status_active
      , tr ~lang
          ~ko:(Printf.sprintf "%s → %s (%s)" from_keeper to_keeper amount)
          ~en:(Printf.sprintf "%s -> %s (%s)" from_keeper to_keeper amount) )
  | Wire_candle.Candle_gifted_item { from_keeper; to_keeper; item } ->
      ( tr ~lang ~ko:"물품 선물" ~en:"gift-item"
      , Theme.Status_active
      , tr ~lang
          ~ko:(Printf.sprintf "%s → %s (%s)" from_keeper to_keeper item)
          ~en:(Printf.sprintf "%s -> %s (%s)" from_keeper to_keeper item) )
  | Wire_candle.Candle_equipped { keeper; slot; choice } ->
      ( tr ~lang ~ko:"장착" ~en:"equip"
      , Theme.Status_ok
      , tr ~lang
          ~ko:
            (Printf.sprintf "%s [%s: %s]" keeper (human_slot ~lang slot) choice)
          ~en:(Printf.sprintf "%s [%s=%s]" keeper slot choice) )
  | Wire_candle.Candle_half_life_set { mode; half_life_hours; _ } ->
      let h =
        match half_life_hours with
        | Some n ->
            tr ~lang
              ~ko:(Printf.sprintf " %d시간" n)
              ~en:(Printf.sprintf " %dh" n)
        | None -> ""
      in
      ( tr ~lang ~ko:"반감기" ~en:"half-life"
      , Theme.Status_historical
      , human_policy ~lang mode ^ h )
  | Wire_candle.Candle_snapshot { goal_id; title; linked_task_count } ->
      ( tr ~lang ~ko:"스냅샷" ~en:"snapshot"
      , Theme.Status_historical
      , tr ~lang
          ~ko:(Printf.sprintf "%s (작업 %d건) %s" goal_id linked_task_count title)
          ~en:(Printf.sprintf "%s (%d tasks) %s" goal_id linked_task_count title) )
  | Wire_candle.Candle_payout_owed { goal_id } ->
      (tr ~lang ~ko:"지급 대기" ~en:"owed", Theme.Status_attention, goal_id)
  | Wire_candle.Candle_candidates
      { goal_id; candidate_task_count; candidate_keeper_count; _ } ->
      ( tr ~lang ~ko:"후보 집계" ~en:"candidates"
      , Theme.Status_active
      , tr ~lang
          ~ko:
            (Printf.sprintf "%s (작업 %d · 키퍼 %d)" goal_id candidate_task_count
               candidate_keeper_count)
          ~en:
            (Printf.sprintf "%s (%dt / %dk)" goal_id candidate_task_count
               candidate_keeper_count) )
  | Wire_candle.Candle_candidates_fenced { goal_id; observation; _ } ->
      ( tr ~lang ~ko:"보류" ~en:"fenced"
      , Theme.Status_attention
      , Printf.sprintf "%s · %s" goal_id observation )
  | Wire_candle.Candle_window_held { goal_id; task_count } ->
      ( tr ~lang ~ko:"창 보류" ~en:"held"
      , Theme.Status_attention
      , tr ~lang
          ~ko:(Printf.sprintf "%s (작업 %d건)" goal_id task_count)
          ~en:(Printf.sprintf "%s (%d tasks)" goal_id task_count) )
  | Wire_candle.Candle_window_released { goal_id } ->
      (tr ~lang ~ko:"보류 해제" ~en:"released", Theme.Status_ok, goal_id)
  | Wire_candle.Candle_unattributed { goal_id; reason; diagnostic_hint; _ } ->
      let hint =
        match diagnostic_hint with
        | Some h -> " · " ^ h
        | None ->
            " · "
            ^ Say.resolve lang
                (Say.make ~ko:"연결 작업 없음" ~en:"no linked tasks")
      in
      ( tr ~lang ~ko:"미귀속" ~en:"unattrib"
      , Theme.Status_critical
      , Printf.sprintf "%s (%s)%s" goal_id reason hint )
  | Wire_candle.Candle_payout_failed { goal_id; due_date } ->
      ( tr ~lang ~ko:"지급 실패" ~en:"failed"
      , Theme.Status_critical
      , tr ~lang
          ~ko:(Printf.sprintf "%s (마감 %s)" goal_id due_date)
          ~en:(Printf.sprintf "%s (due %s)" goal_id due_date) )

let candle_decay_parameters (ledger : Wire_candle.candle_ledger) =
  match
    ( ledger.balance_error
    , float_of_string_opt ledger.circulating_milli
    , ledger.half_life_sec )
  with
  | None, Some milli, Some half_life_sec
    when Float.is_finite milli && milli >= 0.0
         && Float.is_finite half_life_sec && half_life_sec > 0.0 ->
      Some (milli /. 1000.0, half_life_sec)
  | _ -> None

let build_decay_curve_samples ~circulating_c ~half_life_sec =
  let sample_count = 28 in
  let horizon_sec = 7.0 *. 86400.0 in
  Array.init sample_count (fun i ->
      let seconds = horizon_sec *. Float.of_int i /. Float.of_int (sample_count - 1) in
      circulating_c *. Float.pow 0.5 (seconds /. half_life_sec))

let draw_candle_kpi_strip grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~cache ~ledger_opt ~unlinked_n ~unattrib_n ~fenced_n =
  let circ_str, issued_str, burned_str, hl_label, active_k, policy_s =
    match ledger_opt with
    | Some (l : Wire_candle.candle_ledger) ->
        let hl =
          match l.half_life_sec with
          | Some s when Float.is_finite s && s > 0.0 ->
              Format_val.format_duration_s s
          | Some _ | None -> Glyph.to_utf8 Glyph.Missing_absent
        in
        ( Ops_common.format_milli_string l.circulating_milli
        , Ops_common.format_milli_string l.issued_milli
        , Ops_common.format_milli_string l.burned_milli
        , hl
        , l.active_keepers
        , human_policy ~lang:model.lang l.policy_configuration )
    | None ->
        let dash = Glyph.to_utf8 Glyph.Missing_absent in
        (dash, dash, dash, dash, 0, dash)
  in
  let spec : Card.spec =
    {
      (Card.default_spec
         ~title:
           (Ops_common.say model ~ko:"캔들 경제 · 반감기 요약"
              ~en:"Candle Economy · Half-Life"))
      with
      subtitle =
        Some
          (if fenced_n > 0 then
             Ops_common.say model
               ~ko:(Printf.sprintf "유통 %s · 백로그 보류 %d" circ_str fenced_n)
               ~en:(Printf.sprintf "Circulating %s · %d backlog hold" circ_str fenced_n)
           else
             Ops_common.say model
               ~ko:(Printf.sprintf "유통 %s" circ_str)
               ~en:(Printf.sprintf "Circulating %s" circ_str));
      badge =
        Some
          {
            Card.glyph = Some Glyph.Ai_spark;
            text = circ_str;
            tone = Some Theme.Status_ai;
          };
      footer_hint =
        Some
          (Ops_common.say model
             ~ko:"초상화 장신구 전용"
             ~en:"Portrait accessories only");
    }
  in
  let inner = Card.draw ~cache grid ~rect ~theme spec in
  if not (Rect.is_empty inner) then begin
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model inner in
    let content = Card.pad_inner ~pad_x inner in
    let col_count = if content.w >= 88 then 4 else if content.w >= 48 then 2 else 1 in
    let constraints = List.init col_count (fun _ -> Layout.Flex 1) in
    let cols = Layout.split_h ~gap:3 content constraints in
    let paint_kpi col_r ~label ~hero ~hero_style ~sub ~sub_style =
      if not (Rect.is_empty col_r) then begin
        let lbl_fit = label ^ "  " in
        let adv =
          Ops_common.put_line ~clip:col_r grid ~x:col_r.x ~y:col_r.y
            ~max_w:(Int.min (col_r.w / 2) (Grapheme.display_width lbl_fit))
            ~style:(Typography.structure ~bg theme)
            lbl_fit
        in
        ignore
          (Ops_common.put_line ~clip:col_r grid ~x:(col_r.x + adv) ~y:col_r.y
             ~max_w:(Int.max 0 (col_r.w - adv))
             ~style:hero_style hero);
        if col_r.h >= 2 then
          ignore
            (Ops_common.put_line ~clip:col_r grid ~x:col_r.x ~y:(col_r.y + 1)
               ~max_w:col_r.w ~style:sub_style sub)
      end
    in
    let diag_hero, diag_st, diag_sub =
      if unattrib_n > 0 || fenced_n > 0 || unlinked_n > 0 then
        ( Printf.sprintf "%s %s"
            (Glyph.to_utf8 Glyph.Warning_triangle)
            (Ops_common.say model
               ~ko:(Printf.sprintf "백로그 보류 %d" fenced_n)
               ~en:(Printf.sprintf "%d backlog hold" fenced_n))
        , Typography.status ~bg ~bold:true theme Theme.Status_attention
        , Ops_common.say model
            ~ko:(Printf.sprintf "미귀속 %d · 미연결 작업 %d건" unattrib_n unlinked_n)
            ~en:(Printf.sprintf "%d unattrib · %d unlinked tasks" unattrib_n unlinked_n) )
      else
        ( Glyph.to_utf8 Glyph.Live_healthy ^ " "
          ^ Ops_common.say model ~ko:"정상 귀속" ~en:"Attributed OK"
        , Typography.status ~bg ~bold:true theme Theme.Status_ok
        , Ops_common.say model
            ~ko:"초상화 장신구 전용 (도구·모델 불가)"
            ~en:"portrait accessories only (no tools/models)" )
    in
    let items =
      [
        ( Ops_common.say model ~ko:"유통량" ~en:"Circulating"
        , Glyph.to_utf8 Glyph.Ai_spark ^ " " ^ circ_str
        , Typography.ai ~bg ~bold:true theme
        , Ops_common.say model
            ~ko:(Printf.sprintf "보유 키퍼 %d명" active_k)
            ~en:(Printf.sprintf "%d active keepers" active_k)
        , Typography.whisper ~bg theme );
        ( Ops_common.say model ~ko:"발행" ~en:"Issued"
        , issued_str
        , Typography.anchor ~bg theme
        , Printf.sprintf "%s %s"
            (Ops_common.say model ~ko:"소각" ~en:"Burned") burned_str
        , Typography.whisper ~bg theme );
        ( Ops_common.say model ~ko:"반감기" ~en:"Half-Life"
        , hl_label
        , Typography.anchor ~bg theme
        , Printf.sprintf "%s: %s"
            (Ops_common.say model ~ko:"정책" ~en:"Policy") policy_s
        , Typography.whisper ~bg theme );
        ( Ops_common.say model ~ko:"진단" ~en:"Health"
        , diag_hero
        , diag_st
        , diag_sub
        , Typography.whisper ~bg theme );
      ]
    in
    List.iteri
      (fun idx (col_r : Rect.t) ->
        if idx > 0 && col_r.x >= 2 then
          Card.draw_v_hairline ~bg grid ~x:(col_r.x - 2) ~y:content.y
            ~h:content.h ~theme;
        match List.nth_opt items idx with
        | Some (label, hero, hero_style, sub, sub_style) ->
            paint_kpi col_r ~label ~hero ~hero_style ~sub ~sub_style
        | None -> ())
      cols
  end

let render_candle_scorecard ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let bp = Ops_common.layout_bp model in
    let ledger_opt = Observed.to_option model.work.candle_ledger in
    let unlinked_n = Work_store.unlinked_task_count model.work in
    let unattrib_n, fenced_n =
      match ledger_opt with
      | Some l -> (l.diagnostics.unattributed_count, l.diagnostics.backlog_fenced_count)
      | None -> (0, 0)
    in
    (* Peer sibling layout: Top 4-KPI Summary Strip + Main 2-Column Split (ZERO nested boxes!) *)
    let kpi_rect, main_rect =
      if rect.h >= 14 then
        match Layout.split_v_bp bp rect [ Layout.Fixed 4; Layout.Flex 1 ] with
        | [ t; b ] -> (t, b)
        | _ -> (Rect.empty, rect)
      else (Rect.empty, rect)
    in
    if not (Rect.is_empty kpi_rect) then
      draw_candle_kpi_strip grid ~rect:kpi_rect ~theme ~model ~cache ~ledger_opt
        ~unlinked_n ~unattrib_n ~fenced_n;
    if Rect.is_empty main_rect then ()
    else
      let left_rect, right_rect =
        if main_rect.w >= 96 then
          let ratio =
            Model.effective_split_ratio_for_width ~total_w:main_rect.w
              ~base:0.56 model
          in
          match
            Layout.split_h_bp bp main_rect [ Layout.Ratio ratio; Layout.Flex 1 ]
          with
          | [ l; r ] -> (l, r)
          | _ -> (main_rect, Rect.empty)
        else
          match
            Layout.split_v_bp bp main_rect [ Layout.Ratio 0.55; Layout.Flex 1 ]
          with
          | [ t; b ] -> (t, b)
          | _ -> (main_rect, Rect.empty)
      in
      (* Left Column: TWO peer sibling cards with gap_y = 1 (Wide/Std) *)
      let bal_rect, ev_rect =
        match
          Layout.split_v_bp bp left_rect [ Layout.Ratio 0.54; Layout.Flex 1 ]
        with
        | [ t; b ] -> (t, b)
        | _ -> (left_rect, Rect.empty)
      in
      let decay = Option.bind ledger_opt candle_decay_parameters in
      let balance_title =
        match decay with
        | Some (_, half_life_sec) ->
            Printf.sprintf "%s (%s)"
              (Ops_common.say model ~ko:"반감기 감쇠 곡선 · 키퍼 잔액"
                 ~en:"Half-Life Decay & Balances")
              (Format_val.format_duration_s half_life_sec)
        | None -> Ops_common.say model ~ko:"키퍼별 잔액" ~en:"Keeper Balances"
      in
      let bal_spec : Card.spec =
        {
          (Card.default_spec ~title:balance_title)
          with
          badge =
            (match ledger_opt with
            | Some l ->
                Some
                  {
                    Card.glyph = Some Glyph.Ai_spark;
                    text =
                      Ops_common.say model
                        ~ko:
                          (Printf.sprintf "유통 %s"
                             (Ops_common.format_milli_string l.circulating_milli))
                        ~en:
                          (Printf.sprintf "Circulating %s"
                             (Ops_common.format_milli_string l.circulating_milli));
                    tone = Some Theme.Status_ai;
                  }
            | None -> None);
          focused = Model.pane_focused model 0;
        }
      in
      let b_inner = Card.draw ~cache grid ~rect:bal_rect ~theme bal_spec in
      if not (Rect.is_empty b_inner) then begin
        let bg = Color.of_rgb theme.surface_1 in
        let pad_x = Ops_common.pad_x_for ~model b_inner in
        let content = Card.pad_inner ~pad_x b_inner in
        match ledger_opt with
        | None ->
            Ops_common.draw_observed_empty grid ~rect:b_inner ~theme
              ~lang:model.lang model.work.candle_ledger
              ~empty_msg:
                (Say.make ~ko:"캔들 원장 데이터 없음" ~en:"No candle ledger data")
        | Some _ ->
            let chart_h =
              match decay with
              | None -> 0
              | Some _ ->
                  if content.h >= 10 then 6
                  else if content.h >= 6 then 4
                  else if content.h >= 3 then 2
                  else 0
            in
            let chart_r, rest_r = Rect.split_v content ~top_h:chart_h in
            (match decay with
            | Some (circulating_c, half_life_sec) when chart_h > 0 ->
              let decay_samples = build_decay_curve_samples ~circulating_c ~half_life_sec in
              let sample_count = Float.of_int (Array.length decay_samples) in
              let decay_avg =
                Array.fold_left (fun sum value -> sum +. (value /. sample_count))
                  0.0 decay_samples
              in
              let samples = Array.map (fun value -> Chart.Series.Value value) decay_samples in
              let spec : Chart.Spec.t =
                {
                  title =
                    Say.make
                      ~ko:"반감기 감쇠 곡선" ~en:"Half-Life Decay";
                  kind =
                    Chart.Spec.Time_series
                      {
                        series =
                          {
                            Chart.Series.label = Say.literal "";
                            unit = Format_val.Candles;
                            gradient = Chart.Gradient.Ai_flow;
                            samples;
                            current =
                              Observed.known ~observed_at:Clock.Mono.zero
                                circulating_c;
                            peak =
                              Observed.known ~observed_at:Clock.Mono.zero
                                circulating_c;
                            avg =
                              Observed.known ~observed_at:Clock.Mono.zero
                                decay_avg;
                            delta_pct = None;
                          };
                        scale =
                          Chart.Scale.Auto_ceil { floor = 0.0; nice_step = true };
                        window = Chart.Time_window.Next_7d;
                      };
                  hotkey_hint = None;
                }
              in
              ignore
                (Chart.draw grid ~rect:chart_r ~theme
                   ~caps:Ops_common.default_caps ~lang:model.lang
                   ~show_title:false spec)
            | None | Some _ -> ());
            if not (Rect.is_empty rest_r) then begin
              let tbl_y =
                if chart_h > 0 && rest_r.h >= 3 then begin
                  Card.draw_hairline ~pad_x:0 ~bg
                    ~label:
                      (Ops_common.say model ~ko:"키퍼별 잔액"
                         ~en:"Keeper Balances")
                    grid ~rect:rest_r ~y:rest_r.y ~theme;
                  rest_r.y + 1
                end
                else rest_r.y
              in
              let tbl_r =
                Rect.make ~x:b_inner.x ~y:tbl_y ~w:b_inner.w
                  ~h:(Int.max 0 (Rect.bottom rest_r - tbl_y))
              in
              let filtered_balances = Work_store.filtered_candle_balances model.work in
              if filtered_balances = [] then begin
                let empty_r = Card.pad_inner ~pad_x tbl_r in
                if not (Rect.is_empty empty_r) then begin
                  Card.draw_left_rail ~bg ~tone:Theme.Status_attention grid
                    ~x:empty_r.x ~y:empty_r.y ~h:1 ~theme;
                  let msg =
                    if not (String.equal (String.trim model.work.filter_query) "")
                    then
                      Ops_common.say model
                        ~ko:"필터와 일치하는 캔들 잔액이 없습니다"
                        ~en:"No candle balances match the filter"
                    else
                      Ops_common.say model
                        ~ko:
                          (Printf.sprintf
                             "발행된 잔액 없음 · 미연결 작업 %d건을 목표에 연결하면 캔들이 발행됩니다"
                             unlinked_n)
                        ~en:
                          (Printf.sprintf
                             "No minted balances · link %d unlinked tasks to Goals to mint Candles"
                             unlinked_n)
                  in
                  ignore
                    (Ops_common.put_line ~clip:empty_r grid ~x:(empty_r.x + 2)
                       ~y:empty_r.y
                       ~max_w:(Int.max 0 (empty_r.w - 2))
                       ~style:(Typography.whisper ~bg theme)
                       msg)
                end
              end
              else
                let max_bal =
                  List.fold_left
                    (fun acc (b : Wire_candle.candle_balance_row) ->
                      Int.max acc b.balance_milli)
                    1 filtered_balances
                in
                let cols : Table.column list =
                  [
                    {
                      id = "keeper";
                      header = Say.make ~ko:"키퍼" ~en:"Keeper";
                      priority = 0;
                      min_width = 12;
                      max_width = Some 20;
                      weight = 3;
                      align = Table.Left;
                    };
                    {
                      id = "bar";
                      header = Say.make ~ko:"비중" ~en:"Share";
                      priority = 1;
                      min_width = 10;
                      max_width = Some 16;
                      weight = 2;
                      align = Table.Right;
                    };
                    {
                      id = "balance";
                      header = Say.make ~ko:"잔액" ~en:"Balance";
                      priority = 0;
                      min_width = 9;
                      max_width = Some 12;
                      weight = 2;
                      align = Table.Right;
                    };
                  ]
                in
                let rows =
                  List.map
                    (fun (b : Wire_candle.candle_balance_row) ->
                      let ratio =
                        Float.max 0.0
                          (Float.min 1.0
                             (Float.of_int b.balance_milli /. Float.of_int max_bal))
                      in
                      {
                        Table.id = b.keeper;
                        cells =
                          [
                            ("keeper", Table.text_cell b.keeper);
                            ( "bar"
                            , Table.Gauge
                                {
                                  ratio;
                                  gradient = Chart.Gradient.Ai_flow;
                                  label = None;
                                } );
                            ( "balance"
                            , Table.text_cell ~fg:(Color.of_rgb theme.status_ai)
                                ~attrs:Attr.bold
                                (Ops_common.format_milli_candles b.balance_milli) );
                          ];
                      })
                    filtered_balances
                in
                ignore
                  (Table.draw grid ~rect:tbl_r ~theme
                     ~caps:Ops_common.default_caps ~lang:model.lang
                     ~scroll:model.work.scroll_offset
                     ~selected:model.work.selected_index
                     ~focused:(Model.pane_focused model 0)
                     ~col_gap:(Layout.table_col_gap bp) ~columns:cols rows)
            end
      end;
      (* Bottom-Left Peer Card: Append-only Ledger Events *)
      if not (Rect.is_empty ev_rect) then begin
        let ev_spec : Card.spec =
          {
            (Card.default_spec
               ~title:
                 (Ops_common.say model ~ko:"원장 이벤트"
                    ~en:"Ledger Events"))
            with
            subtitle = None;
            hotkey =
              (if Model.pane_focused model 1 then
                 Some
                   (Ops_common.say model ~ko:"[↑↓] 스크롤" ~en:"[↑↓] Scroll")
               else None);
            focused = Model.pane_focused model 1;
          }
        in
        let e_inner = Card.draw ~cache grid ~rect:ev_rect ~theme ev_spec in
        if not (Rect.is_empty e_inner) then
          match ledger_opt with
          | None ->
              Ops_common.draw_observed_empty grid ~rect:e_inner ~theme
                ~lang:model.lang model.work.candle_ledger
                ~empty_msg:(Say.make ~ko:"원장 이벤트 없음" ~en:"No ledger events")
          | Some ledger ->
              let cols : Table.column list =
                [
                  {
                    id = "seq";
                    header = Say.literal "#";
                    priority = 2;
                    min_width = 4;
                    max_width = Some 5;
                    weight = 1;
                    align = Table.Right;
                  };
                  {
                    id = "kind";
                    header = Say.make ~ko:"유형" ~en:"Event";
                    priority = 0;
                    min_width = 9;
                    max_width = Some 12;
                    weight = 1;
                    align = Table.Left;
                  };
                  {
                    id = "time";
                    header = Say.make ~ko:"시각" ~en:"Time";
                    priority = 3;
                    min_width = 5;
                    max_width = Some 6;
                    weight = 1;
                    align = Table.Right;
                  };
                  {
                    id = "detail";
                    header = Say.make ~ko:"세부 내용" ~en:"Detail";
                    priority = 0;
                    min_width = 16;
                    max_width = None;
                    weight = 5;
                    align = Table.Left;
                  };
                ]
              in
              let rows =
                List.map
                  (fun (ev : Wire_candle.candle_event) ->
                    let kind_s, tok, detail =
                      candle_event_summary ~lang:model.lang ev.kind
                    in
                    {
                      Table.id = Int.to_string ev.seq;
                      cells =
                        [
                          ( "seq"
                          , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                              (Int.to_string ev.seq) );
                          ( "kind"
                          , Table.Badge { glyph = None; text = kind_s; tone = tok } );
                          ( "time"
                          , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                              ~attrs:Attr.italic
                              (Ops_common.format_hhmm
                                 ~tz_offset_sec:model.tz_offset_sec ev.at_unix) );
                          ("detail", Table.text_cell detail);
                        ];
                    })
                  ledger.recent_events
              in
              if rows = [] then
                Ops_common.draw_observed_empty grid ~rect:e_inner ~theme
                  ~lang:model.lang model.work.candle_ledger
                  ~empty_msg:
                    (Say.make ~ko:"기록된 원장 이벤트가 없습니다"
                       ~en:"No ledger events recorded")
              else
                ignore
                  (Table.draw grid ~rect:e_inner ~theme
                     ~caps:Ops_common.default_caps ~lang:model.lang
                     ~scroll:model.work.ledger_scroll_offset
                     ~focused:(Model.pane_focused model 1)
                     ~col_gap:(Layout.table_col_gap bp) ~columns:cols rows)
      end;
      (* Right Peer Card: Daily / 7d Group & Top Keeper Leaderboard *)
      if not (Rect.is_empty right_rect) then begin
        let lb_spec : Card.spec =
          {
            (Card.default_spec
               ~title:
                 (Ops_common.say model ~ko:"일간 · 7일 조직 · 키퍼 성과"
                    ~en:"Daily / 7d Achievement Board"))
            with
            hotkey =
              Some
                (Ops_common.say model ~ko:"[e] 캔들 설정" ~en:"[e] Candle Settings");
            footer_hint =
              (if Rect.is_empty kpi_rect then
                 Some
                   (Ops_common.say model ~ko:"초상화 전용 · 백로그 보류 진단"
                      ~en:"Portrait only · backlog hold diagnostics")
               else None);
          }
        in
        let r_inner = Card.draw ~cache grid ~rect:right_rect ~theme lb_spec in
        if not (Rect.is_empty r_inner) then begin
          let r_bg = Color.of_rgb theme.surface_1 in
          let pad_x = Ops_common.pad_x_for ~model r_inner in
          let content = Card.pad_inner ~pad_x r_inner in
          let y = ref content.y in
          let bot = Rect.bottom content in
          (* 1. Authoritative 24h KPI strip via Model.effective_scorecard *)
          let sc = Model.effective_scorecard model in
          let fmt_i o =
            Format_val.format_observed Format_val.Count
              (Observed.map Float.of_int o)
              ~lang:model.lang
          in
          if content.h >= 4 && content.w >= 32 then begin
            let kpi_gap = if content.w >= 54 then 3 else 2 in
            let kcols =
              Layout.split_h ~gap:kpi_gap
                (Rect.make ~x:content.x ~y:!y ~w:content.w ~h:2)
                [ Layout.Flex 1; Layout.Flex 1; Layout.Flex 1 ]
            in
            let done_sub =
              let posts_part =
                match Observed.to_option sc.board_posts_24h with
                | Some n ->
                    Some
                      (Printf.sprintf "%s %s"
                         (Ops_common.say model ~ko:"게시" ~en:"Posts")
                         (Format_val.format_value Format_val.Count
                            (Float.of_int n)))
                | None -> None
              in
              let goals_part =
                match Observed.to_option sc.goals_completed_24h with
                | Some n ->
                    Some
                      (Printf.sprintf "%s %s"
                         (Ops_common.say model ~ko:"목표" ~en:"Goals")
                         (Format_val.format_value Format_val.Count
                            (Float.of_int n)))
                | None -> None
              in
              match (posts_part, goals_part) with
              | Some p, Some g -> p ^ " · " ^ g
              | Some p, None -> p
              | None, Some g -> g
              | None, None ->
                  Printf.sprintf "%s %s"
                    (Ops_common.say model ~ko:"목표" ~en:"Goals")
                    (fmt_i sc.goals_completed_24h)
            in
            let verify_val =
              let p_s = fmt_i sc.verifications_passed_24h in
              let r_s = fmt_i sc.verifications_rejected_24h in
              match
                ( Observed.is_value sc.verifications_passed_24h
                , Observed.is_value sc.verifications_rejected_24h )
              with
              | true, true -> Printf.sprintf "%s/%s" p_s r_s
              | false, false when String.equal p_s r_s -> p_s
              | false, false | true, false | false, true ->
                  Printf.sprintf "%s / %s" p_s r_s
            in
            let kpis =
              [
                ( Ops_common.say model ~ko:"완료(24h)" ~en:"Done 24h"
                , Ops_common.say model ~ko:"완료" ~en:"Done"
                , fmt_i sc.tasks_done_24h
                , Typography.status ~bg:r_bg ~bold:true theme Theme.Status_ok
                , done_sub );
                ( Ops_common.say model ~ko:"검증 통과" ~en:"Verify"
                , Ops_common.say model ~ko:"검증" ~en:"Ver"
                , verify_val
                , Typography.accent ~bg:r_bg ~bold:true theme
                , Ops_common.say model ~ko:"통과 / 반려" ~en:"pass / rej" );
                ( Ops_common.say model ~ko:"24h 턴" ~en:"24h Turns"
                , Ops_common.say model ~ko:"턴" ~en:"Trn"
                , fmt_i sc.turns_24h
                , Typography.anchor ~bg:r_bg theme
                , Format_val.format_observed Format_val.Usd sc.cost_24h_usd
                    ~lang:model.lang );
              ]
            in
            List.iteri
              (fun idx (cr : Rect.t) ->
                if
                  idx > 0 && not (Rect.is_empty cr) && cr.x - 2 >= content.x
                  && cr.x - 2 < Rect.right content
                then
                  Card.draw_v_hairline ~bg:r_bg grid ~x:(cr.x - 2) ~y:cr.y
                    ~h:2 ~theme;
                match List.nth_opt kpis idx with
                | Some (lbl, short_lbl, v, v_st, sub) ->
                    Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme
                      ~bg:r_bg ~label:lbl ~short_label:short_lbl ~value:v
                      ~val_style:v_st;
                    ignore
                      (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                         ~max_w:cr.w
                         ~style:(Typography.whisper ~bg:r_bg theme)
                         sub)
                | None -> ())
              kcols;
            y := !y + 2
          end;
          (* 2. Company/Group Ranked Bars (unfiltered, using company_groups_with_costs!) *)
          let unfiltered_fleet = { model.fleet with filter_query = "" } in
          let costs_assoc = Runtime_store.keeper_costs_24h_assoc model.runtime in
          let groups =
            Fleet_roster.company_groups_with_costs
              ~now_unix:model.freshness.last_wall_unix
              ~keeper_costs_24h:costs_assoc unfiltered_fleet
          in
          let grp_cnt = List.length groups in
          if !y > content.y && !y + 2 < bot then incr y;
          if !y < bot then begin
            let lb_label =
              if grp_cnt > 0 then
                Ops_common.say model
                  ~ko:(Printf.sprintf "조직별 성과 (%d개 조직)" grp_cnt)
                  ~en:(Printf.sprintf "Company Leaderboard (%d)" grp_cnt)
              else
                Ops_common.say model ~ko:"조직별 성과" ~en:"Company Leaderboard"
            in
            Card.draw_hairline ~pad_x:0 ~bg:r_bg ~label:lb_label grid
              ~rect:content ~y:!y ~theme;
            incr y
          end;
          let tasks = Work_store.tasks model.work in
          let company_done_count (grp : Wire_fleet.company_group) =
            let names =
              List.map (fun (k : Wire_fleet.keeper_summary) -> k.name) grp.keepers
            in
            List.fold_left
              (fun acc (tk : Wire_tasks.task) ->
                if Ops_common.task_is_done tk.status then
                  match Ops_common.task_assignee_opt tk.status with
                  | Some a when List.exists (String.equal a) names -> acc + 1
                  | Some _ | None -> acc
                else acc)
              0 tasks
          in
          let sorted_groups =
            List.stable_sort
              (fun a b ->
                let c = Int.compare (company_done_count b) (company_done_count a) in
                if c <> 0 then c
                else
                  let t = Int.compare b.turns_24h a.turns_24h in
                  if t <> 0 then t
                  else Int.compare b.working_count a.working_count)
              groups
          in
          let max_g_score =
            List.fold_left
              (fun acc g ->
                Int.max acc (Int.max (company_done_count g) g.running_count))
              1 sorted_groups
          in
          List.iteri
            (fun idx (grp : Wire_fleet.company_group) ->
              if !y < bot then begin
                let done_n = company_done_count grp in
                let rank_name = Printf.sprintf "%d. %s" (idx + 1) grp.company in
                let meta =
                  Ops_common.say model
                    ~ko:
                      (Printf.sprintf "%d건 · %d/%d" done_n grp.running_count
                         (List.length grp.keepers))
                    ~en:
                      (Printf.sprintf "%dt · %d/%d" done_n grp.running_count
                         (List.length grp.keepers))
                in
                let row_x = if content.w >= 32 then content.x + 2 else content.x in
                let row_w = Rect.right content - row_x in
                let meta_w = Grapheme.display_width meta in
                let bar_w =
                  if row_w >= 46 && row_w - meta_w - 11 >= 10 then 8
                  else 0
                in
                let name_w =
                  Int.max 0
                    (row_w - meta_w - (if bar_w > 0 then bar_w + 3 else 2))
                in
                let name_st =
                  if idx = 0 then Typography.anchor ~bg:r_bg theme
                  else Typography.primary ~bg:r_bg theme
                in
                if name_w > 0 then
                  ignore
                    (Ops_common.put_line ~clip:content grid ~x:row_x ~y:!y
                       ~max_w:name_w ~style:name_st rank_name);
                if bar_w > 0 then begin
                  let score = Int.max done_n grp.running_count in
                  let ratio =
                    Float.max 0.0
                      (Float.min 1.0
                         (Float.of_int score /. Float.of_int max_g_score))
                  in
                  let bx = Rect.right content - meta_w - bar_w - 2 in
                  if bx >= row_x + name_w + 1 then
                    ignore
                      (Chart.draw_ratio_bar_run ~clip:content grid ~x:bx ~y:!y
                         ~width:bar_w ~theme ~bg:r_bg ~unicode:true
                         ~gradient:Chart.Gradient.Efficiency ~ratio)
                end;
                let meta_x =
                  Int.max
                    (if name_w > 0 then row_x + name_w + 1 else row_x)
                    (Rect.right content - meta_w)
                in
                let avail_meta_w = Int.max 0 (Rect.right content - meta_x) in
                if avail_meta_w > 0 then
                  ignore
                    (Ops_common.put_line ~clip:content grid ~x:meta_x ~y:!y
                       ~max_w:(Int.min meta_w avail_meta_w)
                       ~style:(Typography.whisper ~bg:r_bg theme)
                       meta);
                incr y
              end)
            (List.take 5 sorted_groups);
          (* 3. Top Contributing Keepers *)
          if !y + 2 < bot then incr y;
          if !y < bot then begin
            Card.draw_hairline ~pad_x:0 ~bg:r_bg
              ~label:
                (Ops_common.say model ~ko:"상위 기여 키퍼" ~en:"Top Keepers")
              grid ~rect:content ~y:!y ~theme;
            incr y
          end;
          let keepers = Fleet_roster.filtered_keepers unfiltered_fleet in
          let keeper_score (k : Wire_fleet.keeper_summary) =
            let done_t =
              List.fold_left
                (fun acc (tk : Wire_tasks.task) ->
                  if Ops_common.task_is_done tk.status then
                    match Ops_common.task_assignee_opt tk.status with
                    | Some a when String.equal a k.name -> acc + 1
                    | Some _ | None -> acc
                  else acc)
                0 tasks
            in
            let turns =
              match k.total_turns with
              | Observed.Value { data; _ } -> data
              | Observed.Loading _
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed _ ->
                  0
            in
            (done_t, turns)
          in
          let top_keepers =
            List.stable_sort
              (fun a b ->
                let da, ta = keeper_score a in
                let db, tb = keeper_score b in
                let c = Int.compare db da in
                if c <> 0 then c else Int.compare tb ta)
              keepers
          in
          List.iteri
            (fun idx (k : Wire_fleet.keeper_summary) ->
              if !y < bot then begin
                let d_n, t_n = keeper_score k in
                let c_str =
                  match Ops_common.keeper_candle_milli ~model k.name with
                  | Some balance ->
                      Printf.sprintf "  %s %s"
                        (Glyph.to_utf8 Glyph.Ai_spark)
                        (Ops_common.format_milli_candles balance)
                  | None -> ""
                in
                let left_s = Printf.sprintf "%d. %s" (idx + 1) k.name in
                let stats_s =
                  Ops_common.say model
                    ~ko:(Printf.sprintf "%d건 · %d턴" d_n t_n)
                    ~en:(Printf.sprintf "%dt · %d turns" d_n t_n)
                in
                let row_x = if content.w >= 32 then content.x + 2 else content.x in
                let row_w = Rect.right content - row_x in
                let c_w = Grapheme.display_width c_str in
                let st_w = Grapheme.display_width stats_s in
                let name_max = Int.max 8 (row_w - st_w - c_w - 2) in
                let name_st =
                  if idx = 0 then Typography.anchor ~bg:r_bg theme
                  else Typography.primary ~bg:r_bg theme
                in
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:row_x ~y:!y
                     ~max_w:name_max ~style:name_st left_s);
                let rx = ref (Rect.right content) in
                if c_w > 0 && !rx - c_w > row_x + 10 then begin
                  rx := !rx - c_w;
                  ignore
                    (Ops_common.put_line ~clip:content grid ~x:!rx ~y:!y
                       ~max_w:c_w ~style:(Typography.ai ~bg:r_bg theme) c_str)
                end;
                if !rx - st_w > row_x + 10 then begin
                  rx := !rx - st_w;
                  ignore
                    (Ops_common.put_line ~clip:content grid ~x:!rx ~y:!y
                       ~max_w:st_w ~style:(Typography.whisper ~bg:r_bg theme)
                       stats_s)
                end;
                incr y
              end)
            (List.take (Int.max 0 (bot - !y)) top_keepers)
        end
      end
