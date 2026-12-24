(** Presses, drags and the wheel. *)

open Masc_tui_core
open Masc_tui_keymap

val apply_mouse :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.mouse_event ->
  Model.t * Cmd.t list
