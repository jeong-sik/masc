(** What a key does on the screen in front: the keymap first, then the hotkeys only that screen has. *)

val dispatch_contextual_hotkey : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> Model.t * Cmd.t list

val dispatch_keymap_on_screen : Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> Masc_tui_keymap.Keymap.action option
