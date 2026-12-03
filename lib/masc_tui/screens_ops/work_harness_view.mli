(** The Harness sub-tab of [[2] Work]: Harness Health & Verdicts table
    (verdict, task, Keeper, eval) and the selected verdict's Detail &
    Calibration card. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_harness :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
