(** Keys of the Settings overlay. *)

val press : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> Model.t * Cmd.t list

val guard_settings_dirty_leave : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.action -> Model.t * Cmd.t list
(** Runs the action, unless it would leave Settings with changes that are not
    saved. *)

val patch_response_diff_row_count : Masc_tui_protocol.Wire_config.patch_response -> int
