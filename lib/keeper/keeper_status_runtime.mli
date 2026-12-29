open Keeper_types
open Keeper_meta_contract

type keeper_quiet_reason =
  | Proactive_disabled
  | Keepalive_not_running
  | Starting_up
  | Never_started

val agent_staleness_threshold_s : float
(** How long after creation a Keeper with no recorded turn still reads as
    [Starting_up] rather than [Never_started]. *)

type keeper_next_action_path =
  | Recover
  | Probe
  | Direct_message

val string_of_fiber_health : fiber_health -> string
val keeper_turn_record_freshness_slo_s : keepalive_interval_s:float -> float
(** Turn-record freshness window.  A record is emitted after a Keeper cycle,
    so the SLO covers the configured sleep cadence plus two minutes of cycle
    execution/scheduling slack while preserving the historical 300-second
    floor for short cadences. *)
val keeper_tool_call_source_health :
  gap:(float option * string) option ->
  latest_ts:float option ->
  latest_age_s:float option ->
  freshness_slo_s:float ->
  string * string
(** Classify a tool-call source: ["coverage_gap"] when the newest recorded
    gap is one the store has not caught up past, otherwise
    {!keeper_turn_record_source_health} with the two turn-record answers
    ([live], [incompatible]) out of reach.

    [gap] is that newest gap as its timestamp and its own reason. A gap is
    recovered, and so not a verdict, when the newest row is at or after it.
    A gap with no timestamp cannot be shown recovered and stands.

    Not the whole of what the [health] wire field can say. ["missing"],
    ["error"], ["not_yet"], ["incomplete"] and ["partial"] are produced
    elsewhere for other stores and other questions; this covers the
    freshness-and-gap axis for the two tool-call routes. *)

val keeper_turn_record_source_health :
  skipped_rows:int ->
  live_turn_in_progress:bool ->
  latest_age_s:float option ->
  freshness_slo_s:float ->
  string * string
(** Classify the turn-record source as one of ["ok"], ["live"], ["stale"],
    ["empty"] or ["incompatible"], with the reason string that goes on the wire
    ([""] for the two healthy ones).

    ["live"] and ["ok"] are separate answers on purpose. A running turn has not
    written its record yet, so the age of the newest finished one says nothing
    about whether the store is keeping up; ["ok"] additionally asserts that age
    is inside the SLO. Both used to report ["ok"], and the dashboard, which
    recomputes the age to check the response against its contract, read a live
    keeper's over-SLO age as a violation and dropped the whole payload
    (#28720). Live-turn progress and stall diagnosis stay on the turn
    observation surface. Incompatible stored rows remain fail-visible. *)
val keepalive_running_of_phase : Keeper_state_machine.phase option -> bool
(** Whether a keeper's keepalive is running, read from its registry phase:
    [true] exactly in the phase that may execute a turn (Running), [false]
    for every other phase and for a keeper with no registry entry. *)

(** The newest conversation request, in append order. A recorded reply
    belongs to that request. It says nothing about delivery on a connector.
    [Reply_not_read] omits private fields. [Reply_unavailable] preserves a
    failed read, [Reply_unlinked] a transcript with no reliable join. *)
type reply_observation =
  | Reply_not_read
  | Reply_unavailable
  | Reply_never
  | Reply_unlinked
  | Reply_outside_window
  | Reply_without_answer of string
  | Reply_awaiting of string
  | Reply_failed of string
  | Reply_recorded of { request_row : string; reply_row : string; at : float }

val keeper_diagnostic_json :
  meta:keeper_meta ->
  lifecycle:Keeper_registry.Lifecycle_reading.t option ->
  reply:reply_observation ->
  now_ts:float ->
  Yojson.Safe.t
(** [phase] is the keeper's registry phase, [None] when it has no registry
    entry. [health_state], [keepalive_running] and [recoverable] are all
    derived from that one value; a caller that also publishes the phase or
    the liveness should read the phase once and pass the same value here. The
    quiet reason also reads the workspace's autonomous switch
    ({!Keeper_lifecycle_gate_env.enabled}). *)

(** Keeper display status derived from keeper health. Closed so consumers that
    classify it match exhaustively. "paused" is an operator override applied
    above this layer, not a member of this domain. *)
type surface_status =
  | Surface_active
  | Surface_offline
  | Surface_idle

val surface_status_to_string : surface_status -> string

val paused_status : string
(** The [status] the operator snapshot gives a paused Keeper, in place of its
    {!surface_status}. *)

val keeper_health_state :
  meta:keeper_meta ->
  lifecycle:Keeper_registry.Lifecycle_reading.t option ->
  keeper_health
(** The health that {!keeper_diagnostic_json} publishes for the same reading. *)

val keeper_health_to_string : keeper_health -> string
(** Wire spelling of a health reading. *)

val keeper_surface_status : keeper_health -> string

val keeper_recoverable : keeper_health -> bool
(** Whether [keeper_recover] may restart a Keeper of this health. *)

(** Derive pipeline stage directly from phase.
    Deterministic mapping, no 30s recency heuristic. *)
val pipeline_stage_of_phase : Keeper_state_machine.phase -> string
