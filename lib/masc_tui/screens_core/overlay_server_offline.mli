(** The window over a server that does not answer, or that serves another
    workspace than the one that was open. *)

open Masc_tui_core
open Masc_tui_store

val draw : Gate_card.t -> window:Rect.t -> Model.t -> unit
