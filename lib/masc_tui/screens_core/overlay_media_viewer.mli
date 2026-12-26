(** The window that shows the chosen artifact. *)

open Masc_tui_core
open Masc_tui_store

val draw : Gate_card.t -> outer:Rect.t -> Model.t -> unit
