(** What a key means on the screen in front, before the keymap has a say. *)

open Masc_tui_core
open Masc_tui_keymap

val press :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  (Model.t * Cmd.t list) option
(** A form that is part of the screen, and the keys only that screen has. *)

val action : Model.t -> Keymap.Input.key_event -> Keymap.action option
(** An action of the keymap that this screen puts on another key. *)
