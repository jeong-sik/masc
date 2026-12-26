(** The selected Task on the whole Work screen: its description over the evidence
    and the rejection of its verification. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  Cell_grid.t ->
  unit
