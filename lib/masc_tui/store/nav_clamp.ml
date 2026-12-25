open Masc_tui_core

let clamp_for_pane (m : Model.t) =
  let pane_count = Pane_layout.focusable_pane_count m in
  let clamped_pane =
    if pane_count <= 1 then 0
    else Int.max 0 (Int.min (pane_count - 1) m.nav.pane_index)
  in
  let m =
    if Int.equal clamped_pane m.nav.pane_index then m
    else { m with nav = { m.nav with pane_index = clamped_pane } }
  in
  let viewport_rows = Surface_frame.estimated_viewport_rows m in
  let pane_index = m.nav.pane_index in
  match m.nav.overlay with
  | Some _ -> m
  | None -> (
      match Model.active_inspector m with
      | Some _ -> m
      | None -> (
          let zoomed = Model.is_zoomed_active m in
          match m.nav.workspace with
          | Nav.Work ->
              if Pane_layout.is_work_goal_zoomed m || Pane_layout.is_work_task_zoomed m then
                m
              else
              let eff_pane =
                if not zoomed then pane_index
                else
                  match m.work.active_tab with
                  | Nav.Work_pipeline when Pane_layout.work_pipeline_has_linked_card m ->
                      2
                  | Nav.Work_pipeline
                  | Nav.Work_tasks
                  | Nav.Work_schedules
                  | Nav.Work_inbox
                  | Nav.Work_candle_scorecard
                  | Nav.Work_harness ->
                      1
              in
              {
                m with
                work =
                  Work_store.move_selection ~pane_index:eff_pane
                    ~has_linked_card:(Pane_layout.work_pipeline_has_linked_card m)
                    ~viewport_rows
                    ~max_detail_scroll:(lazy (Work_scroll_limits.work_detail_max_scroll m))
                    ~delta:0 m.work;
              }
          | Nav.Runtime ->
              let rt = Model.sync_runtime_companies_if_needed m in
              let eff_pane = if zoomed then 1 else pane_index in
              {
                m with
                runtime =
                  Runtime_store.move_selection ~pane_index:eff_pane
                    ~viewport_rows
                    ~max_detail_scroll:
                      (lazy (Runtime_scroll_limits.runtime_pane_max_scroll ~pane_index:eff_pane m))
                    ~delta:0 rt;
              }
          | Nav.Knowledge ->
              let eff_pane = if zoomed then 1 else pane_index in
              let max_detail_scroll =
                lazy (Knowledge_scroll_limits.knowledge_detail_max_scroll m)
              in
              let knowledge =
                if
                  Nav.equal_knowledge_tab m.knowledge.active_tab
                    Nav.Knowledge_board
                  && eff_pane = 1
                  && m.knowledge.thread_view = Knowledge_state.Thread_comments
                then
                  {
                    m.knowledge with
                    thread_comment_scroll =
                      Store_scroll.clamp_scroll ~max_scroll:(Lazy.force max_detail_scroll)
                        m.knowledge.thread_comment_scroll;
                  }
                else
                  Knowledge_store.move_selection ~pane_index:eff_pane
                    ~viewport_rows ~max_detail_scroll ~delta:0 m.knowledge
              in
              { m with knowledge }
          | Nav.Infra ->
              let eff_pane =
                if not zoomed then pane_index
                else
                  match m.infra.active_tab with
                  | Nav.Infra_repos_changes
                    when Infra_store.repo_changes m.infra <> [] ->
                      2
                  | Nav.Infra_sandboxes
                  | Nav.Infra_repos_changes
                  | Nav.Infra_activity_logs
                  | Nav.Infra_code ->
                      1
              in
              {
                m with
                infra =
                  Infra_store.move_selection ~fleet:m.fleet ~pane_index:eff_pane ~viewport_rows
                    ~max_detail_scroll:(lazy (Infra_scroll_limits.infra_detail_max_scroll m))
                    ~delta:0 m.infra;
              }
          | Nav.Pulse | Nav.Keepers -> m))
