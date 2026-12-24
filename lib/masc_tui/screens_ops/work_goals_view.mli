(** Goals sub-tab of [[2] Work]: the list, and beside it one Goal with its
    [Goal_phase] badge, measure, stage stepper, criterion review, rejection diff
    and linked Tasks. Unlinked Tasks and unattributed Candles are called out. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_pipeline :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
