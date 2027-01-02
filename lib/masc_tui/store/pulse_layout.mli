(** Where each part of the Pulse screen goes.

    [Screen_pulse] draws into these rectangles, and {!Pane_layout.pane_rects}
    tests the mouse against the same ones. *)

open Masc_tui_core
open Masc_tui_protocol

type cards = {
  hero : Rect.t;  (** The figures at the top. *)
  runtime_strip : Rect.t;
      (** The one-row strip of runtimes. Empty when no account has reported or
          the screen is too small for it. *)
  attention : Rect.t;  (** What waits for a person: one row when nothing does. *)
  companies : Rect.t;
  goals : Rect.t;
  world : Rect.t;
  reliability : Rect.t;
      (** Official-external vs internal-smoke reliability scorecard card.
          Empty when the viewport height is too small to split the right column. *)
}

val card_rects :
  bp:Masc_tui_ui.Layout.breakpoint ->
  groups:Keeper_companies.company_group list ->
  Model.t ->
  Rect.t ->
  cards
(** Split the body rectangle. [groups] are the companies of the fleet: how many
    there are, and whether one of their Keepers fails or rests, decides the
    height of the companies card. *)

val live_failing_keepers_of_groups :
  Keeper_companies.company_group list -> Wire_keepers_roster.keeper_summary list

val resting_keepers_of_groups :
  fleet:Fleet_state.t ->
  Keeper_companies.company_group list ->
  Wire_keepers_roster.keeper_summary list
