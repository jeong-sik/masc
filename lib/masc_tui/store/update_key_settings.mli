(** Keys of the Settings overlay. *)

val settings_edit_allows_global_action : Masc_tui_keymap.Keymap.action -> bool

val guard_settings_dirty_leave : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.action -> Model.t * Cmd.t list

val patch_response_diff_row_count : Masc_tui_protocol.Wire_config.patch_response -> int

val dispatch_settings_overlay_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> (Model.t * Cmd.t list) option
