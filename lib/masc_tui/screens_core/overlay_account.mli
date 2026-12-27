(** Draws the account window ({!Masc_tui_core.Nav.Account}): the rows of
    {!Account_sheet} in a card, with the keys at the bottom. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  unit
