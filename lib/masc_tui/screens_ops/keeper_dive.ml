open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Embedded Live Keeper Preview Header + 4-Metric Telemetry Strip --- *)

let keeper_turns_24h_opt ~(model : Model.t) ~name =
  Fleet_roster.keeper_turns_24h ~now_unix:model.freshness.last_wall_unix
    ~keeper:name model.fleet

let draw_compact_preview_bar grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name (k : Wire_keepers_roster.keeper_summary) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_2 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    Cell_grid.fill_rect ~clip:rect grid ~rect
      ~style:(Typography.primary ~bg theme) ();
    let content = Card.pad_inner ~pad_x rect in
    if not (Rect.is_empty content) then begin
      let rt_lbl = Ops_common.human_runtime_label ~model k in
      let ctx_display = Observed.map Fleet_live_state.context_display k.context in
      let pct_s =
        match ctx_display with
        | Observed.Value
            { data = Fleet_live_state.Context_fill { ratio; estimated }; _ } ->
            Fleet_live_state.context_fill_label ~estimated ratio
        | Observed.Value { data = Fleet_live_state.Context_tokens_only tokens; _ } ->
            Format_val.format_value Format_val.Tokens (Float.of_int tokens)
        | Observed.Value { data = Fleet_live_state.Context_unavailable _; _ }
        | Observed.Loading _ | Observed.Absent | Observed.Unreported
        | Observed.Failed _ ->
            Glyph.to_utf8 Glyph.Missing_absent
      in
      let turns_label, turns_s =
        match keeper_turns_24h_opt ~model ~name with
        | Some n24 ->
            ( Ops_common.say model ~ko:"24h 턴" ~en:"24h Turns"
            , Format_val.format_value Format_val.Count (Float.of_int n24) )
        | None ->
            ( Ops_common.say model ~ko:"누적 턴" ~en:"Total turns"
            , Format_val.format_observed Format_val.Count
                (Observed.map Float.of_int k.total_turns)
                ~lang:model.lang )
      in
      let cost_s =
        Format_val.format_observed Format_val.Usd
          (Runtime_spend_store.keeper_cost_usd ~keeper:name model.runtime)
          ~lang:model.lang
      in
      let candle_s =
        match Ops_common.keeper_candle_milli ~model name with
        | Some balance ->
            Glyph.to_utf8 Glyph.Ai_spark ^ " "
            ^ Ops_common.format_milli_candles balance
        | None ->
            Glyph.to_utf8 Glyph.Ai_spark ^ " "
            ^ Glyph.to_utf8 Glyph.Missing_absent
      in
      let sep = Typography.sep_dot in
      let sep_w = Grapheme.display_width sep in
      let metrics_left =
        Printf.sprintf "Ctx %s%s%s %s%s%s" pct_s sep turns_label turns_s sep
          cost_s
      in
      let metrics_w =
        Grapheme.display_width metrics_left
        + sep_w
        + Grapheme.display_width candle_s
      in
      let rt_budget = content.w - metrics_w - sep_w in
      let cx = ref content.x in
      if rt_budget >= 4 && String.length rt_lbl > 0 then begin
        let adv =
          Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
            ~max_w:rt_budget ~style:(Typography.structure ~bg theme) rt_lbl
        in
        cx := !cx + adv;
        let adv_sep =
          Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
            ~max_w:(Int.max 0 (Rect.right content - !cx))
            ~style:(Typography.whisper ~bg ~italic:false theme)
            sep
        in
        cx := !cx + adv_sep
      end;
      let adv_m =
        Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
          ~max_w:(Int.max 0 (Rect.right content - !cx))
          ~style:(Typography.anchor ~bg theme)
          metrics_left
      in
      cx := !cx + adv_m;
      if !cx < Rect.right content then begin
        let adv_sep =
          Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
            ~max_w:(Int.max 0 (Rect.right content - !cx))
            ~style:(Typography.whisper ~bg ~italic:false theme)
            sep
        in
        cx := !cx + adv_sep
      end;
      if !cx < Rect.right content then
        ignore
          (Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
             ~max_w:(Int.max 0 (Rect.right content - !cx))
             ~style:(Typography.ai ~bg ~bold:true theme)
             candle_s)
    end

let draw_embedded_preview_header grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name (k : Wire_keepers_roster.keeper_summary) =
  let bg = Color.of_rgb theme.surface_1 in
  let pad_x = Ops_common.pad_x_for ~model rect in
  let sb_lbl, _ = Ops_common.keeper_sandbox_label ~model name in
  let rt_lbl = Ops_common.human_runtime_label ~model k in
  let turn_lbl = Ops_common.keeper_turn_summary ~model k in
  let age_s =
    match k.last_turn_at_unix with
    | Some ts ->
        Typography.sep_dot
        ^ Ops_common.format_age ~now_unix:model.freshness.last_wall_unix ts
            ~lang:model.lang
    | None -> ""
  in
  (* 1. 2-row surface_2 Hero Band *)
  Card.draw_section_band ~pad_x grid
    ~rect:(Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:2)
    ~theme ~left_title:name
    ~right_meta:(Printf.sprintf "%s · %s" k.company sb_lbl)
    ~subtitle:(Printf.sprintf "%s · %s%s" rt_lbl turn_lbl age_s)
    ();
  (* 2. 4 Compact Live Gauges / Metrics separated by Card.draw_v_hairline *)
  let kpi_rect =
    Card.pad_inner ~pad_x
      (Rect.make ~x:rect.x ~y:(rect.y + 2) ~w:rect.w ~h:2)
  in
  if not (Rect.is_empty kpi_rect) then begin
    let kpi_gap = if kpi_rect.w >= 72 then 3 else 2 in
    let cols =
      Layout.split_h ~gap:kpi_gap kpi_rect
        [ Layout.Flex 1; Layout.Flex 1; Layout.Flex 1; Layout.Flex 1 ]
    in
    let ctx_display = Observed.map Fleet_live_state.context_display k.context in
    let turns_label, turns_short, turns_s =
      match keeper_turns_24h_opt ~model ~name with
      | Some n24 ->
          ( Ops_common.say model ~ko:"24h 턴" ~en:"24h Turns"
          , Ops_common.say model ~ko:"24h" ~en:"24h"
          , Format_val.format_value Format_val.Count (Float.of_int n24) )
      | None ->
          ( Ops_common.say model ~ko:"누적 턴" ~en:"Total turns"
          , Ops_common.say model ~ko:"누적" ~en:"Tot"
          , Format_val.format_observed Format_val.Count
              (Observed.map Float.of_int k.total_turns)
              ~lang:model.lang )
    in
    let cost_s =
      Format_val.format_observed Format_val.Usd
        (Runtime_spend_store.keeper_cost_usd ~keeper:name model.runtime)
        ~lang:model.lang
    in
    let cost_label =
      match Runtime_spend_store.keeper_costs_window_label model.runtime with
      | Some w -> Ops_common.say model ~ko:(w ^ " 비용") ~en:(w ^ " Cost")
      | None -> Ops_common.say model ~ko:"비용" ~en:"Cost"
    in
    let candle_s =
      match Ops_common.keeper_candle_milli ~model name with
      | Some balance ->
          Glyph.to_utf8 Glyph.Ai_spark ^ " "
          ^ Ops_common.format_milli_candles balance
      | None ->
          Glyph.to_utf8 Glyph.Ai_spark ^ " " ^ Glyph.to_utf8 Glyph.Missing_absent
    in
    List.iteri
      (fun idx (cr : Rect.t) ->
        if
          idx > 0 && not (Rect.is_empty cr) && cr.x - 2 >= kpi_rect.x
          && cr.x - 2 < Rect.right kpi_rect
        then
          Card.draw_v_hairline ~bg grid ~x:(cr.x - 2) ~y:cr.y ~h:cr.h ~theme;
        if not (Rect.is_empty cr) then
          match idx with
          | 0 ->
              (* Context % gauge: a measured fill, the server's estimate
                 marked with "~", or the reason the server has no fill. *)
              let pct_s =
                match ctx_display with
                | Observed.Value
                    { data = Fleet_live_state.Context_fill { ratio; estimated }; _ }
                  ->
                    Fleet_live_state.context_fill_label ~estimated ratio
                | Observed.Value
                    { data = Fleet_live_state.Context_tokens_only tokens; _ } ->
                    Format_val.format_value Format_val.Tokens
                      (Float.of_int tokens)
                | Observed.Value
                    { data = Fleet_live_state.Context_unavailable _; _ }
                | Observed.Loading _ | Observed.Absent | Observed.Unreported
                | Observed.Failed _ ->
                    Glyph.to_utf8 Glyph.Missing_absent
              in
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:(Ops_common.say model ~ko:"컨텍스트" ~en:"Ctx")
                ~short_label:"Ctx" ~value:pct_s
                ~val_style:(Typography.anchor ~bg theme);
              if cr.h >= 2 then begin
                let whisper line =
                  ignore
                    (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                       ~max_w:cr.w ~style:(Typography.whisper ~bg theme) line)
                in
                match ctx_display with
                | Observed.Value
                    { data = Fleet_live_state.Context_fill { ratio; estimated = _ }; _ }
                  ->
                    ignore
                      (Chart.draw_ratio_bar_run ~clip:cr grid ~x:cr.x
                         ~y:(cr.y + 1) ~width:(Int.min 12 cr.w) ~theme ~bg
                         ~unicode:true
                         ~gradient:
                           (if ratio >= 0.80 then Chart.Gradient.Thermal
                            else Chart.Gradient.Cool_flow)
                         ~ratio)
                | Observed.Value
                    { data = Fleet_live_state.Context_tokens_only _; _ } ->
                    whisper
                      (Ops_common.say model ~ko:"컨텍스트 크기 미보고"
                         ~en:"window unreported")
                | Observed.Value
                    { data = Fleet_live_state.Context_unavailable reason; _ } ->
                    whisper
                      (Say.resolve model.lang
                         (Fleet_live_state.context_unavailable_label reason))
                | Observed.Loading _ -> whisper (Glyph.to_utf8 Glyph.Ellipsis)
                | Observed.Absent -> whisper (Glyph.to_utf8 Glyph.Missing_absent)
                | Observed.Unreported ->
                    whisper (Ops_common.say model ~ko:"미보고" ~en:"unreported")
                | Observed.Failed _ ->
                    whisper (Ops_common.say model ~ko:"조회 실패" ~en:"fetch failed")
              end
          | 1 ->
              (* Honest 24h Turns (from 24h sparkline) or explicit Total turns *)
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:turns_label ~short_label:turns_short
                ~value:turns_s ~val_style:(Typography.anchor ~bg theme);
              if cr.h >= 2 then
                let samples =
                  Ops_common.samples_of_floats
                    (Fleet_roster.sparkline_24h
                       ~now_unix:model.freshness.last_wall_unix ~keeper:name
                       model.fleet)
                in
                if Array.length samples > 0 then
                  ignore
                    (Chart.draw_sparkline_run ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                       ~width:(Int.min 12 cr.w) ~theme ~bg ~unicode:true
                       ~gradient:Chart.Gradient.Cool_flow samples)
                else
                  ignore
                    (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                       ~max_w:cr.w ~style:(Typography.whisper ~bg theme)
                       (Ops_common.say model ~ko:"누적 합계" ~en:"lifetime total"))
          | 2 ->
              (* Cost and tokens over the keeper-costs window *)
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:cost_label ~short_label:(Ops_common.say model ~ko:"비용" ~en:"$")
                ~value:cost_s ~val_style:(Typography.anchor ~bg theme);
              if cr.h >= 2 then
                let tok_s =
                  Format_val.format_observed Format_val.Tokens
                    (Observed.map Float.of_int
                       (Runtime_spend_store.keeper_tokens ~keeper:name model.runtime))
                    ~lang:model.lang
                in
                ignore
                  (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                     ~max_w:cr.w ~style:(Typography.whisper ~bg theme)
                     tok_s)
          | _ ->
              (* Candle balance in Violet *)
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:(Ops_common.say model ~ko:"Candle" ~en:"Candle")
                ~short_label:"" ~value:candle_s
                ~val_style:(Typography.ai ~bg ~bold:true theme);
              if cr.h >= 2 then
                ignore
                  (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                     ~max_w:cr.w ~style:(Typography.whisper ~bg theme)
                     (Say.resolve model.lang
                        (Ops_common.activation_label k.activation_mode))))
      cols
  end;
  Card.draw_hairline ~pad_x ~bg grid ~rect ~y:(rect.y + 4) ~theme

(* --- Unified 6-Tab Keeper Detail Entrypoint --- *)

let render_tabs_body ?history_rows ~embedded ~name ~tab ~(model : Model.t) ~cache
    ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    match Rbac_policy.decide_keeper_tab model.auth_session tab with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache ~rect
          ~theme ~model ~title:(Nav.keeper_tab_label tab) ~reason
    | Rbac.Allowed ->
    let turn_state = Chat_live_phase.fresh_turn_state ~model ~keeper:name in
    let keeper_opt =
      Fleet_state.find_keeper ~name model.fleet
      |> Option.map (fun (keeper : Wire_keepers_roster.keeper_summary) ->
           match turn_state with
           | Some (Wire_keeper_turns.Turn_active turn) -> { keeper with active_turn = Some turn }
           | Some Wire_keeper_turns.Turn_idle ->
               let health =
                 match keeper.health with
                 | Wire_keepers_roster.Keeper_working -> Wire_keepers_roster.Keeper_idle
                 | ( Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_idle | Wire_keepers_roster.Keeper_degraded
                   | Wire_keepers_roster.Keeper_recovering | Wire_keepers_roster.Keeper_failing | Wire_keepers_roster.Keeper_paused
                   | Wire_keepers_roster.Keeper_offline | Wire_keepers_roster.Keeper_booting ) as health -> health
               in
               { keeper with active_turn = None; health }
           | Some (Wire_keeper_turns.Turn_unavailable _) | None -> keeper)
    in
    let chat_activity, header_activity =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        Chat_live_phase.live_chat_phase_badges ~model ~keeper:name
      else None, None
    in
    let has_attn = Ops_common.keeper_has_attention model.attention name in
    let badge_opt =
      let badge =
        if has_attn then Some Ops_common.keeper_attention_badge
        else match keeper_opt with
          | None ->
              (match header_activity, turn_state with
               | None, Some Wire_keeper_turns.Turn_idle -> Some Ops_common.keeper_idle_badge
               | None, (Some (Wire_keeper_turns.Turn_active _ | Wire_keeper_turns.Turn_unavailable _) | None)
               | Some _, _ -> header_activity)
          | Some keeper ->
              let status = Ops_common.keeper_live_status ~has_attention:false keeper in
              match keeper.health with
              | Wire_keepers_roster.Keeper_working | Wire_keepers_roster.Keeper_healthy | Wire_keepers_roster.Keeper_idle ->
                  Some (Option.value header_activity ~default:status)
              | Wire_keepers_roster.Keeper_degraded | Wire_keepers_roster.Keeper_recovering | Wire_keepers_roster.Keeper_failing
              | Wire_keepers_roster.Keeper_paused | Wire_keepers_roster.Keeper_offline | Wire_keepers_roster.Keeper_booting ->
                  Some status
      in
      Option.map
        (fun (g, tok, lbl) ->
          { Card.glyph = Some g; text = Say.resolve model.lang lbl; tone = Some tok })
        badge
    in
    let tools_mode_pill =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        match Chat_tool_groups.tools_mode model with
        | Slash.Tools_compact -> None
        | Slash.Tools_results ->
            Some (Ops_common.say model ~ko:"도구: 결과 펼침" ~en:"Tools: results")
        | Slash.Tools_full ->
            Some (Ops_common.say model ~ko:"도구: 전체 펼침" ~en:"Tools: full")
      else None
    in
    let media_caps_pill =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        let runtimes = Runtime_accounts_store.runtime_options model.runtime in
        let matched_rt =
          match keeper_opt with
          | None -> None
          | Some k ->
              let rid = Wire_keepers_roster.keeper_runtime_id k in
              let mid =
                Option.map String.trim k.model_id |> Option.value ~default:""
              in
              List.find_opt
                (fun (r : Wire_runtime_resolved.runtime_option) ->
                  Option.equal String.equal (Some r.id) rid
                  || ((not (String.equal mid ""))
                      && Option.equal String.equal r.model (Some mid)))
                runtimes
        in
        match matched_rt with
        | Some r ->
            let tags =
              List.filter_map Fun.id
                [
                  (if Option.equal Bool.equal r.supports_image_input (Some true)
                   then Some "[Vision]"
                   else None);
                  (if Option.equal Bool.equal r.supports_image_output (Some true)
                   then Some "[Image Gen]"
                   else None);
                ]
            in
            if tags = [] then None else Some (String.concat " " tags)
        | None -> None
      else None
    in
    let company_sub =
      let base =
        match keeper_opt with
        | Some k ->
            let trimmed = String.trim k.company in
            if String.length trimmed > 0 then Some trimmed else None
        | None -> None
      in
      let tab_pill =
        if embedded then Some (Say.resolve model.lang (Nav.keeper_tab_label tab))
        else None
      in
      let parts =
        List.filter_map Fun.id [ tab_pill; media_caps_pill; tools_mode_pill; base ]
      in
      match parts with
      | [] -> None
      | xs -> Some (String.concat " · " xs)
    in
    let title =
      if embedded then
        Printf.sprintf "%s %s %s"
          (Ops_common.say model ~ko:"Keeper 프리뷰" ~en:"Keeper Preview")
          (Glyph.to_utf8 Glyph.Separator_dot)
          name
      else
        Printf.sprintf "%s %s %s"
          (Say.resolve model.lang (Nav.workspace_label Nav.Keepers))
          (Glyph.to_utf8 Glyph.Prompt_caret)
          name
    in
    let has_running_turn =
      Option.is_some (Chat_live_phase.escape_interrupt_target ~model ~keeper:name)
    in
    let can_explicit_interrupt =
      let turn = Fleet_state.active_turn_for ~keeper:name model.fleet in
      match Chat_live_phase.explicit_interrupt_target ~model ~keeper:name turn with
      | Some target ->
          not (Chat_live_phase.interrupt_target_pending ~model ~keeper:name target)
      | None -> false
    in
    let trace_sec =
      (Keeper_context_store.get_keeper ~keeper:name model.keeper_context)
        .trace_section
    in
    let card_focused =
      Pane_focus.body_has_focus model && ((not embedded) || model.nav.pane_index >= 1)
    in
    let hotkey =
      if not card_focused then None
      else if Nav.equal_keeper_tab tab Nav.Keeper_memory then None
      else if embedded then
        if Nav.equal_keeper_tab tab Nav.Keeper_config then
          Some
            (Ops_common.say model
               ~ko:"[Enter] 편집 · [Ctrl+S] 저장"
               ~en:"[Enter] Edit · [Ctrl+S] Save")
        else if Nav.equal_keeper_tab tab Nav.Keeper_trace then
          Some
            (match trace_sec with
            | Keeper_context_store.Trace_metrics_logs ->
                Ops_common.say model ~ko:"[t] 섹션" ~en:"[t] Section"
            | Keeper_context_store.Trace_context ->
                Ops_common.say model ~ko:"[t] 섹션 · [v] 하위탭" ~en:"[t] Section · [v] View"
            | Keeper_context_store.Trace_tool_calls ->
                Ops_common.say model ~ko:"[t] 섹션 · [Enter] 결과" ~en:"[t] Section · [Enter] Result"
            | Keeper_context_store.Trace_runtime ->
                Ops_common.say model ~ko:"[t] 섹션 · [r] 새로고침" ~en:"[t] Section · [r] Reload")
        else if Nav.equal_keeper_tab tab Nav.Keeper_work_sandbox then
          Some (Ops_common.say model ~ko:"[S] 옷장 · [%] 영수증" ~en:"[S] Wardrobe · [%] Receipts")
        else if Nav.equal_keeper_tab tab Nav.Keeper_identity then
          Some (Ops_common.say model ~ko:"[l] 로그인 · [a] 전환" ~en:"[l] Login · [a] Switch")
        else
          Some (Ops_common.say model ~ko:"[Ctrl+T] 대기열" ~en:"[Ctrl+T] Queue")
      else if Nav.equal_keeper_tab tab Nav.Keeper_config then
        Some
          (Ops_common.say model
             ~ko:"[Enter] 편집 · [Ctrl+S] 저장"
             ~en:"[Enter] Edit · [Ctrl+S] Save")
      else if Nav.equal_keeper_tab tab Nav.Keeper_trace then
        Some
          (match trace_sec with
          | Keeper_context_store.Trace_metrics_logs ->
              Ops_common.say model ~ko:"[t] 섹션 · [v] 보기" ~en:"[t] Section · [v] View"
          | Keeper_context_store.Trace_context ->
              Ops_common.say model ~ko:"[t] 섹션 · [v] 하위탭" ~en:"[t] Section · [v] View"
          | Keeper_context_store.Trace_tool_calls ->
              Ops_common.say model ~ko:"[t] 섹션 · [Enter] 결과" ~en:"[t] Section · [Enter] Result"
          | Keeper_context_store.Trace_runtime ->
              Ops_common.say model ~ko:"[t] 섹션 · [r] 새로고침" ~en:"[t] Section · [r] Reload")
      else if Nav.equal_keeper_tab tab Nav.Keeper_work_sandbox then
        Some (Ops_common.say model ~ko:"[S] 옷장 · [%] 영수증" ~en:"[S] Wardrobe · [%] Receipts")
      else if Nav.equal_keeper_tab tab Nav.Keeper_identity then
        Some (Ops_common.say model ~ko:"[l] 로그인 · [a] 전환" ~en:"[l] Login · [a] Switch")
      else if Nav.equal_keeper_tab tab Nav.Keeper_chat && has_running_turn then
        Some
          (Ops_common.say model ~ko:"[Esc/Ctrl+X] 턴 중단" ~en:"[Esc/Ctrl+X] Interrupt")
      else if
        Nav.equal_keeper_tab tab Nav.Keeper_chat && can_explicit_interrupt
      then
        Some
          (Ops_common.say model ~ko:"[Ctrl+X] 턴 중단" ~en:"[Ctrl+X] Interrupt")
      else None
    in
    let footer_hint =
      let stop_armed_for_here =
        match model.keeper_stop_armed with
        | Some (armed_name, _) -> String.equal armed_name name
        | None -> false
      in
      if stop_armed_for_here then
        Some
          (Ops_common.say model
             ~ko:"[D] 한 번 더 눌러 중지 확정 · [Esc] 취소"
             ~en:"Press [D] again to confirm stop · [Esc] Cancel")
      else if embedded then
        Some (Ops_common.say model ~ko:"[Enter/z] 확대" ~en:"[Enter/z] Zoom")
      else if Pane_focus.is_memory_diff_pin_surface model then
        Some
          (Ops_common.say model ~ko:"[D] 비교 구간 고정" ~en:"[D] Pin Diff")
      else if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        Some (Ops_common.say model ~ko:"[Ctrl+O] 도구 상세" ~en:"[Ctrl+O] Tools")
      else None
    in
    let card_spec : Card.spec =
      {
        (Card.default_spec ~title) with
        subtitle = company_sub;
        badge = badge_opt;
        hotkey;
        footer_hint;
        focused = card_focused;
      }
    in
    let inner = Card.draw ~cache grid ~rect ~theme card_spec in
    if Rect.is_empty inner then ()
    else
      let after_hero =
        let hero_h =
          Keeper_banner.keeper_hero_height ~embedded ~tab
            ~has_keeper:(Option.is_some keeper_opt) ~inner_h:inner.h
        in
        match keeper_opt with
        | None -> inner
        | Some k -> (
            match hero_h with
            | 1 ->
                (* Split preview: default-collapse the 5-row hero into a crisp
                   1-line summary bar so transcript/trace recovers 4 vertical rows. *)
                let hero_r, rest = Rect.split_v inner ~top_h:1 in
                draw_compact_preview_bar grid ~rect:hero_r ~theme ~model ~name k;
                rest
            | 5 ->
                (* Zoomed keeper inspection (non-Chat/non-Memory): render full
                   multi-row hero + 4-metric telemetry strip. *)
                let hero_r, rest = Rect.split_v inner ~top_h:5 in
                draw_embedded_preview_header grid ~rect:hero_r ~theme ~model
                  ~name k;
                rest
            | _ -> inner)
      in
      let content_rect = after_hero in
      let content_rect =
        if Rect.is_empty content_rect then content_rect
        else
          let n_rows =
            Keeper_banner.keeper_diagnostic_banner_height ~name ~avail_h:content_rect.h
              model
          in
          if n_rows <= 0 then content_rect
          else
            let rows = Keeper_banner.keeper_diagnostic_banner ~name model in
            let banner_rect, rest_rect = Rect.split_v content_rect ~top_h:n_rows in
            let bg = Color.of_rgb theme.surface_2 in
            List.iteri
              (fun idx (row : Keeper_banner.keeper_banner_row) ->
                if idx < n_rows then begin
                  let ry = banner_rect.y + idx in
                  let r_line =
                    Rect.make ~x:banner_rect.x ~y:ry ~w:banner_rect.w ~h:1
                  in
                  let st = Typography.status ~bg ~bold:(idx = 0) theme row.tone in
                  Cell_grid.fill_rect ~clip:r_line grid ~rect:r_line ~style:st ();
                  Card.draw_left_rail ~bg ~tone:row.tone grid ~x:r_line.x ~y:ry
                    ~h:1 ~theme;
                  ignore
                    (Ops_common.put_line ~clip:r_line grid ~x:(r_line.x + 2)
                       ~y:ry
                       ~max_w:(Int.max 0 (r_line.w - 3))
                       ~style:st
                       (Glyph.to_utf8 row.glyph ^ " " ^ row.text))
                end)
              rows;
            rest_rect
      in
      if not (Rect.is_empty content_rect) then
        match tab with
        | Nav.Keeper_chat ->
            Keeper_chat_view.render_chat_tab ?history_rows grid ~rect:content_rect ~theme ~model
              ~name ~activity:chat_activity keeper_opt
        | Nav.Keeper_trace ->
            Keeper_trace_view.render_trace_tab grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_memory ->
            Keeper_memory_view.render_memory_tab grid ~rect:content_rect ~theme ~model ~name
              ~focused:card_spec.focused
        | Nav.Keeper_work_sandbox ->
            Keeper_work_sandbox_view.render_work_sandbox_tab grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_config ->
            Keeper_config_view.render_config_tab grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_identity ->
            Keeper_identity_view.render_identity_tab grid ~rect:content_rect ~theme ~model ~name
