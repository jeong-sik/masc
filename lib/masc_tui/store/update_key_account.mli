(** Keys of the account overlay and of the token editor inside it. *)

val dispatch_token_editor_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> Model.t * Cmd.t list

val dispatch_account_overlay_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> (Model.t * Cmd.t list) option
