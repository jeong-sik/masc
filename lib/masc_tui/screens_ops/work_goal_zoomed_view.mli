(** One Goal opened over the Work screen, with the stepper of its phase. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store

val draw_goal_pipeline_stepper :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  Wire_goals.goal_phase ->
  int
(** Paint the 5-stage Goal completion stepper ([Executing -> Verifying ->
    Awaiting Confirmation -> Completed -> Candle Mint]) inside [rect] and return
    rows used. *)

val render_goal_zoomed : sel_goal:Masc_tui_protocol.Wire_goals.goal option -> model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> Masc_tui_ui.Card.Cell_grid.t -> unit
