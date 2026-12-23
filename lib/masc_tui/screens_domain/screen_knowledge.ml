open Masc_tui_core
open Masc_tui_store
module H = Domain_helpers

(* --- 4. Top-Level Workspace Render & Dive Render --- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    match
      Rbac_policy.decide_knowledge_tab model.auth_session
        model.knowledge.active_tab
    with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache
          ~rect:body ~theme ~model
          ~title:(Nav.knowledge_tab_label model.knowledge.active_tab)
          ~reason
    | Rbac.Allowed -> (
        match model.knowledge.active_tab with
        | Nav.Knowledge_board ->
            Knowledge_board_view.render_board ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_wiki ->
            Knowledge_wiki_view.render_wiki ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_artifacts ->
            Knowledge_artifact_view.render_artifacts ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_memory ->
            Knowledge_memory_view.render_memory ~model ~cache ~rect:body ~theme ~bp grid
        | Nav.Knowledge_studio ->
            Screen_studio.render ~studio:model.studio ~model ~cache ~rect grid)
