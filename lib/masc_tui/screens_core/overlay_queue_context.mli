(** Keeper queue, context and schedules drawer
    ({!Masc_tui_core.Nav.Queue_context}).

    Draws one card centred in [rect], at most 24 rows high, for the keeper the
    model targets. [active_tab] picks which of the three bodies fills the
    card. Draws nothing when the centred rectangle is empty. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_queue_context_drawer :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  active_tab:Nav.queue_context_tab ->
  unit
