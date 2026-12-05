(** Ask answer modal ({!Masc_tui_core.Nav.Ask_answer}).

    Draws the ask the model has open in a card centred in [rect]. From the top
    the card holds a status line when the ask is closed, being sent or in
    error, a row with one chip per question, and the current question with
    its rows; an ask with no question to show gets one line saying so in
    place of the question.

    The card is three quarters as wide as [rect], held between 66 and 96
    columns, and four rows shorter than [rect], held between 16 and 32 rows.
    It is never wider than [rect] less two columns or taller than [rect] less
    two rows. Draws nothing when the model has no ask open or the card's
    rectangle is empty. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_ask_answer_modal :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  unit
