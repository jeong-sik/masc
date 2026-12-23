(** Puts pasted text where typed text would go. *)

open Masc_tui_core

val apply_paste :
  now:Clock.Mono.t -> Model.t -> string -> Model.t * Cmd.t list
