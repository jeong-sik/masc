(** The Memory tab's personal-Memory view: accounts and their facts, the
    retraction confirmation, and what the server answered.

    The rows are private and this module only draws them. A string the server
    sent is folded to one line before it is wrapped, so a claim or a display
    name cannot draw a line of its own. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  view:Personal_memory_store.view ->
  unit
