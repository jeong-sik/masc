(** The window that shows one picture of a conversation, zoomed and panned. *)

open Masc_tui_core
open Masc_tui_store

val draw : Gate_card.t -> outer:Rect.t -> Model.image_inspector_state -> unit
