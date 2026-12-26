(** Draws the card beside the Goals. [Goal_links_layout] says where it all
    goes. *)

open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store

val draw :
  Work_dive_card.pen ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  warnings:string list ->
  Goal_links_layout.links ->
  unit
(** [warnings] says how much no Goal has. *)
