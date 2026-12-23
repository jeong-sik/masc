(** Keys of the overlay that answers a Keeper's question. *)

val dispatch_ask_answer_overlay_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> (Model.t * Cmd.t list) option
