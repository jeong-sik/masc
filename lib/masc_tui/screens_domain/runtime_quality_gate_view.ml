open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let render ~(model : Model.t) ~cache ~rect:(body_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let left_rect, right_rect =
    if Model.is_zoomed_active model then
      (Rect.empty, body_rect)
    else
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
          ~base:0.52 model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.50 bp body_rect
  in
  let left_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[j/k] 스크롤" ~en:"[j/k] Scroll"))
         (Say.resolve lang
            (Say.make ~ko:"도구 호출 품질 (Tool Quality)"
               ~en:"Tool Call Quality")))
  in
  let lc = H.pad_content ~bp left_inner in
  if not (Rect.is_empty lc) then begin
    match Observed.to_option rt.tool_quality with
    | None ->
        H.draw_observed_placeholder ~grid ~rect:lc ~theme ~lang
          rt.tool_quality
    | Some tq ->
        let plain s = (Detail_text.Line_plain, s) in
        let sec s = (Detail_text.Line_section, s) in
        let lines =
          [
            plain
              (Printf.sprintf
                 "Total=%d · OK=%d (%.1f%%) · Fail=%d · Deferred=%d · Unsettled=%d · Malformed=%d"
                 tq.total tq.success tq.success_rate tq.failure tq.deferred
                 tq.unsettled tq.malformed);
            plain
              (Printf.sprintf "Sample=%s · Updated=%s" tq.sampling_mode
                 tq.generated_at);
            plain "";
            sec
              (Say.resolve lang
                 (Say.make
                    ~ko:"상위 도구 (호출수 · 성공률 · 평균ms · 절단)"
                    ~en:"Top Tools (calls · ok% · avg_ms · trunc)"));
          ]
          @ List.map
              (fun (r : Wire_tool_quality.tool_quality_tool_row) ->
                plain
                  (Printf.sprintf "  %s %5d  %5.1f%%  %6.0fms  trunc=%d"
                     (Grapheme.pad_right ~width:28 r.name)
                     r.calls r.success_pct r.avg_ms
                     r.output_truncated_count))
              (List.take 20 tq.by_tool)
          @ (if tq.failure_categories = [] then []
             else
               plain ""
               :: sec
                    (Say.resolve lang
                       (Say.make ~ko:"실패 범주 (Failure Categories)"
                          ~en:"Failure Categories"))
               :: List.map
                    (fun (fc : Wire_tool_quality.tool_quality_failure_cat) ->
                      plain
                        (Printf.sprintf "  [%4d] %s" fc.count
                           (H.redact_secrets_in_text fc.category)))
                    (List.take 12 tq.failure_categories))
          @ (if tq.by_keeper = [] then []
             else
               plain ""
               :: sec
                    (Say.resolve lang
                       (Say.make ~ko:"Keeper별 성공률" ~en:"By Keeper"))
               :: List.map
                    (fun (rk : Wire_tool_quality.tool_quality_rate_row) ->
                      plain
                        (Printf.sprintf "  @%s %5d  %5.1f%%"
                           (Grapheme.pad_right ~width:22 rk.name)
                           rk.calls rk.success_pct))
                    (List.take 10 tq.by_keeper))
          @ (if tq.by_runtime = [] then []
             else
               plain ""
               :: sec
                    (Say.resolve lang
                       (Say.make ~ko:"런타임별 성공률" ~en:"By Runtime"))
               :: List.map
                    (fun (rr : Wire_tool_quality.tool_quality_rate_row) ->
                      plain
                        (Printf.sprintf "  %s %5d  %5.1f%%"
                           (Grapheme.pad_right ~width:23 rr.name)
                           rr.calls rr.success_pct))
                    (List.take 10 tq.by_runtime))
        in
        let skip =
          Int.max 0
            (Int.min (Int.max 0 (List.length lines - lc.h)) rt.scroll_offset)
        in
        let bg = Color.of_rgb theme.surface_1 in
        let st_primary = Typography.primary ~bg theme in
        List.iteri
          (fun idx (tone, line) ->
            if idx >= skip && idx - skip < lc.h then
              let py = lc.y + idx - skip in
              match tone with
              | Detail_text.Line_section ->
                  Card.draw_hairline ~pad_x:0 ~bg ~label:line grid ~rect:lc
                    ~y:py ~theme
              | Detail_text.Line_accent ->
                  ignore
                    (Cell_grid.put_text ~clip:lc grid ~x:lc.x ~y:py
                       ~style:(Typography.accent ~bg theme)
                       (Grapheme.truncate_to_width ~max_width:lc.w line))
              | Detail_text.Line_plain
              | Detail_text.Line_selected
              | Detail_text.Line_ok
              | Detail_text.Line_warn
              | Detail_text.Line_error ->
                  ignore
                    (Cell_grid.put_text ~clip:lc grid ~x:lc.x ~y:py
                       ~style:st_primary
                       (Grapheme.truncate_to_width ~max_width:lc.w line)))
          lines
  end;
  let sel_keeper = Model.tools_surface_keeper model in
  let right_sub =
    match sel_keeper with Some k -> Some ("@" ^ k) | None -> None
  in
  let right_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ?subtitle:right_sub
         ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[j/k] 스크롤" ~en:"[j/k] Scroll"))
         (Say.resolve lang
            (Say.make ~ko:"게이트 거절 · Keeper 대기 인벤토리"
               ~en:"Gate Rejections · Keeper Waiting")))
  in
  let rc = H.pad_content ~bp right_inner in
  if not (Rect.is_empty rc) then begin
    let plain s = (Detail_text.Line_plain, s) in
    let sec s = (Detail_text.Line_section, s) in
    let gate_lines =
      match rt.gate_tool_events with
      | Observed.Loading _ ->
          [
            plain
              (Say.resolve lang
                 (Say.make ~ko:"게이트 도구 이벤트 불러오는 중…"
                    ~en:"Loading gate tool events…"));
          ]
      | Observed.Failed { reason; _ } ->
          [
            plain
              (Say.resolve lang
                 (Say.make ~ko:"게이트 도구 이벤트 오류: "
                    ~en:"Gate tool events error: ")
              ^ H.redact_secrets_in_text reason);
          ]
      | Observed.Absent ->
          [
            plain
              (Say.resolve lang
                 (Say.make ~ko:"게이트 도구 이벤트 엔드포인트 없음 (404)"
                    ~en:"Gate tool events endpoint absent (404)"));
          ]
      | Observed.Unreported ->
          [
            plain
              (Say.resolve lang
                 (Say.make ~ko:"게이트 도구 이벤트: 미보고"
                    ~en:"Gate tool events: unreported"));
          ]
      | Observed.Value { data = ev; _ } ->
          let q_line =
            match ev.queue with
            | Wire_gate.Gate_queue_ready qs ->
                let fmt_opt = function
                  | Some v -> Printf.sprintf "%.1fs" v
                  | None -> "—"
                in
                Printf.sprintf
                  "Queue depth=%d · p50=%s · p95=%s · oldest=%s (win=%dm)"
                  qs.depth (fmt_opt qs.p50_wait_sec)
                  (fmt_opt qs.p95_wait_sec)
                  (fmt_opt qs.oldest_pending_sec) ev.window_minutes
            | Wire_gate.Gate_queue_unavailable err ->
                "Queue unavailable: " ^ H.redact_secrets_in_text err
          in
          plain q_line
          :: (if ev.tool_rejections = [] then
                [
                  plain
                    (Say.resolve lang
                       (Say.make ~ko:"  최근 거절된 도구 호출 없음"
                          ~en:"  No recent tool rejections"));
                ]
              else
                sec
                  (Say.resolve lang
                     (Say.make ~ko:"도구 거절 상위"
                        ~en:"Top Tool Rejections"))
                :: List.map
                     (fun (r : Wire_gate.gate_tool_rejection_row) ->
                       plain
                         (Printf.sprintf "  [%3d] %s · %s" r.count r.tool
                            (H.redact_secrets_in_text r.reason)))
                     (List.take 12 ev.tool_rejections))
    in
    let wait_lines =
      match sel_keeper with
      | None -> []
      | Some keeper -> (
          plain ""
          :: sec
               (Say.resolve lang
                  (Say.make
                     ~ko:("대기 인벤토리 (@" ^ keeper ^ ")")
                     ~en:("Waiting Inventory (@" ^ keeper ^ ")")))
          ::
          match rt.keeper_waiting_inventory with
          | Observed.Value { data = k, inv; _ }
            when String.equal k keeper ->
              let hdr =
                let oldest_s =
                  match inv.oldest_age_seconds with
                  | Some s -> Printf.sprintf "%.0fs" s
                  | None -> "—"
                in
                plain
                  (Printf.sprintf
                     "  rows=%d/%d · waiting_keepers=%d · oldest=%s"
                     inv.row_count inv.total_row_count
                     inv.waiting_keeper_count oldest_s)
              in
              if inv.rows = [] then
                [
                  hdr;
                  plain
                    (Say.resolve lang
                       (Say.make ~ko:"  처리 대기 항목 없음 (대기 중)"
                          ~en:"  No waiting items (idle)"));
                ]
              else
                hdr
                :: List.map
                     (fun (w : Wire_keeper_waiting.keeper_waiting_row) ->
                       plain
                         (Printf.sprintf "  [%s] %s — %s (%s)" w.source
                            w.waiting_on
                            (H.redact_secrets_in_text w.what)
                            (H.redact_secrets_in_text w.next_action)))
                     (List.take 20 inv.rows)
          | Observed.Loading _ ->
              [
                plain
                  (Say.resolve lang
                     (Say.make ~ko:"  대기 인벤토리 불러오는 중…"
                        ~en:"  Loading waiting inventory…"));
              ]
          | Observed.Failed { reason; _ } ->
              [
                plain
                  (Say.resolve lang
                     (Say.make ~ko:"  대기 인벤토리 오류: "
                        ~en:"  Waiting inventory error: ")
                  ^ H.redact_secrets_in_text reason);
              ]
          | Observed.Absent
            when Runtime_tools_store.is_keeper_waiting_inventory_absent ~keeper rt
            ->
              [
                plain
                  (Say.resolve lang
                     (Say.make ~ko:"  대기 인벤토리 미지원 (404)"
                        ~en:"  Waiting inventory absent (404)"));
              ]
          | Observed.Absent | Observed.Value _ | Observed.Unreported ->
              [
                plain
                  (Say.resolve lang
                     (Say.make ~ko:"  대기 인벤토리 미보고"
                        ~en:"  Waiting inventory unreported"));
              ])
    in
    let all_lines = gate_lines @ wait_lines in
    let skip =
      Int.max 0
        (Int.min (Int.max 0 (List.length all_lines - rc.h))
           rt.detail_scroll_offset)
    in
    let bg = Color.of_rgb theme.surface_1 in
    let st_primary = Typography.primary ~bg theme in
    List.iteri
      (fun idx (tone, line) ->
        if idx >= skip && idx - skip < rc.h then
          let py = rc.y + idx - skip in
          match tone with
          | Detail_text.Line_section ->
              Card.draw_hairline ~pad_x:0 ~bg ~label:line grid ~rect:rc
                ~y:py ~theme
          | Detail_text.Line_accent ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:(Typography.accent ~bg theme)
                   (Grapheme.truncate_to_width ~max_width:rc.w line))
          | Detail_text.Line_plain
          | Detail_text.Line_selected
          | Detail_text.Line_ok
          | Detail_text.Line_warn
          | Detail_text.Line_error ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:st_primary
                   (Grapheme.truncate_to_width ~max_width:rc.w line)))
      all_lines
  end
