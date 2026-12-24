open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let format_bucket_ts ~tz_offset_sec ~bucket_width ts_unix =
  let secs = int_of_float (Float.floor (ts_unix +. float_of_int tz_offset_sec)) in
  let day_secs = ((secs mod 86400) + 86400) mod 86400 in
  match bucket_width with
  | `Hour ->
      let hh = day_secs / 3600 in
      let mm = (day_secs mod 3600) / 60 in
      Printf.sprintf "%02d:%02d" hh mm
  | `Day ->
      (* Civil date from Unix days (Howard Hinnant's algorithm, pure integer math) *)
      let z = (secs - day_secs) / 86400 + 719468 in
      let era = (if z >= 0 then z else z - 146096) / 146097 in
      let doe = z - (era * 146097) in
      let yoe = (doe - (doe / 1460) + (doe / 36524) - (doe / 146096)) / 365 in
      let doy = doe - ((365 * yoe) + (yoe / 4) - (yoe / 100)) in
      let mp = ((5 * doy) + 2) / 153 in
      let d = doy - (((153 * mp) + 2) / 5) + 1 in
      let m = mp + (if mp < 10 then 3 else -9) in
      Printf.sprintf "%02d-%02d" m d

let failure_percent_text ~calls ~failures ~deferred =
  match Wire_tool_series.failure_percent ~calls ~failures ~deferred with
  | Some pct -> Printf.sprintf "%.1f%%" pct
  | None -> "—"

let draw ~table_focused ~grid ~cache ~observed_at
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp ~(model : Model.t)
    ~(summary : Wire_tool_series.summary) =
  let lang = model.lang in
  let rt = model.runtime in
  let series = summary.series in
  let buckets = series.buckets in
  let total_calls, total_fail, total_def, p50_opt, p95_opt =
    summary.total_calls, summary.total_failures, summary.total_deferred, summary.p50_ms, summary.p95_ms
  in
  let fail_pct = failure_percent_text ~calls:total_calls ~failures:total_fail ~deferred:total_def in
  let strip_rect, main_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let win_pills =
    List.map
      (fun w ->
        {
          H.label = Chart.Time_window.label (Tool_usage.chart_window w);
          active = Tool_usage.window rt.tool_usage = w;
          tone = Some Theme.Status_active;
          glyph = None;
        })
      [ Tool_usage.Last_24h; Last_7d; Last_14d ]
  in
  let p50_s =
    match p50_opt with
    | Some v -> Format_val.format_value Format_val.Milliseconds v
    | None -> "—"
  in
  let p95_s =
    match p95_opt with
    | Some v -> Format_val.format_value Format_val.Milliseconds v
    | None -> "—"
  in
  let totals_hint =
    Printf.sprintf "[w] · %d calls · %d fail (%s) · %d def · p50 %s · p95 %s"
      total_calls total_fail fail_pct total_def p50_s p95_s
  in
  ignore
    (H.draw_pills ~grid ~rect:strip_rect ~theme ~right_hint:totals_hint
       win_pills);
  let charts_h = if main_rect.h >= 22 then 9 else if main_rect.h >= 14 then 6 else 0 in
  let charts_rect, bottom_rect =
    if charts_h > 0 then
      match
        Layout.split_v_bp bp main_rect
          [ Layout.Fixed charts_h; Layout.Flex 1 ]
      with
      | [ a; b ] -> (a, b)
      | _ -> (Rect.empty, main_rect)
    else (Rect.empty, main_rect)
  in
  let chart_win = Tool_usage.chart_window (Tool_usage.window rt.tool_usage) in
  if not (Rect.is_empty charts_rect) then begin
    let calls_s = Tool_usage.samples Calls buckets in
    let p95_s_arr = Tool_usage.samples Latency_p95 buckets in
    let draw_curve_card ~rect:cr ~title ~unit ~gradient samples =
      let inner =
        Card.draw ~cache grid ~rect:cr ~theme (H.card_spec (Say.resolve lang title))
      in
      let content = H.pad_content ~bp inner in
      if not (Rect.is_empty content) then begin
        let cur, peak, avg = Chart.Series.stats ~observed_at samples in
        let spec : Chart.Spec.t =
          {
            title;
            hotkey_hint = None;
            kind =
              Chart.Spec.Time_series
                {
                  series =
                    {
                      label = title;
                      unit;
                      gradient;
                      samples;
                      current = cur;
                      peak;
                      avg;
                      delta_pct = None;
                    };
                  scale = Chart.Scale.Auto_ceil { floor = 0.0; nice_step = true };
                  window = chart_win;
                };
          }
        in
        ignore
          (Chart.draw grid ~rect:content ~theme ~caps:H.default_caps ~lang
             ~show_title:false spec)
      end
    in
    if charts_rect.w >= 90 then
      match
        Layout.split_h_bp bp charts_rect
          [ Layout.Flex 1; Layout.Flex 1; Layout.Flex 1 ]
      with
      | [ c1; c2; c3 ] ->
          draw_curve_card ~rect:c1
            ~title:(Say.make ~ko:"호출량" ~en:"Calls")
            ~unit:Format_val.Count ~gradient:Chart.Gradient.Cool_flow calls_s;
          draw_curve_card ~rect:c2
            ~title:(Say.make ~ko:"실패" ~en:"Failed")
            ~unit:Format_val.Count ~gradient:Chart.Gradient.Warm_flow
            (Tool_usage.samples Failures buckets);
          draw_curve_card ~rect:c3
            ~title:(Say.make ~ko:"지연 p95" ~en:"Latency p95")
            ~unit:Format_val.Milliseconds ~gradient:Chart.Gradient.Thermal
            p95_s_arr
      | _ -> ()
    else
      match Layout.split_h_bp bp charts_rect [ Layout.Flex 1; Layout.Flex 1 ] with
      | [ c1; c2 ] ->
          draw_curve_card ~rect:c1
            ~title:(Say.make ~ko:"호출량" ~en:"Calls")
            ~unit:Format_val.Count ~gradient:Chart.Gradient.Cool_flow calls_s;
          draw_curve_card ~rect:c2
            ~title:(Say.make ~ko:"지연 p95" ~en:"Latency p95")
            ~unit:Format_val.Milliseconds ~gradient:Chart.Gradient.Thermal
            p95_s_arr
      | _ -> ()
  end;
  let tbl_rect, err_rect =
    if bottom_rect.w >= 86 then
      let ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:bottom_rect.w ~base:0.62
          model
      in
      match
        Layout.split_h_bp bp bottom_rect [ Layout.Ratio ratio; Layout.Flex 1 ]
      with
      | [ l; r ] -> (l, r)
      | _ -> (bottom_rect, Rect.empty)
    else (bottom_rect, Rect.empty)
  in
  let tbl_inner =
    Card.draw ~cache grid ~rect:tbl_rect ~theme
      (H.card_spec ~focused:table_focused
         (Say.resolve lang
            (Say.make ~ko:"시간대별 도구 호출 버킷 (최신순)"
               ~en:"Bucket Breakdown (Newest First)")))
  in
  if not (Rect.is_empty tbl_inner) then begin
    let newest_first = List.rev buckets in
    let max_calls =
      List.fold_left
        (fun acc (b : Wire_tool_series.bucket) ->
          match b.activity with
          | Wire_tool_series.Series_idle -> acc
          | Wire_tool_series.Series_active { calls; _ } -> Int.max acc calls)
        1 newest_first
    in
    let bucket_hdr =
      match series.bucket_width with
      | `Hour -> Say.make ~ko:"시각" ~en:"HOUR"
      | `Day -> Say.make ~ko:"날짜" ~en:"DAY"
    in
    let columns : Table.column list =
      [
        {
          id = "ts";
          header = bucket_hdr;
          priority = 0;
          min_width = 6;
          max_width = Some 8;
          weight = 1;
          align = Table.Left;
        };
        {
          id = "calls";
          header = Say.literal "CALLS";
          priority = 0;
          min_width = 6;
          max_width = Some 8;
          weight = 1;
          align = Table.Right;
        };
        {
          id = "failed";
          header = Say.literal "FAILED";
          priority = 1;
          min_width = 6;
          max_width = Some 8;
          weight = 1;
          align = Table.Right;
        };
        {
          id = "fpct";
          header = Say.literal "FAIL%";
          priority = 1;
          min_width = 6;
          max_width = Some 8;
          weight = 1;
          align = Table.Right;
        };
        {
          id = "p95";
          header = Say.literal "P95";
          priority = 1;
          min_width = 7;
          max_width = Some 10;
          weight = 1;
          align = Table.Right;
        };
        {
          id = "load";
          header = Say.literal "LOAD";
          priority = 2;
          min_width = 10;
          max_width = Some 18;
          weight = 2;
          align = Table.Left;
        };
      ]
    in
    let rows =
      List.mapi
        (fun idx (b : Wire_tool_series.bucket) ->
          let ts_s =
            format_bucket_ts ~tz_offset_sec:model.tz_offset_sec
              ~bucket_width:series.bucket_width b.start_unix
          in
          let c, f, p95_s, fp_s, fp_fg, ratio =
            match b.activity with
            | Wire_tool_series.Series_idle ->
                ("0", "0", "—", "—", Some (Color.of_rgb theme.text_muted), 0.0)
            | Wire_tool_series.Series_active { calls; failures; p95_ms; deferred } ->
                let fg =
                  if failures > 0 then Some (Color.of_rgb theme.status_attention)
                  else Some (Color.of_rgb theme.text_muted)
                in
                ( Int.to_string calls
                , Int.to_string failures
                , Format_val.format_value Format_val.Milliseconds p95_ms
                , failure_percent_text ~calls ~failures ~deferred
                , fg
                , float_of_int calls /. float_of_int max_calls )
          in
          {
            Table.id = Int.to_string idx;
            cells =
              [
                ("ts", Table.text_cell ~fg:(Color.of_rgb theme.text_secondary) ts_s);
                ("calls", Table.text_cell c);
                ("failed", Table.text_cell ?fg:fp_fg f);
                ("fpct", Table.text_cell ?fg:fp_fg fp_s);
                ("p95", Table.text_cell p95_s);
                ( "load"
                , Table.Gauge
                    { ratio; gradient = Chart.Gradient.Cool_flow; label = None } );
              ];
          })
        newest_first
    in
    ignore
      (Table.draw grid ~rect:tbl_inner ~theme ~caps:H.default_caps ~lang
         ~focused:table_focused ~col_gap:(Layout.table_col_gap bp)
         ~scroll:rt.scroll_offset ~columns rows)
  end;
  if not (Rect.is_empty err_rect) then begin
    let err_inner =
      Card.draw ~cache grid ~rect:err_rect ~theme
        (H.card_spec
           (Say.resolve lang
              (Say.make ~ko:"실패 원인" ~en:"Failure Classes")))
    in
    let ec = H.pad_content ~bp err_inner in
    if not (Rect.is_empty ec) then begin
      let breakdown = Tool_failure_display.of_series summary in
      let y = ref ec.y and bot = Rect.bottom ec in
      if !y + 2 <= bot then begin
        let bar_r = Rect.make ~x:ec.x ~y:!y ~w:ec.w ~h:2 in
        let spec =
          Tool_failure_display.chart
            ~title:(Say.make ~ko:"실패 원인" ~en:"Failure Classes") breakdown
        in
        ignore
          (Chart.draw grid ~rect:bar_r ~theme ~caps:H.default_caps ~lang
             ~show_title:false spec);
        y := !y + 3
      end;
      let items = Tool_failure_display.rows ~compact:false breakdown in
      List.iter
        (fun (lbl, cnt, tone) ->
          if !y < bot then begin
            H.put_kv ~grid ~clip:ec ~x:ec.x ~y:!y ~max_w:ec.w ~theme
              ~key_w:22 ~key:lbl ~value_style:(H.status_style ~theme tone)
              (Int.to_string cnt);
            incr y
          end)
        items
    end
  end
