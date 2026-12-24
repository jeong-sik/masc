(** Turns the microphone on and off. *)

open Masc_tui_core

val toggle_voice : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
