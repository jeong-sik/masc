open Masc_tui_core
open Masc_tui_protocol

(* What a table without a selected row hides below its last visible one. *)
let rows_past_table ~bp ~inner ~columns count =
  let col_gap = Masc_tui_ui.Layout.table_col_gap bp in
  Int.max 0 (count - Masc_tui_ui.Table.data_rows ~col_gap ~rect:inner columns)

let goal_max_scroll ~bp ~theme rect (m : Model.t) =
  match Work_store.selected_goal m.work with
  | None -> 0
  | Some goal ->
      let panes = Work_panes.goals ~bp rect m in
      Goal_detail_layout.of_goal ~bp
        ~warn_links:(Rect.is_empty panes.linked)
        ~linked:(Work_store.goal_linked_tasks ~goal_id:goal.id m.work)
        ~verifications:(Work_store.goal_linked_verifications ~goal_id:goal.id m.work)
        (Surface_frame.ui_card_inner panes.detail)
        m goal
      |> Goal_detail_layout.max_scroll ~theme ~lang:m.lang

let task_max_scroll ~bp ~theme rect (m : Model.t) =
  match Work_store.selected_task m.work with
  | None -> 0
  | Some task ->
      let { Work_panes.detail; _ } = Work_panes.tasks ~bp rect m in
      Task_detail_layout.of_task ~bp (Surface_frame.ui_card_inner detail) m.work task
      |> Task_detail_layout.max_scroll ~theme

let gate_rules_max_scroll ~bp rect (m : Model.t) =
  let _, detail = Work_panes.inbox_rules ~bp rect m in
  let inner = Surface_frame.ui_card_inner detail in
  if Rect.is_empty inner then 0
  else
    let rows shown count = if shown then count else 0 in
    let total =
      rows (Option.is_some (Work_store.selected_gate_rule m.work)) 6
      + 1
      + rows (Option.is_some (Work_store.hitl_status m.work)) 2
      + rows (Option.is_some (Observed.to_option m.work.tool_approval_modes)) 1
    in
    Int.max 0 (total - inner.h)

let past_decisions_max_scroll ~bp rect (m : Model.t) =
  let count =
    match m.work.recent_decisions_24h, m.work.gate_snapshot with
    | (_ :: _ as decisions), _ -> List.length decisions
    | [], Observed.Value { data; _ } -> List.length data.recent_resolved
    | [], ( Observed.Failed _ | Observed.Loading _ | Observed.Absent
          | Observed.Unreported ) ->
        0
  in
  let _, table = Work_panes.inbox_empty ~bp rect in
  rows_past_table ~bp
    ~inner:(Surface_frame.ui_card_inner table)
    ~columns:Work_table_columns.past_decisions count

let entry_max_scroll ~bp ~theme rect (m : Model.t) (entry : Attention.entry) =
  let _, detail = Work_panes.inbox_queue ~bp rect m in
  let r_inner = Surface_frame.ui_card_inner detail in
  let pad_x = Masc_tui_ui.Layout.card_pad_x_for_width bp r_inner.w in
  let content_full = Masc_tui_ui.Card.pad_inner ~pad_x r_inner in
  if Rect.is_empty content_full then 0
  else
    let band_h =
      if r_inner.h >= 7 then 2 + if r_inner.h >= 12 then 1 else 0 else 0
    in
    let avail_h = max 0 (r_inner.h - band_h) in
    let w = content_full.w in
    match entry.payload with
    | Attention.Payload_tool_approval ta ->
        let rem = max 0 (avail_h - 1) in
        let q_h = if rem < 2 then 0 else min 4 (max 1 (rem - 4)) in
        let q_max =
          if q_h >= 1 then
            Detail_text.markdown_max_scroll ~theme ~width:w ~height:q_h
              (Chat_tool_output.rewrite_masc_links_for_markdown
                 (Model.tool_approval_markdown ~lang:m.lang ta))
          else 0
        in
        let after_q = max 0 (rem - q_h) in
        let jt_max =
          if after_q > 2 then
            let jt_h = max 0 (after_q - 2) in
            let lines = Detail_text.approval_lines ~key:"args" ~width:w ta.args_preview in
            if jt_h <= 0 then 0 else max 0 (List.length lines - jt_h)
          else 0
        in
        max q_max jt_max
    | Attention.Payload_gate g ->
        let meta_rows =
          if Option.is_some (Work_store.retry_meta_for_id ~id:g.id m.work)
          then 1 else 0
        in
        let jt_h = max 0 (avail_h - 2 - meta_rows) in
        if jt_h <= 0 then 0
        else
          let lines = Detail_text.approval_lines ~key:"input" ~width:w g.input_json in
          max 0 (List.length lines - jt_h)
    | Attention.Payload_ask ask ->
        let ctx_md =
          match ask.context with
          | Some c when not (String.equal (String.trim c) "") ->
              c ^ "\n\n"
          | Some _ | None -> ""
        in
        let q_opt =
          match ask.questions with q :: _ -> Some q | [] -> None
        in
        let prompt_md =
          match q_opt with
          | Some q ->
              Printf.sprintf "%s**%s**\n\n%s" ctx_md q.header
                (Chat_tool_output.rewrite_masc_links_for_markdown
                   q.prompt)
          | None -> ctx_md
        in
        let after_meta = max 0 (avail_h - 1) in
        let keycap_h = if avail_h > 0 then 1 else 0 in
        let content_h = max 0 (after_meta - keycap_h) in
        let choices_h =
          match q_opt with
          | Some q ->
              let desired = List.length q.choices + 2 in
              min (max 3 (content_h / 2)) desired
          | None -> 0
        in
        let md_h =
          if content_h = 0 then 0
          else min content_h (max 1 (content_h - choices_h))
        in
        Detail_text.markdown_max_scroll ~theme ~width:w ~height:md_h prompt_md
    | Attention.Payload_goal_confirmation g ->
        let md_h = max 0 (avail_h - 2) in
        if md_h <= 0 then 0
        else
          Detail_text.markdown_max_scroll ~theme ~width:w ~height:md_h
            (Chat_tool_output.rewrite_masc_links_for_markdown
               (g.measure ^ "\n\n" ^ g.procedure))

let inbox_max_scroll ~bp ~theme rect (m : Model.t) =
  let _, body = Work_store.inbox_subview_rects rect in
  match m.work.inbox_subview with
  | Work_store.Inbox_history -> 0
  | Work_store.Inbox_rules -> gate_rules_max_scroll ~bp body m
  | Work_store.Inbox_queue -> (
      match
        Attention.current_filtered_item ~query:m.work.filter_query m.attention
      with
      | Some entry ->
          let _, queue = Work_store.inbox_queue_rects body m.work in
          entry_max_scroll ~bp ~theme queue m entry
      | None when Attention.is_empty m.attention ->
          past_decisions_max_scroll ~bp body m
      | None -> 0)

let harness_max_scroll ~bp rect (m : Model.t) =
  let _, detail = Work_panes.harness ~bp rect m in
  let content =
    Detail_text.ops_pad_content ~bp (Surface_frame.ui_card_inner detail)
  in
  if Rect.is_empty content then 0
  else
    let lines = Work_detail_lines.harness_verdict_detail_lines ~width:content.w m in
    Int.max 0 (List.length lines - content.h)

let schedule_max_scroll ~bp rect (m : Model.t) =
  let show_history = Model.is_zoomed_active m in
  match Work_store.schedule_detail_row ~history:show_history m.work with
  | None -> 0
  | Some row ->
      let _, detail = Work_panes.schedules ~bp rect m in
      let content =
        Detail_text.ops_pad_content ~bp (Surface_frame.ui_card_inner detail)
      in
      if Rect.is_empty content then 0
      else
        let lines =
          Schedule_view_model.lines ~lang:m.lang ~tz_offset_sec:m.tz_offset_sec
            ~width:content.w ~show_history row m.work
        in
        Int.max 0 (List.length lines - content.h)

let candle_events_max_scroll ~bp rect (m : Model.t) =
  match Observed.to_option m.work.candle_ledger with
  | None -> 0
  | Some ledger ->
      let { Work_panes.events; _ } = Work_panes.candle ~bp rect m in
      rows_past_table ~bp
        ~inner:(Surface_frame.ui_card_inner events)
        ~columns:Work_table_columns.candle_events
        (List.length ledger.recent_events)

let work_detail_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let rect = Surface_frame.ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  match m.work.active_tab with
  | Nav.Work_pipeline -> goal_max_scroll ~bp ~theme rect m
  | Nav.Work_tasks -> task_max_scroll ~bp ~theme rect m
  | Nav.Work_inbox -> inbox_max_scroll ~bp ~theme rect m
  | Nav.Work_harness -> harness_max_scroll ~bp rect m
  | Nav.Work_schedules -> schedule_max_scroll ~bp rect m
  | Nav.Work_candle_scorecard -> candle_events_max_scroll ~bp rect m

(* The inside of the card of what is open on the whole screen. *)
let dive_inner ~bp m =
  Masc_tui_ui.Card.inner_rect
    (fst (Work_dive_panes.cards ~bp (Surface_frame.ui_body_rect m) m))

let task_dive_layout (m : Model.t) task =
  let bp = Surface_frame.ui_bp m in
  Task_dive_layout.of_task ~bp (dive_inner ~bp m) m.work task

let goal_dive_layout (m : Model.t) goal =
  let bp = Surface_frame.ui_bp m in
  Goal_dive_layout.of_goal ~bp ~lang:m.lang (dive_inner ~bp m) m.work goal

let task_dive_description_max_scroll (m : Model.t) task =
  Task_dive_layout.description_max_scroll
    ~theme:(Theme.of_preset m.theme_preset)
    (task_dive_layout m task)

let task_dive_verification_max_scroll (m : Model.t) task =
  Task_dive_layout.verification_max_scroll ~lang:m.lang (task_dive_layout m task)

let verification_dive_max_scroll (m : Model.t) request =
  let bp = Surface_frame.ui_bp m in
  let layout =
    Verification_dive_layout.of_request ~bp (dive_inner ~bp m) m.work request
  in
  Verification_dive_layout.max_scroll layout
    ~lines:
      (List.length
         (Work_detail_lines.verification_dive_tab_lines
            ~width:(Verification_dive_layout.lines_rect layout).w m request))
    ~rejection_rows:(Work_dive_content.rejection_diff_row_count ~lang:m.lang request)

let raw_json_max_scroll ~bp card subject =
  Detail_text.rows_max_scroll
    (Detail_text.ops_pad_content ~bp (Masc_tui_ui.Card.inner_rect card))
    (Masc_tui_ui.Json_tree.line_count ~max_depth:Work_dive_content.raw_json_depth
       (Work_dive_panes.raw_json subject))

let raw_json_dive_max_scroll m subject =
  let bp = Surface_frame.ui_bp m in
  let _, card = Work_dive_panes.cards ~bp (Surface_frame.ui_body_rect m) m in
  raw_json_max_scroll ~bp card subject

let hidden_verif_toast_msg (m : Model.t) =
  let unavailable =
    Say.make ~ko:"검증 목록을 읽을 수 없습니다" ~en:"Verifications unavailable"
  in
  let no_rows = Work_store.filtered_verifications m.work = [] in
  match m.work.verification_failure, m.work.verifications with
  | Some _, _ | None, Observed.Failed _ -> unavailable
  | None, Observed.Loading _ ->
      Say.make ~ko:"검증 목록을 불러오는 중입니다" ~en:"Loading verifications"
  | None, Observed.Unreported ->
      Say.make ~ko:"아직 검증 목록을 읽지 않았습니다" ~en:"Verifications not yet observed"
  | None, Observed.Absent -> Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows"
  | None, (Observed.Value { data = { coverage; _ }; _ } as obs) ->
      let stale = Observed.is_stale obs in
      (match coverage.backlog_issue with
      | Some (Backlog_recovered _) ->
          Say.make ~ko:"복구한 검증 기록입니다 · 읽기 전용" ~en:"Recovered verification records · read-only"
      | Some (Backlog_unreadable _) -> unavailable
      | None ->
          if not no_rows then
            Say.make ~ko:"검증 목록을 보려면 창 높이를 늘려주세요"
              ~en:"Increase terminal height to view verifications"
          else if stale then
            Say.make ~ko:"마지막으로 읽은 검증 목록에 표시할 항목이 없습니다"
              ~en:"No rows in the last verification read"
          else if coverage.truncated
                  || Option.exists (fun count -> count > 0) coverage.awaiting_unresolved_total
                  || Option.exists (fun count -> count > 0) coverage.unreadable_total then
            Say.make ~ko:"검증 목록 일부를 확인하지 못했습니다" ~en:"Verification coverage is incomplete"
          else Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows")

let goal_dive_criteria_max_scroll (m : Model.t) goal =
  Goal_dive_layout.criteria_max_scroll
    ~theme:(Theme.of_preset m.theme_preset)
    (goal_dive_layout m goal)

let scroll_goal_dive_criteria ~delta (m : Model.t) goal =
  let detail_scroll_offset =
    Store_scroll.clamp_scroll
      ~max_scroll:(goal_dive_criteria_max_scroll m goal)
      (m.work.detail_scroll_offset + delta)
  in
  { m with work = { m.work with detail_scroll_offset } }
