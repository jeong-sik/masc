open Masc_tui_keymap

(* While a retraction's reason is typed, every key belongs to it: letters are
   text, not hotkeys. Only quitting passes through. *)
let dispatch_personal_memory_reason_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let edit f = ({ m with personal_memory = f m.personal_memory }, []) in
  let only_quit () =
    match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
    | Some act when Keymap.equal_action act Keymap.Quit_app ->
        Update_actions.execute_action ~now m Keymap.Quit_app
    | Some _ | None -> (m, [])
  in
  match norm.key with
  | Keymap.Input.Escape -> edit Personal_memory_store.cancel_confirmation
  | Keymap.Input.Enter when (not norm.mods.ctrl) && not norm.mods.alt ->
      Update_action_steps.send_personal_memory_retraction ~now m
  | Keymap.Input.Backspace -> edit Personal_memory_store.backspace_reason
  | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
      edit Personal_memory_store.clear_reason
  | Keymap.Input.Char text when Update_key_text.is_printable_key norm ->
      edit (Personal_memory_store.append_reason text)
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Tab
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
      only_quit ()
