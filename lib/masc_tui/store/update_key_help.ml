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
      Masc_tui_term.Text_cursor.edit_at_end_of_key norm
      |> Option.map (fun edit ->
             ( {
                 m with
                 nav =
                   {
                     m.nav with
                     help_filter_query = edit m.nav.help_filter_query;
                     help_scroll_offset = 0;
                   };
               }
             , [] ))
