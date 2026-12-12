(** Handle Back while an overlay owns the key. Editing, filtering and
    confirmation can consume the key without dismissing the overlay. *)

open Masc_tui_core

val close : now:Clock.Mono.t -> Nav.overlay -> Model.t -> Model.t * Cmd.t list
