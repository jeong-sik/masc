(** Personal Keepers workspace screen ([/api/v1/auth/keepers*]).

    Rendered on [4 Keepers] whenever [fleet.fleet_mode = Nav.Fleet_personal],
    coexisting with the Operator Fleet views on the same server ([#55931]) and
    strictly scoped to the authenticated caller's own Personal Keepers. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

val render :
  model:Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
