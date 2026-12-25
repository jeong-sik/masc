(** Keys while the filter box has the focus. *)

open Masc_tui_core
open Masc_tui_keymap

val press :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  Model.t * Cmd.t list
