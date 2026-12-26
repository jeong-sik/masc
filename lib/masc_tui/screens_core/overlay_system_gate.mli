(** The windows of {!Masc_tui_core.Nav.System_gate}, drawn in the middle of
    [rect]. An open picture takes the place of the artifact viewer. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_system_gate :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  gate:Nav.system_gate_kind ->
  unit
