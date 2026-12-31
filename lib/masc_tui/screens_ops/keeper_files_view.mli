(** Keeper Dive > Files & Changes tab: checkout-grouped uncommitted and
    [since_fork] committed file changes. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

val render_files_tab :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  name:string ->
  unit
