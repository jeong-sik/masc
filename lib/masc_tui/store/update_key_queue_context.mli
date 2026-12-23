(** Keys of the queue and context drawer. *)

val dispatch_queue_context_overlay_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> (Model.t * Cmd.t list) option
