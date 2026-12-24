(** Keys while the reason for taking a personal memory back is typed. *)

val dispatch_personal_memory_reason_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> Model.t * Cmd.t list
