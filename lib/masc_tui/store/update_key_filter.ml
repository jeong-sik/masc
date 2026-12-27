open Masc_tui_keymap
open Masc_tui_core

let press ~now (m : Model.t) (norm : Keymap.Input.key_event) =
  let unmodified = Update_key_text.is_printable_key norm in
  let finish (next : Model.t) commands =
    let next = { next with nav = { next.nav with filter_focused = false } } in
    if Option.is_none next.nav.overlay && Option.is_none (Model.active_inspector next)
       && Nav.equal_workspace next.nav.workspace Nav.Knowledge
       && Nav.equal_knowledge_tab next.knowledge.active_tab Nav.Knowledge_board
    then
      let next, reads = Update_nav_move_knowledge.read_board_selection ~before:m next in
      (next, commands @ reads)
    else (next, commands)
  in
  match Masc_tui_term.Text_cursor.edit_at_end_of_key norm with
  | Some edit -> Nav_filter.edit edit m
  | None -> (
      match norm.key with
      | Keymap.Input.Escape ->
          let m, cmds = Nav_filter.set_active_filter_query "" m in
          finish m cmds
      | Keymap.Input.Enter -> finish m (Nav_filter.wiki_search m)
      | Keymap.Input.Tab -> finish m []
      | Keymap.Input.Up when unmodified ->
          Update_nav_move.apply_move m Keymap.Up
      | Keymap.Input.Down when unmodified ->
          Update_nav_move.apply_move m Keymap.Down
      | Keymap.Input.Page_up when unmodified ->
          Update_nav_move.apply_move m Keymap.Page_up
      | Keymap.Input.Page_down when unmodified ->
          Update_nav_move.apply_move m Keymap.Page_down
      | Keymap.Input.Backspace
      | Keymap.Input.Char _
      | Keymap.Input.Delete
      | Keymap.Input.Insert
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Left
      | Keymap.Input.Right
      | Keymap.Input.Home
      | Keymap.Input.End
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Function _ -> (
          match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
          | Some act ->
              Update_key_settings.guard_settings_dirty_leave ~now m act
          | None -> (m, [])))
