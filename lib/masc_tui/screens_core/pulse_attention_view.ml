open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* ---------- Panel A: Collapsible Human Attention Queue (1-line green strip when 0) ---------- *)

(* The reads the queue's rows are built from, and the reads the one-line strip
   also draws its signals from. *)
let attention_strip_reads (m : Model.t) =
  let epoch = m.epoch and now = m.freshness.last_mono in
  Attention_reads.worse
    (Work_store.attention_queue_reads ~epoch ~now m.work)
    (Attention_reads.of_sources
       [
         Attention_reads.source ~epoch ~now m.work.schedules;
         Attention_reads.source ~epoch ~now m.runtime.lane_addon_asks;
         Attention_reads.source ~epoch ~now m.fleet.fleet_reading;
       ])

let attention_panel_height (m : Model.t) ~max_rows =
  let n = Attention.count m.attention in
  if n = 0 then 1 else Int.min max_rows (Int.max 4 (n + 2))

let render_attention_panel grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let n = Attention.count model.attention in
    if n = 0 then begin
      (* Sleek 1-line strip with Left_rail — honest about failed/degraded/loading/unreported *)
      let bg = Color.of_rgb theme.surface_1 in
      let whisper_st = Typography.whisper ~bg theme in
      let reads = attention_strip_reads model in
      let now_unix = model.freshness.last_wall_unix in
      let overdue_or_failed_scheds =
        List.fold_left
          (fun acc (sc : Wire_schedules.schedule_row) ->
            match sc.status with
            | Wire_schedules.Sched_cancelled | Wire_schedules.Sched_expired -> acc
            | Wire_schedules.Sched_failed | Wire_schedules.Sched_due -> acc + 1
            | Wire_schedules.Sched_scheduled | Wire_schedules.Sched_running
            | Wire_schedules.Sched_succeeded ->
                let wake_failed =
                  match sc.last_disposition with
                  | Wire_schedules.Wake_failed _ -> true
                  | Wire_schedules.Wake_succeeded | Wire_schedules.Wake_running
                  | Wire_schedules.Wake_never -> false
                in
                let due_ts =
                  Option.value sc.next_due_at_unix ~default:sc.due_at_unix
                in
                let overdue =
                  match sc.status with
                  | Wire_schedules.Sched_scheduled -> now_unix > 0.0 && due_ts < now_unix
                  | Wire_schedules.Sched_running | Wire_schedules.Sched_succeeded
                  | Wire_schedules.Sched_failed | Wire_schedules.Sched_due
                  | Wire_schedules.Sched_cancelled | Wire_schedules.Sched_expired -> false
                in
                if wake_failed || overdue then acc + 1 else acc)
          0 (Work_store.schedules_list model.work)
      in
      let open_addon_asks =
        match Observed.to_option model.runtime.lane_addon_asks with
        | None -> 0
        | Some xs ->
            List.fold_left
              (fun acc (a : Wire_lane_addons.lane_addon_ask_row) ->
                match a.resolution with
                | Wire_approvals.Ask_open -> acc + 1
                | Wire_approvals.Ask_answered _ | Wire_approvals.Ask_withdrawn _ -> acc)
              0 xs
      in
      let fleet_action_required =
        match Observed.to_option model.fleet.fleet_reading with
        | Some r -> r.operator_action_required
        | None -> false
      in
      (* What the reads say on their own, when nothing below outranks it. *)
      let reads_pill =
        match reads with
        | Attention_reads.Some_failed ->
          ( Theme.Status_critical
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 조회 실패"
                        (Glyph.to_utf8 Glyph.Live_failing))
                 ~en:(Printf.sprintf "%s Attention fetch failed"
                        (Glyph.to_utf8 Glyph.Live_failing))) )
        | Attention_reads.Some_loading ->
          ( Theme.Status_active
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 불러오는 중..."
                        (Glyph.to_utf8 Glyph.Transport_reconnecting))
                 ~en:(Printf.sprintf "%s Loading attention queue..."
                        (Glyph.to_utf8 Glyph.Transport_reconnecting))) )
        | Attention_reads.Some_unreported ->
          ( Theme.Status_historical
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 미관측"
                        (Glyph.to_utf8 Glyph.Missing_unreported))
                 ~en:(Printf.sprintf "%s Attention not yet loaded"
                        (Glyph.to_utf8 Glyph.Missing_unreported))) )
        | Attention_reads.(Some_stale | Some_rereading | Some_reread_failed) ->
          ( Theme.Status_attention
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 갱신 지연"
                        (Glyph.to_utf8 Glyph.Transport_stale))
                 ~en:(Printf.sprintf "%s Attention data stale"
                        (Glyph.to_utf8 Glyph.Transport_stale))) )
        | Attention_reads.Whole ->
          ( Theme.Status_ok
          , Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%s 확인 대기 없음 %s 0건"
                        (Glyph.to_utf8 Glyph.Live_healthy)
                        (Glyph.to_utf8 Glyph.Separator_dot))
                 ~en:(Printf.sprintf "%s All clear %s 0 pending"
                        (Glyph.to_utf8 Glyph.Live_healthy)
                        (Glyph.to_utf8 Glyph.Separator_dot))) )
      in
      let tone, pill_txt =
        match reads, model.fleet.fleet_degradation with
        | Attention_reads.Some_failed, (Some _ | None) -> reads_pill
        | ( Attention_reads.(
              ( Whole | Some_rereading | Some_stale | Some_reread_failed
              | Some_unreported | Some_loading ))
          , Some deg ) ->
            ( Theme.Status_attention
            , Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%s 플릿 저하: %s"
                          (Glyph.to_utf8 Glyph.Action_required) deg.reason)
                   ~en:(Printf.sprintf "%s Fleet degraded: %s"
                          (Glyph.to_utf8 Glyph.Action_required) deg.reason)) )
        | ( Attention_reads.(
              ( Whole | Some_rereading | Some_stale | Some_reread_failed
              | Some_unreported | Some_loading ))
          , None ) ->
            if open_addon_asks > 0 || overdue_or_failed_scheds > 0 then
              let parts =
                List.filter_map Fun.id
                  [
                    (if open_addon_asks > 0 then
                       Some
                         (Say.resolve lang
                            (Say.make
                               ~ko:(Printf.sprintf "Add-on 질문 %d건" open_addon_asks)
                               ~en:(Printf.sprintf "%d Add-on asks" open_addon_asks)))
                     else None);
                    (if overdue_or_failed_scheds > 0 then
                       Some
                         (Say.resolve lang
                            (Say.make
                               ~ko:(Printf.sprintf "예약 경고 %d건" overdue_or_failed_scheds)
                               ~en:(Printf.sprintf "%d schedule alerts" overdue_or_failed_scheds)))
                     else None);
                  ]
              in
              ( Theme.Status_attention
              , Printf.sprintf "%s %s"
                  (Glyph.to_utf8 Glyph.Action_required)
                  (String.concat Typography.sep_dot parts) )
            else if fleet_action_required then
              ( Theme.Status_attention
              , Say.resolve lang
                  (Say.make
                     ~ko:(Printf.sprintf "%s 운영자 확인 필요 (플릿 신호)"
                            (Glyph.to_utf8 Glyph.Action_required))
                     ~en:(Printf.sprintf "%s Operator attention required"
                            (Glyph.to_utf8 Glyph.Action_required))) )
            else reads_pill
      in
      let pill_st = Typography.status ~bg ~bold:true theme tone in
      Cell_grid.fill_rect ~clip:rect grid ~rect ~style:pill_st ();
      Card.draw_left_rail ~bg ~tone grid ~x:rect.x ~y:rect.y ~h:1 ~theme;
      let hint =
        Say.resolve lang (Say.make ~ko:"[2] 작업 수신함" ~en:"[2] Work Inbox")
      in
      let strip_pad = Layout.card_pad_x_for_width bp rect.w in
      let content =
        Rect.inset ~left:(Int.max 2 strip_pad) ~right:strip_pad rect
      in
      Render_util.put_left_right grid ~clip:content ~y:rect.y ~left_text:pill_txt
        ~left_style:pill_st ~right_text:hint ~right_style:whisper_st
    end
    else begin
      let title =
        Say.resolve lang
          (Say.make ~ko:"운영자 확인 필요" ~en:"Human Attention")
      in
      (* The count is of the rows that were read: "3" alone would read as all
         there is. The card's bottom line says which read is missing or
         behind, and the badge turns critical when a read failed. The words
         are not in the badge: there they would take the header's width from
         the key hints.

         A value that is being read again says nothing. A change behind the
         queue passes through that state until its read answers, and a read
         that does not answer fails at its deadline and is named then. A
         value left waiting on a read of an earlier epoch counts as aged, and
         so does one whose answer a second notice had already overtaken,
         until the read sent for that notice answers. *)
      let reads =
        Work_store.attention_queue_reads ~epoch:model.epoch
          ~now:model.freshness.last_mono model.work
      in
      let badge_tone =
        match Attention_reads.weight reads with
        | Attention_reads.Quiet | Attention_reads.Noted -> Theme.Status_attention
        | Attention_reads.Alarming -> Theme.Status_critical
      in
      let reads_note =
        match reads with
        | Attention_reads.(Whole | Some_rereading) -> None
        | Attention_reads.Some_stale ->
            Some (Say.make ~ko:"일부 갱신 지연" ~en:"some data stale")
        | Attention_reads.Some_unreported ->
            Some (Say.make ~ko:"일부 미관측" ~en:"some not yet loaded")
        | Attention_reads.Some_loading ->
            Some (Say.make ~ko:"일부 불러오는 중" ~en:"some still loading")
        | Attention_reads.Some_reread_failed ->
            Some
              (Say.make ~ko:"일부 갱신 실패 · 마지막으로 읽은 목록"
                 ~en:"some refreshes failed · showing the last read")
        | Attention_reads.Some_failed ->
            Some
              (Say.make ~ko:"일부 조회 실패 · 목록이 전부가 아닐 수 있음"
                 ~en:"some reads failed · the list may be incomplete")
      in
      let badge : Card.badge =
        {
          glyph = Some Glyph.Action_required;
          text =
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "%d건" n)
                 ~en:(Printf.sprintf "%d live" n));
          tone = Some badge_tone;
        }
      in
      let hotkey =
        Say.resolve lang
          (Say.make ~ko:"[J] 이동 · [Enter] 상세" ~en:"[J] Jump · [Enter] Dive")
      in
      let pane_focused =
        Pane_focus.body_has_focus model
        && Model.equal_pulse_pane (Model.active_pulse_pane model)
             Model.Pulse_attention
      in
      let inner =
        Card.draw ~cache grid ~rect ~theme
          {
            (Card.default_spec ~title) with
            badge = Some badge;
            hotkey = (if pane_focused then Some hotkey else None);
            footer_hint = Option.map (Say.resolve lang) reads_note;
            focused = pane_focused;
            elevated = true;
          }
      in
      if not (Rect.is_empty inner) then begin
        let pad_x = Layout.card_pad_x_for_width bp inner.w in
        let items = Array.of_list model.attention.items in
        let count = Array.length items in
        let sel =
          Attention.selected_index_in_filtered ~query:"" model.attention
        in
        let start, _ =
          Table.compute_viewport ~total_rows:count ~viewport_rows:inner.h
            ~scroll:0 ~selected:sel
        in
        let max_show = Int.min inner.h (Int.max 0 (count - start)) in
        for i = 0 to max_show - 1 do
          let idx = start + i in
          let e = items.(idx) in
          let py = inner.y + i in
          let row_r = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
          let is_row_selected = Option.equal Int.equal (Some idx) sel in
          let is_sel = pane_focused && is_row_selected in
          let rbg =
            Color.of_rgb
              (if is_sel then theme.selection_bg
               else if is_row_selected then theme.surface_2
               else theme.surface_2)
          in
          Cell_grid.fill_rect ~clip:inner grid ~rect:row_r
            ~style:(Typography.primary ~bg:rbg theme) ();
          if is_sel then
            Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
              ~style:(Typography.accent ~bg:rbg ~bold:true theme)
              Glyph.Left_rail
          else if is_row_selected then
            Cell_grid.put_glyph ~clip:row_r grid ~x:inner.x ~y:py
              ~style:
                (Style.make ~fg:(Color.of_rgb theme.border_inactive) ~bg:rbg ())
              Glyph.Left_rail;
          let attn_st =
            Typography.status ~bg:rbg ~bold:true theme Theme.Status_attention
          in
          let keeper_st =
            if is_sel then Typography.anchor ~bg:rbg theme
            else Typography.primary ~bg:rbg theme
          in
          let sum_st = Typography.structure ~bg:rbg theme in
          let hint_st = Typography.whisper ~bg:rbg theme in
          let tag = Say.resolve lang (Render_util.attention_kind_tag e.kind) in
          let keeper =
            match e.keeper with
            | Some k -> k
            | None -> (
                match Render_util.attention_kind_keeper e.kind with
                | Some k -> k
                | None -> e.title)
          in
          let action_hint =
            match e.kind with
            | Health.Held_tool_approval _ ->
                if Rbac.is_allowed model.auth_session Rbac.Admin_only then
                  "[Y/N]"
                else ""
            | Health.Pending_ask _ ->
                if Rbac.is_allowed model.auth_session Rbac.Admin_only then
                  Say.resolve lang (Say.make ~ko:"[Y] 답변" ~en:"[Y] Answer")
                else ""
            | Health.Goal_confirmation _ ->
                if Rbac.is_allowed model.auth_session Rbac.Admin_only then
                  Say.resolve lang (Say.make ~ko:"[Enter] 확인" ~en:"[Enter] Confirm")
                else ""
          in
          let ah_w = Grapheme.display_width action_hint in
          let right_edge = Rect.right inner - pad_x in
          let x = ref (inner.x + Int.max 2 pad_x) in
          let a0 =
            Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:attn_st
              (Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Action_required) tag)
          in
          x := !x + a0 + 2;
          let k_clipped = Grapheme.truncate_to_width ~max_width:18 keeper in
          let a1 =
            Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:keeper_st
              k_clipped
          in
          x := !x + a1 + 2;
          let right_x = right_edge - ah_w in
          let sum_w = Int.max 0 (right_x - !x - 2) in
          if sum_w > 3 then begin
            let sum_txt =
              if String.equal (String.trim e.summary) "" then e.title
              else e.summary
            in
            ignore
              (Cell_grid.put_text ~clip:row_r grid ~x:!x ~y:py ~style:sum_st
                 (Grapheme.truncate_to_width ~max_width:sum_w sum_txt))
          end;
          if right_x > !x then
            ignore
              (Cell_grid.put_text ~clip:row_r grid ~x:right_x ~y:py
                 ~style:hint_st action_hint)
        done
      end
    end
