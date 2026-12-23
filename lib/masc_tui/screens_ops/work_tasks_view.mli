(** Tasks sub-tab of [[2] Work]: filterable status pills, the list, and one
    Task beside it or opened ([started_at], verification evidence, Goal link,
    [[x]] cancel, [[h]] harness overrule). *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_tasks :
  ?on_selected:(string -> unit) ->
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
