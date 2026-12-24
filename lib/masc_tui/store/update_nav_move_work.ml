open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let move_inbox ~delta ~pane_index ~viewport_rows ~zoomed_work (m : Model.t) =
  if pane_index = 1 || zoomed_work then
    let max_detail_scroll = Work_scroll_limits.work_detail_max_scroll m in
    ( {
        m with
        work =
          Work_store.move_selection ~pane_index:1
            ~viewport_rows ~max_detail_scroll ~delta
            m.work;
      }
    , [] )
  else if
    not (Work_store.equal_inbox_subview m.work.inbox_subview Work_store.Inbox_queue)
  then
    ( {
        m with
        work = Work_store.move_selection ~pane_index:0 ~viewport_rows ~delta m.work;
      }
    , [] )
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
    let max_detail_scroll = Work_scroll_limits.work_detail_max_scroll m in
    ( {
        m with
        work =
          Work_store.move_selection ~pane_index:1
            ~viewport_rows ~max_detail_scroll ~delta
            m.work;
      }
    , [] )
  else
    ( {
        m with
        work = Work_store.move_selection ~pane_index:0 ~viewport_rows ~delta m.work;
      }
    , [] )

let move_task_dive ~delta ~pane_index (m : Model.t) =
  if Option.equal Int.equal (Pane_layout.dive_work_json_pane_index m) (Some pane_index)
  then
    let max_scroll =
      match Work_store.selected_task m.work with
      | None -> 0
      | Some tk ->
          let bp = Surface_frame.ui_bp m in
          let _, jr =
            Detail_text.split_dive_with_json_store ~bp ~model:m
              ~show_raw_json:true (Surface_frame.ui_body_rect m)
          in
          if Rect.is_empty jr then 0
          else
            Update_nav_scroll_limits.json_card_max_scroll ~bp ~max_depth:4 jr
              (Work_dive_content.json_of_task_store tk)
    in
    Nav_scroll.json_card ~max_scroll ~delta m
  else
    match Work_store.selected_task m.work with
    | None -> (m, [])
    | Some tk ->
        let desc_max, verif_max = Work_scroll_limits.task_dive_scroll_bounds m tk in
        let has_verif = Option.is_some (Work_store.verification_for_task ~task:tk m.work) in
        let two_main = Pane_layout.task_dive_has_two_main_panes m tk.id in
        let scroll_verif =
          has_verif
          && ((two_main && pane_index = 1)
             || ((not two_main) && pane_index = 0))
        in
        let work =
          if scroll_verif then
            Work_store.scroll_task_dive_verif ~max_scroll:verif_max ~delta m.work
          else
            Work_store.scroll_task_dive_desc ~max_scroll:desc_max ~delta m.work
        in
        ({ m with work }, [])

let scroll_task_json ~delta (m : Model.t) =
  let max_scroll =
    match Work_store.selected_task m.work with
    | None -> 0
    | Some tk ->
        let bp = Surface_frame.ui_bp m in
        let br = Surface_frame.ui_body_rect m in
        let _, body_r = Rect.split_v br ~top_h:1 in
        let detail_r =
          if body_r.w >= 96 then
            let ratio =
              Sidebar_layout.effective_split_ratio_for_width ~total_w:body_r.w ~base:0.54 m
            in
            match
              Masc_tui_ui.Layout.split_h_bp bp body_r
                [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; r ] -> r
            | _ -> Rect.empty
          else
            match
              Masc_tui_ui.Layout.split_v_bp bp body_r
                [ Masc_tui_ui.Layout.Ratio 0.52; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; b ] -> b
            | _ -> Rect.empty
        in
        if Rect.is_empty detail_r then 0
        else
          Update_nav_scroll_limits.json_card_max_scroll ~bp ~max_depth:4 detail_r
            (Work_dive_content.json_of_task_store tk)
  in
  Nav_scroll.json_card ~max_scroll ~delta m

let move_tasks ~delta ~pane_index ~viewport_rows (m : Model.t) =
  if Pane_layout.is_work_task_zoomed m then move_task_dive ~delta ~pane_index m
  else if m.infra.show_raw_json && pane_index = 1 then
    scroll_task_json ~delta m
  else
    let max_detail_scroll =
      if pane_index = 1 then Some (Work_scroll_limits.work_detail_max_scroll m)
      else None
    in
    let work =
      Work_store.move_selection ~pane_index ~viewport_rows ?max_detail_scroll ~delta m.work
    in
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
      let max_detail_scroll =
        if eff_pane = 1 then Some (Work_scroll_limits.work_detail_max_scroll m) else None
      in
      let work =
        Work_store.move_selection ~pane_index:eff_pane
          ~viewport_rows ?max_detail_scroll ~delta m.work
      in
      ({ m with work }, [])

let move_goal_dive ~delta ~pane_index ~viewport_rows (m : Model.t) =
  if Option.equal Int.equal (Pane_layout.dive_work_json_pane_index m) (Some pane_index)
  then
    let max_scroll =
      match Work_store.selected_goal m.work with
      | None -> 0
      | Some g ->
          let bp = Surface_frame.ui_bp m in
          let _, jr =
            Detail_text.split_dive_with_json_store ~bp ~model:m
              ~show_raw_json:true (Surface_frame.ui_body_rect m)
          in
          if Rect.is_empty jr then 0
          else
            Update_nav_scroll_limits.json_card_max_scroll ~bp ~max_depth:4 jr
              (Work_dive_content.json_of_goal_store g)
    in
    Nav_scroll.json_card ~max_scroll ~delta m
  else
    match Work_store.selected_goal m.work with
    | None -> (m, [])
    | Some g ->
        let work =
          if pane_index = 1 then
            Work_store.move_goal_dive_verif ~goal_id:g.id ~viewport_rows ~delta m.work
          else
            Work_store.move_goal_dive_task ~goal_id:g.id ~viewport_rows ~delta m.work
        in
        ({ m with work }, [])

let scroll_goal_json ~delta (m : Model.t) =
  let max_scroll =
    match Work_store.selected_goal m.work with
    | None -> 0
    | Some g ->
        let bp = Surface_frame.ui_bp m in
        let br = Surface_frame.ui_body_rect m in
        let right_r =
          if br.w >= 96 then
            let ratio =
              Sidebar_layout.effective_split_ratio_for_width ~total_w:br.w ~base:0.46 m
            in
            match
              Masc_tui_ui.Layout.split_h_bp bp br
                [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; r ] -> r
            | _ -> Rect.empty
          else
            let goals_n = List.length (Work_store.filtered_goals m.work) in
            let top_h =
              min
                (max 5 (br.h / 2))
                (Masc_tui_ui.Layout.adaptive_list_height
                   ~items:goals_n ~overhead:4 ~min_h:5
                   ~max_h:10 ())
            in
            match
              Masc_tui_ui.Layout.split_v_bp bp br
                [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
            with
            | [ _; b ] -> b
            | _ -> Rect.empty
        in
        if Rect.is_empty right_r then 0
        else
          Update_nav_scroll_limits.json_card_max_scroll ~bp ~max_depth:4
            right_r (Work_dive_content.json_of_goal_store g)
  in
  Nav_scroll.json_card ~max_scroll ~delta m

let move_pipeline ~delta ~pane_index ~viewport_rows (m : Model.t) =
  if Pane_layout.is_work_goal_zoomed m then move_goal_dive ~delta ~pane_index ~viewport_rows m
  else
    let has_linked_card = Pane_layout.work_pipeline_has_linked_card m in
    let is_detail =
      pane_index = 2
      || (pane_index = 1 && not has_linked_card)
    in
    if m.infra.show_raw_json && is_detail then
      scroll_goal_json ~delta m
    else
      let max_detail_scroll =
        if is_detail then Some (Work_scroll_limits.work_detail_max_scroll m)
        else None
      in
      let work =
        Work_store.move_selection ~pane_index
          ~has_linked_card ~viewport_rows
          ?max_detail_scroll ~delta m.work
      in
      let nav =
        if pane_index = 0 && not (Int.equal work.selected_index m.work.selected_index)
        then { m.nav with json_scroll_offset = 0 }
        else m.nav
      in
      ({ m with work; nav }, [])

let apply_move ~delta ~pane_index ~viewport_rows (m : Model.t) (dir : Keymap.move_dir) =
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
      let max_detail_scroll =
        if pane_index = 1 then Some (Work_scroll_limits.work_detail_max_scroll m)
        else None
      in
      ( {
          m with
          work =
            Work_store.move_selection ~pane_index
              ~viewport_rows ?max_detail_scroll
              ~delta m.work;
        }
      , [] )
  | Nav.Work_harness ->
      let eff_pane = if zoomed_work then 1 else pane_index in
      let is_detail = eff_pane = 1 in
      let max_detail_scroll =
        if is_detail then Some (Work_scroll_limits.work_detail_max_scroll m)
        else None
      in
      ( {
          m with
          work =
            Work_store.move_selection ~pane_index:eff_pane
              ~viewport_rows ?max_detail_scroll
              ~delta m.work;
        }
      , [] )
