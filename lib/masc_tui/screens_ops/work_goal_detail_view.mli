(** The card beside the Goal list: where the selected Goal is in its pipeline,
    what it is measured by and what was handed in for it. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store

val draw :
  Cell_grid.t ->
  theme:Theme.t ->
  model:Model.t ->
  inner:Rect.t ->
  warnings:string list ->
  Wire_goals.goal ->
  Goal_detail_layout.t ->
  unit
(** [inner] is the inside of the card the layout was made for. *)
