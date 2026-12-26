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

val phase_keys : Model.t -> Wire_goals.goal_phase -> (string * string) list
(** Goal actions shared by the detail pane and the expanded Goal. *)

val render_goal_zoomed :
  model:Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  Cell_grid.t ->
  unit
(** The selected Goal on the whole Work screen. *)
