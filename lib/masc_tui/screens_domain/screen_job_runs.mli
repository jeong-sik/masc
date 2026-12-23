(** Runtime: what the internal jobs did, one run on a line. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

val draw : Cell_grid.t -> rect:Rect.t -> Model.t -> unit
