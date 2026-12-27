(** The banner that says why a Keeper is failing. *)

open Masc_tui_core
open Masc_tui_protocol

type keeper_banner_row = {
  tone : Theme.status_token;
  glyph : Glyph.t;
  text : string;
}

val keeper_failing_since : name:string -> Model.t -> float option
(** When the keeper started failing (unix seconds), from the roster
    diagnostics' [failing_since]. [None] when the field is absent and while the
    keeper is paused or its health is not failing, degraded or recovering. *)

val keeper_turn_failure_streak :
  name:string -> Model.t -> Wire_keeper_diagnostics.turn_failure_streak option
(** The run of failed turns behind a failing keeper, from the roster
    diagnostics' [turn_failure_streak], under the rule of
    {!keeper_failing_since}. Its start is [None] for a streak restored when
    the keeper was registered again, after a server or keeper restart. *)

val keeper_diagnostic_banner : name:string -> Model.t -> keeper_banner_row list
(** Pure SSOT diagnostic banner lines for a keeper (active blockers, failures on
    unhealthy keepers with how long they have been failing, why the server did
    not start a keeper, runnable path rest, waiting inventory, actionable
    disposition). Benign server values (["pass"],
    ["direct_message"]) are suppressed so healthy keepers render zero banner
    rows. *)

val shown_banner : name:string -> avail_h:int -> Model.t -> keeper_banner_row list
(** {!keeper_diagnostic_banner}, at most two rows, or none when fewer than 6 rows
    are free. *)

(** What of the Keeper stands at the top of its card. *)
type hero =
  | No_hero
      (** Too few rows, no Keeper by that name, or the chat or memory tab, which
          keeps every row for itself. *)
  | One_line  (** Beside the list. *)
  | Full  (** Over the whole width, in 5 rows. *)

type panes = {
  hero : hero;
  hero_rect : Rect.t;
  banner : keeper_banner_row list;  (** One row of [banner_rect] each. *)
  banner_rect : Rect.t;
  content : Rect.t;  (** What the tab draws in. *)
}

val panes :
  ?name:string ->
  embedded:bool ->
  tab:Nav.keeper_tab ->
  has_keeper:bool ->
  Model.t ->
  Rect.t ->
  panes
(** Split the inside of a Keeper's card, from the top down. [Keeper_dive] draws
    into these, {!Chat_transcript} scrolls by them and {!Memory_diagram} places
    its picture in them. Without a [name] there is no banner. *)
