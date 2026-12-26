open Masc_tui_core

let clamp_for_pane (m : Model.t) =
  let last_pane = Int.max 0 (Pane_layout.focusable_pane_count m - 1) in
  let pane_index = Int.max 0 (Int.min last_pane m.nav.pane_index) in
  let m =
    if Int.equal pane_index m.nav.pane_index then m
    else { m with nav = { m.nav with pane_index } }
  in
  match m.nav.overlay, Model.active_inspector m with
  | Some _, _ | None, Some _ -> m
  | None, None -> (
      let viewport_rows = Surface_frame.estimated_viewport_rows m in
      match m.nav.workspace with
      | Nav.Work -> Update_nav_move_work.settle ~viewport_rows m
      | Nav.Knowledge -> Update_nav_move_knowledge.settle ~viewport_rows m
      | Nav.Runtime -> Update_nav_move_runtime.settle ~viewport_rows m
      | Nav.Infra -> Update_nav_move_infra.settle ~viewport_rows m
      | Nav.Pulse | Nav.Keepers -> m)
