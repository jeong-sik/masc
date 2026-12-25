open Masc_tui_keymap

let press ~now (m : Model.t) (norm : Keymap.Input.key_event) =
  let unmodified = Update_key_text.is_printable_key norm in
  let without_focus (m : Model.t) =
    { m with nav = { m.nav with filter_focused = false } }
  in
  match Masc_tui_term.Text_cursor.edit_at_end_of_key norm with
  | Some edit -> Nav_filter.edit edit m
  | None -> (
      match norm.key with
      | Keymap.Input.Escape ->
          let m, cmds = Nav_filter.set_active_filter_query "" m in
          (without_focus m, cmds)
      | Keymap.Input.Enter ->
          let m = without_focus m in
          (m, Nav_filter.wiki_search m)
      | Keymap.Input.Tab -> (without_focus m, [])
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
