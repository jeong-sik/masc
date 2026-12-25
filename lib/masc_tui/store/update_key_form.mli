(** Keys while a form is open over the screen. *)

open Masc_tui_core
open Masc_tui_keymap

val press :
  now:Clock.Mono.t ->
  Model.t ->
  Model.inline_modal_state ->
  Keymap.Input.key_event ->
  Model.t * Cmd.t list
