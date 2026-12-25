(** Actions while the sidebar has the focus. *)

open Masc_tui_core
open Masc_tui_keymap

val run :
  now:Clock.Mono.t -> Model.t -> Keymap.action -> Model.t * Cmd.t list
(** Only what works from anywhere. An action on the selection of the screen
    beside the sidebar does nothing. *)
