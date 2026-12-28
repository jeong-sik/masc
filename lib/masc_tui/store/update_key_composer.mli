(** Keys while the message box has the focus. *)

open Masc_tui_core
open Masc_tui_keymap

val press_popup :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  (Model.t * Cmd.t list) option
(** Moves through the commands and Keepers listed over the box, and completes
    the chosen one. [None] when nothing is listed or the key is the box's. *)

val press :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  Model.t * Cmd.t list
(** What is left to the box after the keymap: writing, and paging the chat
    above it. In an empty box [Up] brings back the last message that did not
    go. *)
