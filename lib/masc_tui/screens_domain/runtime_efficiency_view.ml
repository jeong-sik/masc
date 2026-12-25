open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let draw_kpi_strip ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp ~lang ~(model : Model.t) ~(rt : Runtime_state.t)
    (spend_rows : Runtime_spend_store.keeper_spend_row list) =
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ~subtitle:"24h"
         (Say.resolve lang
            (Say.make ~ko:"효율 · 지출 요약" ~en:"Efficiency & Spend Summary")))
  in
  if Rect.is_empty inner then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let cols =
      Layout.split_h ~gap:1 inner
        [ Layout.Flex 1; Layout.Flex 1; Layout.Flex 1; Layout.Flex 1 ]
    in
    let pad = if Layout.equal_breakpoint bp Layout.Wide then 2 else 1 in
    let draw_cell idx cell ~label ~value ~val_style ~sub ?gauge_ratio () =
      if idx > 0 then
        Card.draw_v_hairline ~bg grid ~x:(cell.Rect.x - 1) ~y:inner.y ~h:inner.h
          ~theme;
      let c = Card.pad_inner ~pad_x:pad ~pad_y:0 cell in
      if not (Rect.is_empty c) then begin
        let y0 = c.y in
        ignore
          (H.put_clipped ~grid ~clip:c ~x:c.x ~y:y0 ~max_w:c.w
             ~style:(H.secondary_style ~theme ())
             label);
        if c.h >= 2 then begin
          let y1 = c.y + 1 in
          let vw =
            H.put_clipped ~grid ~clip:c ~x:c.x ~y:y1 ~max_w:c.w ~style:val_style
              value
          in
          let rem = c.w - vw - 1 in
          match gauge_ratio with
          | Some ratio when rem >= 8 ->
              let bw = Int.min 10 rem in
              ignore
                (Chart.draw_ratio_bar_run ~clip:c grid ~x:(Rect.right c - bw)
                   ~y:y1 ~width:bw ~theme ~bg ~unicode:true
                   ~gradient:Chart.Gradient.Efficiency ~ratio)
          | Some _ | None ->
              if rem >= 4 && not (String.equal sub "") then
                ignore
                  (H.put_right ~grid ~clip:c ~right_x:(Rect.right c) ~y:y1
                     ~max_w:rem ~style:(H.whisper_style ~theme ()) sub)
        end
        else
          ignore
            (H.put_right ~grid ~clip:c ~right_x:(Rect.right c) ~y:y0
               ~max_w:(Int.max 0 (c.w - Grapheme.display_width label - 1))
               ~style:val_style value)
      end
    in
    let cache_obs = Runtime_spend_store.effective_cache_hit_pct rt in
    let cache_val = Format_val.format_observed Format_val.Percent cache_obs ~lang in
    let cache_style, cache_ratio =
      match Observed.to_option cache_obs with
      | Some pct ->
          let tone =
            if pct >= 70.0 then Theme.Status_ok
            else if pct >= 40.0 then Theme.Status_attention
            else Theme.Status_critical
          in
          ( H.status_style ~theme ~attrs:Attr.bold tone
          , Some (Float.max 0.0 (Float.min 1.0 (pct /. 100.0))) )
      | None -> (H.whisper_style ~theme (), None)
    in
    let spend_bd = Runtime_spend_store.spend_24h_breakdown rt in
    let spend_val =
      Format_val.format_observed Format_val.Usd spend_bd.total_usd ~lang
    in
    let spend_label =
      match spend_bd.source with
      | Runtime_spend_store.Spend_provider_24h ->
          Say.resolve lang
            (Say.make ~ko:"24h 제공자 지출" ~en:"24h Provider Spend")
      | Runtime_spend_store.Spend_keeper_turns_24h ->
          Say.resolve lang
            (Say.make ~ko:"24h Keeper 귀속 지출" ~en:"24h Keeper Spend")
      | Runtime_spend_store.Spend_unreported ->
          Say.resolve lang (Say.make ~ko:"24h 총 지출" ~en:"24h Total Spend")
    in
    let spend_sub =
      match
        ( spend_bd.source
        , Observed.to_option spend_bd.keeper_attributed_usd )
      with
      | Runtime_spend_store.Spend_provider_24h, Some kp_usd ->
          Printf.sprintf "%s %s"
            (Say.resolve lang (Say.make ~ko:"Keeper" ~en:"Kp"))
            (Format_val.format_value Format_val.Usd kp_usd)
      | Runtime_spend_store.Spend_provider_24h, None ->
          Say.resolve lang (Say.make ~ko:"제공자" ~en:"Provider")
      | Runtime_spend_store.Spend_keeper_turns_24h, _ ->
          Say.resolve lang (Say.make ~ko:"Keeper 귀속" ~en:"Keeper-only")
      | Runtime_spend_store.Spend_unreported, _ -> "24h"
    in
    let calls_val, calls_sub =
      match Runtime_spend_store.tool_series_totals rt with
      | Some (calls, fails, p95_opt) ->
          let p95_s =
            match p95_opt with
            | Some ms ->
                "p95 " ^ Format_val.format_value Format_val.Milliseconds ms
            | None ->
                if fails > 0 then Printf.sprintf "%d fail" fails else "24h"
          in
          ( Format_val.format_value Format_val.Count (float_of_int calls)
          , p95_s )
      | None -> (Glyph.to_utf8 Glyph.Missing_absent, "")
    in
    let models_n =
      match Observed.to_option rt.models_metrics with
      | Some m -> List.length m.models
      | None -> (
          match Observed.to_option rt.runtime_metrics with
          | Some r -> List.length r.runtimes
          | None -> List.length (Runtime_accounts_store.runtime_options rt))
    in
    let active_roster =
      match Observed.to_option model.fleet.keepers with
      | Some ks -> ks
      | None -> []
    in
    let active_val, active_sub =
      if active_roster <> [] then
        let roster_tbl = Hashtbl.create (max 16 (List.length active_roster)) in
        List.iter
          (fun (k : Wire_keepers_roster.keeper_summary) ->
            Hashtbl.replace roster_tbl k.name ())
          active_roster;
        let active_n = List.length active_roster in
        let retired_n =
          List.fold_left
            (fun acc (r : Runtime_spend_store.keeper_spend_row) ->
              if Hashtbl.mem roster_tbl r.keeper then acc else acc + 1)
            0 spend_rows
        in
        let orgs = List.length (Fleet_roster.company_groups model.fleet) in
        if retired_n > 0 then
          ( Printf.sprintf "%d %s · %d %s" active_n
              (Say.resolve lang (Say.make ~ko:"활성" ~en:"act"))
              retired_n
              (Say.resolve lang (Say.make ~ko:"이력" ~en:"hist"))
          , Printf.sprintf "%d %s · %d %s" models_n
              (Say.resolve lang (Say.make ~ko:"모델" ~en:"mdl"))
              orgs
              (Say.resolve lang (Say.make ~ko:"조직" ~en:"org")) )
        else
          ( Printf.sprintf "%d %s · %d %s" models_n
              (Say.resolve lang (Say.make ~ko:"모델" ~en:"mdl"))
              active_n
              (Say.resolve lang (Say.make ~ko:"활성" ~en:"act"))
          , if orgs > 0 then
              Say.resolve lang
                (Say.make ~ko:(Printf.sprintf "%d 조직" orgs)
                   ~en:(Printf.sprintf "%d orgs" orgs))
            else "" )
      else
        let keepers_n = List.length spend_rows in
        let cos = List.length (Runtime_spend_store.company_spend_rollups rt) in
        ( Printf.sprintf "%d %s · %d %s" models_n
            (Say.resolve lang (Say.make ~ko:"모델" ~en:"mdl"))
            keepers_n
            (Say.resolve lang (Say.make ~ko:"Keeper" ~en:"kp"))
        , if cos > 0 then
            Say.resolve lang
              (Say.make ~ko:(Printf.sprintf "%d 조직" cos)
                 ~en:(Printf.sprintf "%d orgs" cos))
          else "" )
    in
    match cols with
    | [ c0; c1; c2; c3 ] ->
        draw_cell 0 c0
          ~label:(Say.resolve lang (Say.make ~ko:"24h 캐시 적중" ~en:"24h Cache Hit"))
          ~value:cache_val ~val_style:cache_style ~sub:"" ?gauge_ratio:cache_ratio ();
        draw_cell 1 c1
          ~label:spend_label
          ~value:spend_val ~val_style:(H.anchor_style ~theme ()) ~sub:spend_sub ();
        draw_cell 2 c2
          ~label:(Say.resolve lang (Say.make ~ko:"24h 호출 · p95" ~en:"24h Calls & p95"))
          ~value:calls_val ~val_style:(H.anchor_style ~theme ()) ~sub:calls_sub ();
        draw_cell 3 c3
          ~label:(Say.resolve lang (Say.make ~ko:"활성 모델 · Keeper" ~en:"Models & Keepers"))
          ~value:active_val ~val_style:(H.anchor_style ~theme ()) ~sub:active_sub ()
    | _ -> ()

let is_observed_loading = function
  | Observed.Loading _ -> true
  | Observed.Value _ | Observed.Absent | Observed.Unreported | Observed.Failed _
    ->
      false

let build_cache_hit_samples ~(rt : Runtime_state.t) =
  let hourly = Runtime_spend_store.cache_hit_series_24h rt in
  let has_hourly = List.exists (fun (_, p) -> Option.is_some p) hourly in
  if has_hourly then
    Array.of_list
      (List.map
         (fun (_, pct_opt) ->
           match pct_opt with
           | Some pct when Float.is_finite pct ->
               let clamped = Float.max 0.0 (Float.min 100.0 pct) in
               if clamped <= 0.0 then Chart.Series.Zero
               else Chart.Series.Value clamped
           | Some _ | None -> Chart.Series.Absent)
         hourly)
  else
    match Observed.to_option rt.efficiency with
    | Some eff when eff.velocity <> [] ->
        Array.of_list
          (List.map
             (fun (v : Wire_keeper_efficiency.token_velocity_sample) ->
               match
                 ( Observed.to_option v.input_tok_per_min
                 , Observed.to_option v.cache_read_tok_per_min )
               with
               | Some inp, Some cr when inp > 0.0 ->
                   let pct =
                     Float.max 0.0 (Float.min 100.0 (cr /. inp *. 100.0))
                   in
                   if pct <= 0.0 then Chart.Series.Zero
                   else Chart.Series.Value pct
               | Some _, Some _ -> Chart.Series.Absent
               | None, _ | _, None -> Chart.Series.Absent)
             eff.velocity)
    | Some _ | None ->
        if is_observed_loading rt.models_metrics || is_observed_loading rt.efficiency
        then [| Chart.Series.Unread |]
        else [| Chart.Series.Absent |]

(* Prompt cache hit % over 24 hours. *)
let draw_cache_hits ~(model : Model.t) ~cache ~(rt : Runtime_state.t)
    ~rect:(cache_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let series_stats = Chart.Series.stats ~observed_at:model.freshness.last_mono in
  let cache_pct_obs = Runtime_spend_store.effective_cache_hit_pct rt in
  let cache_badge_txt =
    Format_val.format_observed Format_val.Percent cache_pct_obs ~lang
  in
  let cache_badge =
    match cache_pct_obs with
    | Observed.Value { data; _ } ->
        let tone =
          if data >= 70.0 then Theme.Status_ok
          else if data >= 40.0 then Theme.Status_attention
          else Theme.Status_critical
        in
        H.make_badge ~glyph:Glyph.Live_healthy ~tone cache_badge_txt
    | Observed.Loading _ ->
        H.make_badge ~glyph:Glyph.Transport_reconnecting
          ~tone:Theme.Status_active cache_badge_txt
    | Observed.Absent | Observed.Unreported ->
        H.make_badge ~tone:Theme.Status_historical cache_badge_txt
    | Observed.Failed _ ->
        H.make_badge ~glyph:Glyph.Live_failing ~tone:Theme.Status_critical
          cache_badge_txt
  in
  let cache_inner =
    Card.draw ~cache grid ~rect:cache_rect ~theme
      (H.card_spec ~badge:cache_badge ~subtitle:"0..100%"
         (Say.resolve lang
            (Say.make ~ko:"프롬프트 캐시 적중률 (24h %)"
               ~en:"Prompt Cache Hit Rate (24h %)")))
  in
  let cache_content = H.pad_content ~bp cache_inner in
  if not (Rect.is_empty cache_content) then begin
    let samples = build_cache_hit_samples ~rt in
    let s_cur, s_peak, avg = series_stats samples in
    let current =
      if Observed.is_value cache_pct_obs then cache_pct_obs else s_cur
    in
    let peak =
      match (s_peak, current) with
      | Observed.Value { data = p; observed_at }, Observed.Value { data = c; _ } ->
          Observed.known ~observed_at (Float.max p c)
      | ( Observed.Value _
        , ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) ) ->
          s_peak
      | ( ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ )
        , Observed.Value _ ) ->
          current
      | ( ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ )
        , ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) ) ->
          s_peak
    in
    let spec : Chart.Spec.t =
      {
        title = Say.make ~ko:"캐시 적중률" ~en:"Cache Hit";
        hotkey_hint = None;
        kind =
          Chart.Spec.Time_series
            {
              series =
                {
                  label = Say.literal "";
                  unit = Format_val.Percent;
                  gradient = Chart.Gradient.Efficiency;
                  samples;
                  current;
                  peak;
                  avg;
                  delta_pct = None;
                };
              scale = Chart.Scale.Fixed_bounds { floor = 0.0; ceiling = 100.0 };
              window = Chart.Time_window.Last_24h;
            };
      }
    in
    ignore
      (Chart.draw grid ~rect:cache_content ~theme ~caps:H.default_caps ~lang
         ~show_title:false spec)
  end

(* What the Keepers got through in 24 hours, in and out on independent Y axes. *)
let draw_velocity ~(model : Model.t) ~cache ~(rt : Runtime_state.t)
    ~rect:(dual_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let series_stats = Chart.Series.stats ~observed_at:model.freshness.last_mono in
  let vel_kind = Runtime_spend_store.velocity_series_24h rt in
  let dual_title, dual_subtitle, dual_scale, upper_series, lower_series =
    match vel_kind with
    | Runtime_spend_store.Velocity_tokens pts ->
        let up = Array.of_list (List.map (fun (_, u, _) -> Chart.Series.sample u) pts) in
        let dn = Array.of_list (List.map (fun (_, _, l) -> Chart.Series.sample l) pts) in
        let uc, upk, uavg = series_stats up in
        let lc, lpk, lavg = series_stats dn in
        ( Say.make ~ko:"토큰 속도 (이중 반전)"
            ~en:"Token Velocity (Dual-Mirror)"
        , Say.make ~ko:"24h · tok" ~en:"24h · tok"
        , Chart.Scale.Synced_pair
        , {
            Chart.Series.label = Say.make ~ko:"입력/캐시" ~en:"Input/Cache";
            unit = Format_val.Tokens;
            gradient = Chart.Gradient.Cool_flow;
            samples = up;
            current = uc;
            peak = upk;
            avg = uavg;
            delta_pct = None;
          }
        , {
            Chart.Series.label = Say.make ~ko:"출력" ~en:"Output";
            unit = Format_val.Tokens;
            gradient = Chart.Gradient.Warm_flow;
            samples = dn;
            current = lc;
            peak = lpk;
            avg = lavg;
            delta_pct = None;
          } )
    | Runtime_spend_store.Velocity_calls_and_spend pts ->
        let up = Array.of_list (List.map (fun (_, u, _) -> Chart.Series.sample u) pts) in
        let dn_raw =
          Array.of_list
            (List.map
               (fun (_, _, cost) ->
                 match cost with
                 | Some value -> Chart.Series.sample value
                 | None -> Chart.Series.Absent)
               pts)
        in
        let uc, upk, uavg = series_stats up in
        let lc, lpk, lavg = series_stats dn_raw in
        let max_u = Option.value ~default:0. (Observed.to_option upk) in
        let max_l = Option.value ~default:0. (Observed.to_option lpk) in
        let top_max =
          Chart.Scale.nice_ceiling (if max_u > 0.0 then max_u else 1.0)
        in
        let bot_max = if max_l > 0.0 then max_l else 1.0 in
        let peak_usd =
          Format_val.format_observed Format_val.Usd lpk ~lang
        in
        let peak_unit = if Observed.is_value lpk then "/h" else "" in
        ( Say.make ~ko:"24h 처리량 · 비용 (이중 반전)"
            ~en:"24h Throughput & Cost (Dual-Mirror)"
        , Say.make
            ~ko:(Printf.sprintf "최대 %s%s" peak_usd peak_unit)
            ~en:(Printf.sprintf "peak %s%s" peak_usd peak_unit)
        , Chart.Scale.Dual_independent
            { top_min = 0.0; top_max; bot_min = 0.0; bot_max }
        , {
            Chart.Series.label = Say.make ~ko:"호출" ~en:"Calls";
            unit = Format_val.Count;
            gradient = Chart.Gradient.Cool_flow;
            samples = up;
            current = uc;
            peak = upk;
            avg = uavg;
            delta_pct = None;
          }
        , {
            Chart.Series.label = Say.make ~ko:"지출" ~en:"Spend";
            unit = Format_val.Usd;
            gradient = Chart.Gradient.Warm_flow;
            samples = dn_raw;
            current = lc;
            peak = lpk;
            avg = lavg;
            delta_pct = None;
          } )
    | Runtime_spend_store.Velocity_tool_calls_and_p95 buckets ->
        let series_stats =
          match Observed.observed_at (Runtime_tools_store.daily_tool_usage rt) with
          | Some observed_at -> Chart.Series.stats ~observed_at
          | None -> series_stats
        in
        let up = Tool_usage.samples Calls buckets in
        let dn_raw = Tool_usage.samples Latency_p95 buckets in
        let uc, upk, uavg = series_stats up in
        let lc, lpk, lavg = series_stats dn_raw in
        let max_u = Option.value ~default:0. (Observed.to_option upk) in
        let max_l = Option.value ~default:0. (Observed.to_option lpk) in
        let top_max =
          Chart.Scale.nice_ceiling (if max_u > 0.0 then max_u else 1.0)
        in
        let bot_max =
          Chart.Scale.nice_ceiling (if max_l > 0.0 then max_l else 1.0)
        in
        let peak_ms =
          Format_val.format_observed Format_val.Milliseconds lpk ~lang
        in
        ( Say.make ~ko:"24h 도구 부하 (이중 반전)"
            ~en:"24h Tool Load (Dual-Mirror)"
        , Say.make
            ~ko:(Printf.sprintf "최대 %s" peak_ms)
            ~en:(Printf.sprintf "peak %s" peak_ms)
        , Chart.Scale.Dual_independent
            { top_min = 0.0; top_max; bot_min = 0.0; bot_max }
        , {
            Chart.Series.label = Say.make ~ko:"호출" ~en:"Calls";
            unit = Format_val.Count;
            gradient = Chart.Gradient.Cool_flow;
            samples = up;
            current = uc;
            peak = upk;
            avg = uavg;
            delta_pct = None;
          }
        , {
            Chart.Series.label = Say.make ~ko:"지연 p95" ~en:"p95";
            unit = Format_val.Milliseconds;
            gradient = Chart.Gradient.Ai_flow;
            samples = dn_raw;
            current = lc;
            peak = lpk;
            avg = lavg;
            delta_pct = None;
          } )
    | Runtime_spend_store.Velocity_empty ->
        let empty_sample =
          if
            is_observed_loading rt.models_metrics
            || is_observed_loading rt.efficiency
            || is_observed_loading (Runtime_tools_store.daily_tool_usage rt)
          then [| Chart.Series.Unread |]
          else [| Chart.Series.Absent |]
        in
        let empty_s label unit gradient : Chart.Series.t =
          {
            label;
            unit;
            gradient;
            samples = empty_sample;
            current = Observed.absent;
            peak = Observed.absent;
            avg = Observed.absent;
            delta_pct = None;
          }
        in
        ( Say.make ~ko:"24h 처리량 · 지연 (이중 반전)"
            ~en:"24h Throughput & Latency (Dual-Mirror)"
        , Say.make ~ko:"24h" ~en:"24h"
        , Chart.Scale.Synced_pair
        , empty_s (Say.make ~ko:"입력/호출" ~en:"In/Calls") Format_val.Tokens
            Chart.Gradient.Cool_flow
        , empty_s (Say.make ~ko:"출력/지연" ~en:"Out/p95") Format_val.Tokens
            Chart.Gradient.Warm_flow )
  in
  let dual_inner =
    Card.draw ~cache grid ~rect:dual_rect ~theme
      (H.card_spec ~subtitle:(Say.resolve lang dual_subtitle)
         (Say.resolve lang dual_title))
  in
  let dual_content = H.pad_content ~bp dual_inner in
  if not (Rect.is_empty dual_content) then begin
    let spec : Chart.Spec.t =
      {
        title = dual_title;
        hotkey_hint = None;
        kind =
          Chart.Spec.Dual_inverted
            {
              upper = upper_series;
              lower = lower_series;
              scale = dual_scale;
              window = Chart.Time_window.Last_24h;
            };
      }
    in
    ignore
      (Chart.draw grid ~rect:dual_content ~theme ~caps:H.default_caps ~lang
         ~show_title:false spec)
  end

(* Cost and efficiency of each company and Keeper, with the window the rows are of. *)
let draw_spend_table ~(model : Model.t) ~cache ~(rt : Runtime_state.t)
    ~(spend_rows : Runtime_spend_store.keeper_spend_row list) ~rect:(bottom_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let active_roster_tbl : (string, unit) Hashtbl.t = Hashtbl.create 32 in
  let active_roster_loaded =
    match Observed.to_option model.fleet.keepers with
    | Some ks when ks <> [] ->
        List.iter
          (fun (k : Wire_keepers_roster.keeper_summary) ->
            Hashtbl.replace active_roster_tbl k.name ())
          ks;
        true
    | Some _ | None -> false
  in
  let active_in_tbl, retired_in_tbl =
    if not active_roster_loaded then (List.length spend_rows, 0)
    else
      List.fold_left
        (fun (act, ret) (r : Runtime_spend_store.keeper_spend_row) ->
          if Hashtbl.mem active_roster_tbl r.keeper then (act + 1, ret)
          else (act, ret + 1))
        (0, 0) spend_rows
  in
  let grouped_companies = Runtime_spend_store.grouped_keeper_spend_rows rt in
  let group_count = List.length grouped_companies in
  let groups_subtitle =
    if group_count > 0 then
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "%d개 조직 · Keeper별 비용 효율" group_count)
           ~en:
             (Printf.sprintf "%d Groups & Per-Keeper Cost Efficiency"
                group_count))
    else
      Say.resolve lang
        (Say.make ~ko:"조직 · Keeper별 비용 효율"
           ~en:"Groups & Per-Keeper Cost Efficiency")
  in
  let monthly_subtitle ~month ~days_covered =
    if active_roster_loaded && retired_in_tbl > 0 then
      Say.resolve lang
        (Say.make
           ~ko:
             (Printf.sprintf "%s (%dd) · %d 활성 · %d 이력" month
                days_covered active_in_tbl retired_in_tbl)
           ~en:
             (Printf.sprintf "%s (%dd) · %d active · %d retired" month
                days_covered active_in_tbl retired_in_tbl))
    else if group_count > 0 then
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "%s (%dd) · %d개 조직" month days_covered group_count)
           ~en:
             (Printf.sprintf "%s (%dd) · %d Groups" month days_covered
                group_count))
    else
      Say.resolve lang
        (Say.make
           ~ko:(Printf.sprintf "%s (%dd) · 조직별 비용" month days_covered)
           ~en:(Printf.sprintf "%s (%dd) · Group Spend" month days_covered))
  in
  let tbl_badge, tbl_subtitle =
    match Runtime_spend_store.keeper_spend_table_window rt with
    | Runtime_spend_store.Spend_window_mtd { month; days_covered } ->
        let badge =
          H.make_badge ~tone:Theme.Status_ai
            (Say.resolve lang
               (Say.make ~ko:"월간 누계 (MTD)" ~en:"Month-to-Date (MTD)"))
        in
        (Some badge, monthly_subtitle ~month ~days_covered)
    | Runtime_spend_store.Spend_window_month_complete { month; days_covered } ->
        let badge =
          H.make_badge ~tone:Theme.Status_ai
            (Say.resolve lang
               (Say.make ~ko:"월간 마감" ~en:"Month Complete"))
        in
        (Some badge, monthly_subtitle ~month ~days_covered)
    | Runtime_spend_store.Spend_window_24h { window_minutes } ->
        let hrs = Int.max 1 (window_minutes / 60) in
        let badge =
          H.make_badge ~tone:Theme.Status_active
            (Say.resolve lang
               (Say.make
                  ~ko:(Printf.sprintf "%dh Keeper 귀속" hrs)
                  ~en:(Printf.sprintf "%dh Keeper-Attributed" hrs)))
        in
        (Some badge, groups_subtitle)
    | Runtime_spend_store.Spend_window_none -> (None, groups_subtitle)
  in
  let tbl_inner =
    Card.draw ~cache grid ~rect:bottom_rect ~theme
      (H.card_spec ~focused:(Pane_focus.body_has_focus model) ?badge:tbl_badge
         ~subtitle:tbl_subtitle
         (Say.resolve lang
            (Say.make ~ko:"조직 · Keeper별 비용 효율 표"
               ~en:"Company & Keeper Cost Efficiency")))
  in
  if not (Rect.is_empty tbl_inner) then begin
    if spend_rows = [] then
      let obs_hint =
        if Observed.is_value rt.efficiency || Observed.is_value rt.keeper_costs
        then Observed.absent
        else rt.efficiency
      in
      H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp tbl_inner) ~theme
        ~lang obs_hint
    else
      let display_rows = Runtime_spend_store.keeper_spend_display_rows rt in
      let total_spend_all =
        List.fold_left
          (fun acc (r : Runtime_spend_store.keeper_spend_row) -> acc +. r.cost_usd)
          0.0 display_rows
      in
      let all_cost_complete =
        List.for_all (fun (r : Runtime_spend_store.keeper_spend_row) -> r.cost_complete) display_rows
      in
      let columns : Table.column list =
        [
          {
            id = "entity";
            header = Say.make ~ko:"조직 / Keeper" ~en:"Organization / Keeper";
            priority = 0;
            min_width = 18;
            max_width = None;
            weight = 3;
            align = Table.Left;
          };
          {
            id = "spend";
            header = Say.make ~ko:"비용 (USD)" ~en:"Cost USD";
            priority = 0;
            min_width = 9;
            max_width = Some 12;
            weight = 1;
            align = Table.Right;
          };
          {
            id = "calls";
            header = Say.make ~ko:"호출 / 턴" ~en:"Calls/Turns";
            priority = 2;
            min_width = 10;
            max_width = Some 14;
            weight = 1;
            align = Table.Right;
          };
          {
            id = "cache";
            header = Say.make ~ko:"캐시%" ~en:"Cache%";
            priority = 1;
            min_width = 7;
            max_width = Some 10;
            weight = 1;
            align = Table.Right;
          };
          {
            id = "efficiency";
            header = Say.make ~ko:"비용 효율" ~en:"Cost/Call";
            priority = 1;
            min_width = 14;
            max_width = Some 22;
            weight = 2;
            align = Table.Left;
          };
        ]
      in
      let table_rows =
        List.concat_map
          (fun (grp : Runtime_spend_store.company_spend_group) ->
            let comp = grp.company in
            let tot_usd = grp.total_cost_usd in
            let members = grp.members in
            let tot_calls, tot_turns =
              List.fold_left
                (fun (calls, turns) (m : Runtime_spend_store.keeper_spend_row) ->
                  (calls + m.calls, turns + m.turns))
                (0, 0) members
            in
            let comp_cache_cell =
              match Runtime_spend_store.cache_hit_pct_of_spend_rows members with
              | Some pct when Float.is_finite pct ->
                let tone =
                  if pct >= 70.0 then Theme.Status_ok
                  else if pct >= 40.0 then Theme.Status_attention
                  else Theme.Status_critical
                in
                Table.text_cell
                  ~fg:(Color.of_rgb (Theme.status_color theme tone))
                  (Format_val.format_value Format_val.Percent pct)
              | Some _ | None ->
                Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                  ~attrs:Attr.italic
                  (Glyph.to_utf8 Glyph.Missing_absent)
            in
            let share_ratio =
              if all_cost_complete && total_spend_all > 0.0 then
                Float.max 0.0 (Float.min 1.0 (tot_usd /. total_spend_all))
              else 0.0
            in
            let comp_per_call =
              if grp.cost_complete && tot_calls > 0 then
                Format_val.format_value Format_val.Usd
                  (tot_usd /. float_of_int tot_calls)
              else Glyph.to_utf8 Glyph.Missing_absent
            in
            let comp_row : Table.row =
              {
                id = "co:" ^ comp;
                cells =
                  [
                    ( "entity"
                    , Table.text_cell ~fg:(Color.of_rgb theme.accent)
                        ~attrs:Attr.bold
                        (Printf.sprintf "%s %s (%d)"
                           (Glyph.to_utf8 Glyph.Expand_open)
                           comp (List.length members)) );
                    ( "spend"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_bright)
                        ~attrs:Attr.bold
                        (if grp.cost_complete then
                           Format_val.format_value Format_val.Usd tot_usd
                         else Glyph.to_utf8 Glyph.Missing_absent) );
                    ( "calls"
                    , Table.text_cell
                        (Printf.sprintf "%s / %dt"
                           (Format_val.format_value Format_val.Count
                              (float_of_int tot_calls))
                           tot_turns) );
                    ("cache", comp_cache_cell);
                    ( "efficiency"
                    , if all_cost_complete then
                        Table.Gauge
                          {
                            ratio = share_ratio;
                            gradient = Chart.Gradient.Thermal;
                            label = Some comp_per_call;
                          }
                      else
                        Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          ~attrs:Attr.italic
                          (Glyph.to_utf8 Glyph.Missing_absent) );
                  ];
              }
            in
            let member_rows =
              List.map
                (fun (m : Runtime_spend_store.keeper_spend_row) ->
                  let cache_cell =
                    match Observed.to_option m.cache_hit_pct with
                    | Some pct when Float.is_finite pct ->
                        let tone =
                          if pct >= 70.0 then Theme.Status_ok
                          else if pct >= 40.0 then Theme.Status_attention
                          else Theme.Status_critical
                        in
                        Table.text_cell
                          ~fg:(Color.of_rgb (Theme.status_color theme tone))
                          (Format_val.format_value Format_val.Percent pct)
                    | Some _ | None ->
                        Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          ~attrs:Attr.italic
                          (Glyph.to_utf8 Glyph.Missing_absent)
                  in
                  let m_share =
                    if all_cost_complete && total_spend_all > 0.0 then
                      Float.max 0.0 (Float.min 1.0 (m.cost_usd /. total_spend_all))
                    else 0.0
                  in
                  let per_lbl =
                    if not m.cost_complete then Glyph.to_utf8 Glyph.Missing_absent
                    else
                      match m.cost_per_turn_usd with
                      | Some c -> Format_val.format_value Format_val.Usd c
                      | None ->
                          if m.calls > 0 then
                            Format_val.format_value Format_val.Usd
                              (m.cost_usd /. float_of_int m.calls)
                          else Glyph.to_utf8 Glyph.Missing_absent
                  in
                  let is_retired =
                    active_roster_loaded
                    && not (Hashtbl.mem active_roster_tbl m.keeper)
                  in
                  let entity_cell =
                    if is_retired then
                      Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                        ~attrs:Attr.italic
                        ("  " ^ m.keeper
                         ^ Say.resolve lang
                             (Say.make ~ko:" (이력)" ~en:" (retired)"))
                    else Table.text_cell ("  " ^ m.keeper)
                  in
                  {
                    Table.id = "kp:" ^ m.keeper;
                    cells =
                      [
                        ("entity", entity_cell);
                        ( "spend"
                        , Table.text_cell
                            (if m.cost_complete then
                               Format_val.format_value Format_val.Usd m.cost_usd
                             else Glyph.to_utf8 Glyph.Missing_absent) );
                        ( "calls"
                        , Table.text_cell
                            (Printf.sprintf "%s / %dt"
                               (Format_val.format_value Format_val.Count
                                  (float_of_int m.calls))
                               m.turns) );
                        ("cache", cache_cell);
                        ( "efficiency"
                        , if all_cost_complete then
                            Table.Gauge
                              {
                                ratio = m_share;
                                gradient = Chart.Gradient.Thermal;
                                label = Some per_lbl;
                              }
                          else
                            Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                              ~attrs:Attr.italic
                              (Glyph.to_utf8 Glyph.Missing_absent) );
                      ];
                  })
                members
            in
            comp_row :: member_rows)
          grouped_companies
      in
      let selected_keeper_row_idx =
        let kp_len = List.length display_rows in
        if kp_len = 0 then None
        else
          let clamped = Text_util.clamp_index kp_len rt.selected_index in
          match List.nth_opt display_rows clamped with
          | None -> None
          | Some target_kp ->
              let want_id = "kp:" ^ target_kp.keeper in
              let rec find i = function
                | [] -> None
                | (r : Table.row) :: rest ->
                    if String.equal r.id want_id then Some i
                    else find (i + 1) rest
              in
              find 0 table_rows
      in
      ignore
        (Table.draw grid ~rect:tbl_inner ~theme ~caps:H.default_caps ~lang
           ~col_gap:(Layout.table_col_gap bp) ~scroll:rt.scroll_offset
           ?selected:selected_keeper_row_idx ~focused:(Pane_focus.body_has_focus model)
           ~columns table_rows)
  end

let render ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt =
    match Observed.to_option model.fleet.keepers with
    | Some ks when ks <> [] ->
        Runtime_spend_store.sync_keeper_companies ks model.runtime
    | Some _ | None -> model.runtime
  in
  let spend_rows = Runtime_spend_store.keeper_spend_rows rt in
  let kpi_h = if rect.h >= 24 then 4 else 3 in
  let charts_ratio = if rect.h >= 34 then 0.48 else 0.44 in
  let kpi_rect, charts_rect, bottom_rect =
    match
      Layout.split_v_bp bp rect
        [ Layout.Fixed kpi_h; Layout.Ratio charts_ratio; Layout.Flex 1 ]
    with
    | [ a; b; c ] -> (a, b, c)
    | _ -> (Rect.empty, rect, Rect.empty)
  in
  draw_kpi_strip ~grid ~cache ~rect:kpi_rect ~theme ~bp ~lang ~model
    ~rt spend_rows;
  let cache_rect, dual_rect =
    if Layout.equal_breakpoint bp Layout.Wide then
      match
        Layout.split_h_bp bp charts_rect [ Layout.Ratio 0.48; Layout.Flex 1 ]
      with
      | [ l; r ] -> (l, r)
      | _ -> (charts_rect, Rect.empty)
    else if charts_rect.h >= 12 then
      match
        Layout.split_v_bp bp charts_rect [ Layout.Ratio 0.48; Layout.Flex 1 ]
      with
      | [ t; b ] -> (t, b)
      | _ -> (charts_rect, Rect.empty)
    else
      match
        Layout.split_h_bp bp charts_rect [ Layout.Ratio 0.50; Layout.Flex 1 ]
      with
      | [ l; r ] -> (l, r)
      | _ -> (charts_rect, Rect.empty)
  in
  draw_cache_hits ~model ~cache ~rt ~rect:cache_rect ~theme ~bp grid;
  draw_velocity ~model ~cache ~rt ~rect:dual_rect ~theme ~bp grid;
  draw_spend_table ~model ~cache ~rt ~spend_rows ~rect:bottom_rect ~theme ~bp
    grid
