(** Keys of a person's own Keepers. *)

val takes_keys : Model.t -> bool
(** The list of a person's own Keepers is on the screen and has the focus. *)

val dispatch_ma_personal_keepers_key : now:Masc_tui_core.Clock.Mono.t -> Model.t -> Masc_tui_keymap.Keymap.Input.key_event -> (Model.t * Cmd.t list) option
(** For when {!takes_keys}. It does not ask again. *)
