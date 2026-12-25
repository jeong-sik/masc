(** Enter in the palette. *)

open Masc_tui_core
open Masc_tui_keymap

val confirm :
  now:Clock.Mono.t ->
  press:(Model.t -> Keymap.action -> Model.t * Cmd.t list) ->
  Model.t ->
  Model.t * Cmd.t list
(** Closes the palette and does what the highlighted line says. [press] does
    what a key does, for the lines that stand for one. *)
