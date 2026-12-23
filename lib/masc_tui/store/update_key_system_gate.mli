(** Keys of the gate that covers the screen: sign-in, an offline server, media, and a small viewport. *)

val dispatch_system_gate_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_core.Nav.system_gate_kind -> Masc_tui_keymap.Keymap.Input.key_event -> (Model.t * Cmd.t list) option
