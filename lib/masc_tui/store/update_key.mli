(** Routes one key press to the overlay, the form, the composer or the screen
    that has focus, delegating matched bindings to {!Update_actions}. A hidden
    draft is kept while {!Nav.Micro_viewport} is active. *)

open Masc_tui_core
open Masc_tui_keymap

val apply_key_event :
  now:Clock.Mono.t -> Model.t -> Keymap.Input.key_event -> Model.t * Cmd.t list
