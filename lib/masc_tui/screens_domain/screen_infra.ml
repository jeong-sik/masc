open Masc_tui_core
open Masc_tui_store
module H = Domain_helpers

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    match Rbac_policy.decide_infra_tab model.auth_session model.infra.active_tab with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache
          ~rect:body ~theme ~model
          ~title:(Nav.infra_tab_label model.infra.active_tab)
          ~reason
    | Rbac.Allowed -> (
        match model.infra.active_tab with
        | Nav.Infra_sandboxes ->
            Infra_sandboxes_view.render_sandboxes ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Infra_repos_changes ->
            Infra_changes_view.render_repos_changes ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Infra_code ->
            Infra_code_view.render_code ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Infra_activity_logs ->
            Infra_activity_view.render_activity_logs ~model ~cache ~rect:body ~theme ~bp grid)
