(** The window that asks for a sign-in, or waits for a server that is
    starting. *)

open Masc_tui_core
open Masc_tui_store

val draw : Gate_card.t -> window:Rect.t -> Model.t -> unit
