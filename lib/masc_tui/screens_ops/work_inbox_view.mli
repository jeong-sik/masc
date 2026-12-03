(** The Inbox sub-tab of [[2] Work]: rapid-fire triage split (Held Tool Calls
    -> Keeper Asks -> Goal Confirmations) with Markdown preview, structured
    tool args via [Json_tree], instant [a..d] choices, and clean empty-state
    24h Recent Decisions Audit + Approval/Sandbox Policy Summary. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_inbox :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
