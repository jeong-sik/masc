open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Schedules (1st-class tab — always reachable even when empty) --- *)

let render_schedules ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let bp = Ops_common.layout_bp model in
    let can_create =
      Rbac_policy.can_access_inline_action model.auth_session Nav.Schedule_form
    in
    let filtered_scheds = Work_store.filtered_schedules model.work in
    let n_scheds = List.length filtered_scheds in
    let sched_sel_opt =
      if n_scheds > 0 then
        Some (Int.max 0 (Int.min (n_scheds - 1) model.work.selected_index))
      else None
    in
    let sched_rect, detail_rect =
      if Model.is_zoomed_active model then
        (Rect.empty, rect)
      else if rect.w >= 96 then
        let ratio =
          Model.effective_split_ratio_for_width ~total_w:rect.w ~base:0.60 model
        in
        match
          Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ]
        with
        | [ l; r ] -> (l, r)
        | _ -> (rect, Rect.empty)
      else
        match
          Layout.split_v_bp bp rect [ Layout.Ratio 0.58; Layout.Flex 1 ]
        with
        | [ t; b ] -> (t, b)
        | _ -> (rect, Rect.empty)
    in
    let say = Ops_common.say model in
    let scope =
      Option.value model.work.schedule_query.keeper
        ~default:(say ~ko:"모든 대상" ~en:"All targets")
    in
    let view =
      if model.work.schedule_query.active_only then say ~ko:"예정 일정" ~en:"Upcoming schedules"
      else say ~ko:"예약 원장" ~en:"Schedule ledger"
    in
    let subtitle =
      match Observed.to_option model.work.schedule_page with
      | None -> None
      | Some page ->
          let count = Option.fold ~none:"—" ~some:string_of_int in
          let finished, failed =
            List.fold_left
              (fun (finished, failed) (row : Wire_work.schedule_row) ->
                let reaction =
                  Option.bind row.observation (fun observation ->
                    Option.bind observation.last_run (fun run -> run.reaction))
                in
                match reaction with
                | None -> finished, failed
                | Some r ->
                    (match r.stage with
                     | Wire_work.Reaction_matched_turn_finished | Wire_work.Reaction_matched_consumed_ack ->
                         if r.outcome = Some Wire_work.Turn_completed then finished + 1, failed
                         else if r.outcome = Some Wire_work.Turn_failed then finished, failed + 1
                         else finished, failed
                     | Wire_work.Reaction_conflicting_terminal_evidence
                     | Wire_work.Reaction_matched_terminal_cancelled
                     | Wire_work.Reaction_matched_turn_started
                     | Wire_work.Reaction_matched_stimulus
                     | Wire_work.Reaction_not_found
                     | Wire_work.Reaction_quarantined
                     | Wire_work.Reaction_read_error
                     | Wire_work.Reaction_missing_stimulus_id
                     | Wire_work.Reaction_invalid_stimulus_id
                     | Wire_work.Reaction_unrecognized_receipt -> finished, failed))
              (0, 0) page.rows
          in
          Some
            (Printf.sprintf "%s %s · %s %s · %s %s · %s %d/%d"
               (say ~ko:"활성" ~en:"Active") (count page.active)
               (say ~ko:"보존된 전달 성공" ~en:"Recorded deliveries") (count page.delivered)
               (say ~ko:"보존된 실패·취소·정리" ~en:"Failed/cancelled/cleared") (count page.dispatch_failed)
               (say ~ko:"이 페이지 최근 턴 완료/실패" ~en:"Page latest turns completed/failed")
               finished failed)
    in
    let freshness_badge =
      if Observed.is_stale model.work.schedule_page then
        Some { Card.glyph = None;
               text = say ~ko:"마지막 확인" ~en:"Last observed";
               tone = Some Theme.Status_attention }
      else None
    in
    let title =
      match Observed.to_option model.work.schedule_page with
      | Some { total = Some total; _ } ->
          Printf.sprintf "%s · %s (%d)" view scope total
      | Some { total = None; _ } | None -> view ^ " · " ^ scope
    in
    let schedule_badge status =
      let glyph, tone, label = Ops_common.schedule_status_badge status in
      let label =
        match status with
        | Wire_work.Sched_succeeded -> Say.make ~ko:"전달 성공" ~en:"Dispatch accepted"
        | Wire_work.Sched_failed -> Say.make ~ko:"전달 실패" ~en:"Dispatch failed"
        | Wire_work.Sched_running -> Say.make ~ko:"전달 중" ~en:"Dispatch running"
        | Wire_work.Sched_scheduled | Wire_work.Sched_due
        | Wire_work.Sched_cancelled | Wire_work.Sched_expired -> label
      in
      glyph, tone, label
    in
    let s_spec : Card.spec =
      {
        (Card.default_spec ~title) with
        badge = freshness_badge;
        subtitle;
        hotkey = Some
          (say ~ko:"[v] 예정/원장 · [w] Keeper · [/] 검색 · [PgUp/Dn] 페이지"
             ~en:"[v] Upcoming/Ledger · [w] Keeper · [/] Search · [PgUp/Dn] Page");
        focused = Model.pane_focused model 0;
      }
    in
    let s_inner = Card.draw ~cache grid ~rect:sched_rect ~theme s_spec in
    if not (Rect.is_empty s_inner) then begin
      if filtered_scheds = [] then
        Ops_common.draw_observed_empty grid ~rect:s_inner ~theme
          ~lang:model.lang model.work.schedule_page
          ~empty_msg:
            (if can_create then
               Say.make ~ko:"예약된 일정이 없습니다 · [n] 키로 새 일정 추가"
                 ~en:"No scheduled automations · Press [n] to create one"
             else Say.make ~ko:"예약된 일정이 없습니다" ~en:"No scheduled automations")
      else
        let cols : Table.column list =
          [
            {
              id = "st";
              header = Say.make ~ko:"상태" ~en:"Status";
              priority = 0;
              min_width = 9;
              max_width = Some 13;
              weight = 1;
              align = Table.Left;
            };
            {
              id = "target";
              header = Say.make ~ko:"키퍼/대상" ~en:"Keeper";
              priority = 0;
              min_width = 12;
              max_width = Some 20;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "due";
              header = Say.make ~ko:"예정 시각" ~en:"Due time";
              priority = 0;
              min_width = 16;
              max_width = Some 26;
              weight = 3;
              align = Table.Left;
            };
            {
              id = "rec";
              header = Say.make ~ko:"주기" ~en:"Recurrence";
              priority = 2;
              min_width = 10;
              max_width = Some 18;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "wake";
              header = Say.make ~ko:"최근 회차" ~en:"Latest run";
              priority = 1;
              min_width = 14;
              max_width = Some 26;
              weight = 3;
              align = Table.Left;
            };
            {
              id = "out";
              header = Say.make ~ko:"출력 요약" ~en:"Output Summary";
              priority = 3;
              min_width = 14;
              max_width = None;
              weight = 4;
              align = Table.Left;
            };
          ]
        in
        let rows =
          List.map
            (fun (sc : Wire_work.schedule_row) ->
              let sg, stok, slbl = schedule_badge sc.status in
              let target =
                match sc.payload_keeper_name, sc.payload_target with
                | Some keeper, _ -> keeper
                | None, Some target -> target
                | None, None -> sc.source
              in
              let due =
                Option.value sc.next_due_at_unix ~default:sc.due_at_unix
                |> Schedule_view_model.time ~tz_offset_sec:model.tz_offset_sec
              in
              let due_cell = Table.text_cell ~fg:(Color.of_rgb theme.text_primary) due in
              let wake_txt, wake_tok = Schedule_view_model.last_run_label ~lang:model.lang sc in
              let summary =
                match sc.payload_summary with
                | Some s -> s
                | None -> Glyph.to_utf8 Glyph.Missing_absent
              in
              {
                Table.id = sc.schedule_instance_id;
                cells =
                  [
                    ( "st"
                    , Table.Badge
                        {
                          glyph = Some sg;
                          text = Say.resolve model.lang slbl;
                          tone = stok;
                        } );
                    ("target", Table.text_cell target);
                    ("due", due_cell);
                    ( "rec"
                    , Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                        ~attrs:Attr.italic sc.recurrence_summary );
                    ( "wake"
                    , Table.Badge
                        { glyph = None; text = wake_txt; tone = wake_tok } );
                    ("out", Table.text_cell summary);
                  ];
              })
            filtered_scheds
        in
        ignore
          (Table.draw grid ~rect:s_inner ~theme ~caps:Ops_common.default_caps
             ~lang:model.lang ~scroll:model.work.schedules_scroll_offset
             ?selected:sched_sel_opt ~focused:(Model.pane_focused model 0)
             ~col_gap:(Layout.table_col_gap bp) ~columns:cols rows)
    end;
    if not (Rect.is_empty detail_rect) then begin
      let sel_sched = Work_store.schedule_detail_row ~history:(Model.is_zoomed_active model) model.work in
      let d_badge =
        match sel_sched with
        | Some sc ->
            let status =
              if Model.is_zoomed_active model then
                Option.bind (Work_store.schedule_history_for sc model.work) Observed.to_option
                |> Option.fold ~none:sc.status
                     ~some:(fun (history : Wire_work.schedule_history) -> history.request.status)
              else sc.status
            in
            let g, tok, lbl = schedule_badge status in
            Some
              {
                Card.glyph = Some g;
                text = Say.resolve model.lang lbl;
                tone = Some tok;
              }
        | None -> None
      in
      let d_spec : Card.spec =
        {
          (Card.default_spec
             ~title:
               (if Model.is_zoomed_active model then say ~ko:"회차 원장" ~en:"Run ledger"
                else say ~ko:"일정 상세" ~en:"Schedule detail"))
          with
          badge = d_badge;
          hotkey = Some
            (if Model.is_zoomed_active model then say ~ko:"[Esc] 일정 목록" ~en:"[Esc] Schedules"
             else say ~ko:"[Enter] 회차 원장 · [n] 새 일정" ~en:"[Enter] Run ledger · [n] New");
          focused = Model.pane_focused model 1;
        }
      in
      let d_inner = Card.draw ~cache grid ~rect:detail_rect ~theme d_spec in
      if not (Rect.is_empty d_inner) then (
        let content = Card.pad_inner ~pad_x:(Ops_common.pad_x_for ~model d_inner) d_inner in
        let bg = Color.of_rgb theme.surface_1 in
        match sel_sched with
        | None ->
            Ops_common.draw_observed_empty grid ~rect:content ~theme
              ~lang:model.lang model.work.schedule_page
              ~empty_msg:
                (if can_create then
                   Say.make ~ko:"일정을 선택하거나 [n]으로 추가"
                     ~en:"Select a schedule or press [n] to create one"
                 else Say.make ~ko:"일정을 선택하세요" ~en:"Select a schedule")
        | Some row ->
            let lines =
              Schedule_view_model.lines ~lang:model.lang ~tz_offset_sec:model.tz_offset_sec
                ~width:content.w ~show_history:(Model.is_zoomed_active model) row model.work
            in
            let offset = min model.work.detail_scroll_offset (max 0 (List.length lines - content.h)) in
            List.drop offset lines
            |> List.take content.h
            |> List.iteri (fun index (tone, text) ->
              let style =
                match tone with
                | Schedule_view_model.Normal -> Style.make ~fg:(Color.of_rgb theme.text_primary) ~bg ()
                | Schedule_view_model.Muted -> Typography.whisper ~bg theme
                | Schedule_view_model.Heading -> Typography.anchor ~bg theme
                | Schedule_view_model.Failure -> Typography.status ~bg theme Theme.Status_critical
              in
              ignore (Ops_common.put_line ~clip:content grid ~x:content.x ~y:(content.y + index)
                         ~max_w:content.w ~style text)))
    end
