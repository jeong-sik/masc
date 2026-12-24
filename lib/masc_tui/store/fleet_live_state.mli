(** What a Keeper is doing now: open work, the live state shown beside its name, context fill, and the health counts. *)

open Masc_tui_core
open Masc_tui_protocol

type open_work_kind =
  | Open_tool_running
  | Open_tool_called
  | Open_prefill
  | Open_reasoning
  | Open_answer
  | Open_nothing_yet
  | Open_nothing

type open_work = {
  kind : open_work_kind;
  phrase : Say.t;
  since_unix : float option;
    (** When the open state began. [None] when nothing is open. *)
}

val open_work_of_preview : Wire_keeper_turns.turn_preview -> open_work option
(** What a running turn is doing, from the work the server saw start and did
    not see end. [None] for a server that does not report the open work, and
    for a failed attempt or a turn that is still preparing. *)

val open_activity_phrase : Wire_keeper_turns.turn_open_activity -> Say.t
(** What one open activity is doing, in the words the status line uses. *)

val open_activity_since : Wire_keeper_turns.turn_open_activity -> float
(** When the activity's channel or stage last changed. *)

val keeper_live_state : Wire_keepers_roster.keeper_summary -> Health.live_state
(** Project authoritative [keeper_health] onto Channel 2 {!Health.live_state}. *)

(** What a context cell shows for one [Wire_keepers_roster.context_reading]. *)
type context_display =
  | Context_fill of { ratio : float; estimated : bool }
      (** [ratio] clamped to [[0, 1]]; [estimated] marks the server's estimate. *)
  | Context_tokens_only of int
      (** A measured input with no reported window. *)
  | Context_unavailable of Wire_keepers_roster.context_unavailable_reason

val context_display : Wire_keepers_roster.context_reading -> context_display

val context_fill_label : estimated:bool -> float -> string
(** ["42%"], or ["~42%"] for an estimate. *)

val context_unavailable_label : Wire_keepers_roster.context_unavailable_reason -> Say.t
(** Short label for why the server has no measured context ratio. *)

type fleet_health_counts = {
  total : int;
  active : int;
  working : int;
  healthy : int;
  degraded : int;
  failing : int;
  paused : int;
  offline : int;
}
(** Single-source-of-truth health breakdown across Pulse Hero, Pulse Companies,
    and Keepers Fleet. Strictly separates [offline] (ordinary stopped keepers)
    from [failing] (true live execution faults).
    Invariant: [active = working + healthy + degraded] and
    [active + failing + paused + offline = total]. *)
