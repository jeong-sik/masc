(** The Schedules sub-tab of [[2] Work]: dedicated Schedules table with last
    wake disposition, output summary, detail inspector, and [[n]] creation for
    a session that holds [Rbac.Host_workspace_write]. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_schedules :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
