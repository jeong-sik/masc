(** Inline action modal renderer ({!Masc_tui_core.Nav.Inline_action}).

    Draws the card of one inline action inside [rect], centred horizontally
    and leaving the last row of [rect] free.

    - [Nav.Btw_query]: the prompt form while the side query is idle, then the
      question with the progress, the reply or the failure of the query.
    - [Nav.Goal_confirm]: the proof of the Goal wrapped to the card, why there
      is none to confirm, or that it is being read. When the card cannot hold
      every row, its last one says which rows it shows, and moving shows the
      others.
    - [Nav.Board_new_post] displays all named readers and the draft in a
      scrollable confirmation before the separate publish key can send it.
    - Every other kind: the form of the action, the extra rows some forms
      add, and one status row for an error, a request in flight, or the state
      of a Discord reply. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_inline_action_modal :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  kind:Nav.inline_action_kind ->
  unit
