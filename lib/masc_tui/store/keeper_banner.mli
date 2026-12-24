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

val keeper_hero_height :
  embedded:bool -> tab:Nav.keeper_tab -> has_keeper:bool -> inner_h:int -> int
(** Exact number of top rows [Keeper_dive.render_tabs_body] deducts for the
    keeper hero/preview header ([1] for the compact preview bar in embedded
    split view when [inner_h >= 10]; [5] for the multi-row hero + telemetry
    strip when zoomed on non-Chat/non-Memory tabs with [inner_h >= 22]; [0]
    otherwise). Shared by {!Keeper_dive}, {!Chat_transcript}, and
    {!Memory_diagram} so scroll limits and image placement stay in sync. *)

val keeper_diagnostic_banner_height : name:string -> avail_h:int -> Model.t -> int
(** Exact number of rows [Keeper_dive.render_tabs_body] deducts for
    {!keeper_diagnostic_banner}, shared by {!Chat_transcript} and
    {!Memory_diagram} so chat scroll and Kitty image placement stay in sync. *)
