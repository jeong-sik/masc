(** Ask answer modal ({!Masc_tui_core.Nav.Ask_answer}).

    Draws the ask the model has open in a card centred in [rect]. From the top
    the card holds a status line when the ask is closed, being sent or in
    error, a row with one chip per question, and the current question with
    its rows; an ask with no question to show gets one line saying so in
    place of the question.

    The card's width is three quarters of [rect]'s, raised to 66 columns and
    capped at 96, then capped at [rect]'s width less two. Its height is
    [rect]'s less four rows, raised to 16 and capped at 32, then capped at
    [rect]'s height less two. Neither goes below zero. After a study answer
    the same window shows the live results or a card for recall. *)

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
