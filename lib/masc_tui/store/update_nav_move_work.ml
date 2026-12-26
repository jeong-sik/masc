open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let move_selection ?has_linked_card ~pane_index ~viewport_rows ~delta (m : Model.t) =
  Work_store.move_selection ?has_linked_card ~pane_index ~viewport_rows
    ~max_detail_scroll:(lazy (Work_scroll_limits.work_detail_max_scroll m))
    ~delta m.work

let move_inbox ~delta ~pane_index ~viewport_rows ~zoomed_work (m : Model.t) =
  if pane_index = 1 || zoomed_work then
    ({ m with work = move_selection ~pane_index:1 ~viewport_rows ~delta m }, [])
  else if
    not (Work_store.equal_inbox_subview m.work.inbox_subview Work_store.Inbox_queue)
  then
    ({ m with work = move_selection ~pane_index:0 ~viewport_rows ~delta m }, [])
  else if
    Attention.filtered_items ~query:m.work.filter_query m.attention
    <> []
  then
    let attention =
      Attention.move_triage ~query:m.work.filter_query ~viewport_rows ~delta m.attention
    in
    let work0 = Work_store.reset_detail_scroll m.work in
    let work =
      match Attention.current_filtered_item ~query:m.work.filter_query attention
      with
      | Some { payload = Attention.Payload_ask ask; _ } ->
          let asks = Work_store.open_asks work0 in
          let rec find i = function
            | [] -> None
            | (a : Wire_approvals.ask_row) :: rest ->
                if String.equal a.ask_id ask.ask_id then
                  Some i
                else find (i + 1) rest
          in
          (match find 0 asks with
          | Some idx -> { work0 with selected_index = idx }
          | None -> work0)
      | Some
          {
            payload =
              ( Attention.Payload_tool_approval _
              | Attention.Payload_gate _
              | Attention.Payload_goal_confirmation _ );
            _;
          }
      | None ->
          work0
    in
    ({ m with attention; work }, [])
  else if
    Attention.is_empty m.attention
    && (m.work.recent_decisions_24h <> []
        || match Observed.to_option m.work.gate_snapshot with
           | Some gs -> gs.recent_resolved <> []
           | None -> false)
  then
    ({ m with work = move_selection ~pane_index:1 ~viewport_rows ~delta m }, [])
  else
    ({ m with work = move_selection ~pane_index:0 ~viewport_rows ~delta m }, [])

(* The raw JSON takes the place of the detail beside a list. *)
let scroll_detail_json ~delta ~detail_rect (m : Model.t) subject =
  let bp = Surface_frame.ui_bp m in
  let detail : Rect.t = detail_rect ~bp (Surface_frame.ui_body_rect m) m in
  Nav_scroll.json_card ~delta m
    ~max_scroll:
      (Option.fold subject ~none:0
         ~some:(Work_scroll_limits.raw_json_max_scroll ~bp detail))

let move_dive ~delta (m : Model.t) : Work_dive_panes.pane -> Model.t * Cmd.t list =
  let moved work = ({ m with work }, []) in
  function
  | Goal_tasks goal ->
      let rows = (Work_scroll_limits.goal_dive_layout m goal).tasks.task_rows in
      moved
        (Work_store.move_goal_dive_task ~goal_id:goal.id ~viewport_rows:rows.h
           ~delta m.work)
  | Goal_verifications goal ->
      let rows =
        (Work_scroll_limits.goal_dive_layout m goal).verifications.verification_rows
      in
      moved
        (Work_store.move_goal_dive_verif ~goal_id:goal.id ~viewport_rows:rows.h
           ~delta m.work)
  | Task_description task ->
      moved
        (Work_store.scroll_task_dive_desc ~delta m.work
           ~max_scroll:(Work_scroll_limits.task_dive_description_max_scroll m task))
  | Task_verification (task, _) ->
      moved
        (Work_store.scroll_task_dive_verif ~delta m.work
           ~max_scroll:(Work_scroll_limits.task_dive_verification_max_scroll m task))
  | Verification_card request ->
      Nav_scroll.inspector ~delta m
        ~max_scroll:(Work_scroll_limits.verification_dive_max_scroll m request)
  | Raw_json subject ->
      Nav_scroll.json_card ~delta m
        ~max_scroll:(Work_scroll_limits.raw_json_dive_max_scroll m subject)

let move_focused_dive ~delta m =
  Option.fold (Pane_layout.focused_dive_pane m) ~none:(m, [])
    ~some:(move_dive ~delta m)

let move_tasks ~delta ~pane_index ~viewport_rows (m : Model.t) =
  if Pane_layout.is_work_task_zoomed m then move_focused_dive ~delta m
  else if m.infra.show_raw_json && pane_index = 1 then
    scroll_detail_json ~delta m
      ~detail_rect:(fun ~bp rect m -> (Work_panes.tasks ~bp rect m).detail)
      (Option.map
         (fun task -> Work_dive_panes.Task task)
         (Work_store.selected_task m.work))
  else
    let work = move_selection ~pane_index ~viewport_rows ~delta m in
    let nav =
      if pane_index = 0 && not (Int.equal work.selected_index m.work.selected_index)
      then { m.nav with json_scroll_offset = 0 }
      else m.nav
    in
    ({ m with work; nav }, [])

let move_schedules ~delta ~pane_index ~viewport_rows ~zoomed_work (m : Model.t)
    (dir : Keymap.move_dir) =
  let eff_pane = if zoomed_work then 1 else pane_index in
  let page =
    if eff_pane <> 0 then None
    else
      match dir with
      | Keymap.Page_up when m.work.selected_index <= 0 ->
          Work_store.step_schedule_page `Previous m.work
      | Keymap.Page_down
        when m.work.selected_index >= List.length (Work_store.filtered_schedules m.work) - 1 ->
          Work_store.step_schedule_page `Next m.work
      | Keymap.Page_up | Keymap.Page_down
      | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
      | Keymap.Home | Keymap.End -> None
  in
  match page with
  | Some work ->
      let next = { m with work } in
      (next, View_fetches.fetches_for_current_view next)
  | None ->
      ({ m with work = move_selection ~pane_index:eff_pane ~viewport_rows ~delta m }, [])

let move_pipeline ~delta ~pane_index ~viewport_rows (m : Model.t) =
  if Pane_layout.is_work_goal_zoomed m then move_focused_dive ~delta m
  else
    let has_linked_card = Pane_layout.work_pipeline_has_linked_card m in
    let is_detail =
      pane_index = 2
      || (pane_index = 1 && not has_linked_card)
    in
    if m.infra.show_raw_json && is_detail then
      scroll_detail_json ~delta m
        ~detail_rect:(fun ~bp rect m -> (Work_panes.goals ~bp rect m).detail)
        (Option.map
           (fun goal -> Work_dive_panes.Goal goal)
           (Work_store.selected_goal m.work))
    else
      let work = move_selection ~has_linked_card ~pane_index ~viewport_rows ~delta m in
      let nav =
        if pane_index = 0 && not (Int.equal work.selected_index m.work.selected_index)
        then { m.nav with json_scroll_offset = 0 }
        else m.nav
      in
      ({ m with work; nav }, [])

let settle ~viewport_rows (m : Model.t) =
  let pane_index = m.nav.pane_index in
  match m.work.active_tab with
  | Nav.Work_tasks -> fst (move_tasks ~delta:0 ~pane_index ~viewport_rows m)
  | Nav.Work_pipeline -> fst (move_pipeline ~delta:0 ~pane_index ~viewport_rows m)
  | Nav.Work_schedules | Nav.Work_inbox | Nav.Work_candle_scorecard | Nav.Work_harness ->
      let pane_index = if Model.is_zoomed_active m then 1 else pane_index in
      { m with work = move_selection ~pane_index ~viewport_rows ~delta:0 m }

let apply_move ~delta ~viewport_rows (m : Model.t) (dir : Keymap.move_dir) =
  let pane_index = m.nav.pane_index in
  let zoomed_work = Model.is_zoomed_active m in
  match m.work.active_tab with
  | Nav.Work_inbox ->
      move_inbox ~delta ~pane_index ~viewport_rows ~zoomed_work m
  | Nav.Work_tasks ->
      move_tasks ~delta ~pane_index ~viewport_rows m
  | Nav.Work_schedules ->
      move_schedules ~delta ~pane_index ~viewport_rows ~zoomed_work m dir
  | Nav.Work_pipeline ->
      move_pipeline ~delta ~pane_index ~viewport_rows m
  | Nav.Work_candle_scorecard ->
      ({ m with work = move_selection ~pane_index ~viewport_rows ~delta m }, [])
  | Nav.Work_harness ->
      let eff_pane = if zoomed_work then 1 else pane_index in
      ({ m with work = move_selection ~pane_index:eff_pane ~viewport_rows ~delta m }, [])
