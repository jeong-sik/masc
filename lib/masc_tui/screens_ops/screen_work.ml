open Masc_tui_core
open Masc_tui_store

let render_with_task_selection ~on_selected ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    match Rbac_policy.decide_work_tab model.auth_session model.work.active_tab with
    | Rbac.Denied reason ->
        let theme = Ops_common.theme_of_model model in
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache ~rect
          ~theme ~model
          ~title:(Nav.work_tab_label model.work.active_tab)
          ~reason
    | Rbac.Allowed -> (
        match model.work.active_tab with
        | Nav.Work_pipeline ->
            Work_goals_view.render_pipeline ~model ~cache ~rect grid
        | Nav.Work_tasks ->
            Work_tasks_view.render_tasks ~on_selected ~model ~cache ~rect grid
        | Nav.Work_schedules ->
            Work_schedules_view.render_schedules ~model ~cache ~rect grid
        | Nav.Work_inbox ->
            Work_inbox_view.render_inbox ~model ~cache ~rect grid
        | Nav.Work_candle_scorecard ->
            Work_candle_view.render_candle_scorecard ~model ~cache ~rect grid
        | Nav.Work_harness ->
            Work_harness_view.render_harness ~model ~cache ~rect grid)

let render = render_with_task_selection ~on_selected:(fun _ -> ())

let render_verification ~req_id ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  Work_dive.render ~req_id ~model ~cache ~rect grid
