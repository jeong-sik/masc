open Masc_tui_keymap

let run ~now m norm =
  match Keymap.dispatch ~scope_chain:(Pane_focus.focus_scope_chain m) norm with
  | Some action -> Update_actions.execute_action ~now m action
  | None -> (m, [])

let run_only actions ~scope_chain ~now m norm =
  match Keymap.dispatch ~scope_chain norm with
  | Some action when List.exists (Keymap.equal_action action) actions ->
      Update_actions.execute_action ~now m action
  | Some _ | None -> (m, [])

let quit_only ~now m norm =
  run_only [ Keymap.Quit_app ] ~scope_chain:[ Keymap.Global ] ~now m norm
