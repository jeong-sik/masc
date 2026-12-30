(** Reads which belong to the selected installation only. *)

open Masc_tui_core

val requested : force:bool -> Model.t -> Cmd.get_request list
val follow : now:Clock.Mono.t -> Model.t -> Cmd.t list -> Model.t * Cmd.t list

val visible : Model.t -> bool
val selected_removal : Runtime_state.t -> (Nav.addon_removal * string, Say.t) result
