(** Who a Keeper is and how it does, at the top of its card. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store

val draw_line :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  Wire_keepers_roster.keeper_summary ->
  unit
(** One row: the runtime, the context, the turns, the cost and the candles. *)

val draw_full :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  Wire_keepers_roster.keeper_summary ->
  unit
(** Five rows: a band with the name, the four figures with a line under each,
    and a rule. *)
