open Masc_tui_keymap

let dispatch_help_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match norm.key with
  | Keymap.Input.Char "?"
    when Update_key_text.is_printable_key norm
         && String.equal (String.trim m.nav.help_filter_query) "" ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Keymap.Input.Char "/" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Focus_filter)
  | Keymap.Input.Backspace when (not norm.mods.ctrl) && not norm.mods.alt ->
      let q = Masc_tui_core.Text_util.drop_last_utf8 m.nav.help_filter_query in
      Some
        ( {
            m with
            nav = { m.nav with help_filter_query = q; help_scroll_offset = 0 };
          }
        , [] )
  | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
      let q = m.nav.help_filter_query ^ s in
      Some
        ( {
            m with
            nav = { m.nav with help_filter_query = q; help_scroll_offset = 0 };
          }
        , [] )
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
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
  | Keymap.Input.Function _ ->
      None
