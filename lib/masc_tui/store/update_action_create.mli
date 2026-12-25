(** [n]: makes a new one of what the screen shows. *)

open Masc_tui_core

val create_new : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Opens the form for it. In the settings it starts the name of a new Keeper,
    and never saves: saving is Ctrl+S. In an artifact that is being searched it
    goes to the next match. Under any other overlay, and while the sidebar has
    the focus, it does nothing. *)
