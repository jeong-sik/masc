(** 5-Lane priority-coalesced Multi-Queue and Turn Attention Slicer.

    Solves two live MASC failure modes without violating [no_wall_clock_death]
    or [failure_keeps_evidence]:
    1. Duplicate-stimulus prompt flooding (e.g. 61 [board_attention] rows on one
       Keeper): stimuli sharing [(lane, topic_key)] fold into a single
       [digest_envelope] whose [evidence_ids] list retains every causal ID in
       arrival order.
    2. Paused-Keeper queue rot (e.g. 62.5-day waiting rows on paused Keepers):
       a Keeper in [Paused_quarantine] keeps every queued envelope intact while
       reporting zero actionable wake pressure until explicitly resumed or
       transferred. *)

type lane =
  | Q0_interrupt
  | Q1_contract_sla
  | Q2_scheduled_cadence
  | Q3_world_salience
  | Q4_dream_consolidation

val lane_to_string : lane -> string
val lane_of_string : string -> (lane, string) result

type wake_mode =
  | Wake_now
  | Wake_at_tick
  | Carry_only

val wake_mode_to_string : wake_mode -> string

type owner_posture =
  | Active_owner
  | Paused_quarantine

type policy = {
  q0_weight_bps : int;
  q1_weight_bps : int;
  q2_weight_bps : int;
  q3_weight_bps : int;
  q4_weight_bps : int;
  coalesce_bonus_per_occurrence_bps : int;
  coalesce_bonus_cap_bps : int;
}

type stimulus = {
  lane : lane;
  topic_key : string;
  evidence_id : string;
  wake_mode : wake_mode;
  base_salience_bps : int;
  observed_tick : int;
  summary : string;
}

type digest_envelope = {
  lane : lane;
  topic_key : string;
  wake_mode : wake_mode;
  occurrence_count : int;
  first_observed_tick : int;
  last_observed_tick : int;
  max_base_salience_bps : int;
  latest_summary : string;
  evidence_ids : string list;
}

type error =
  | Empty_keeper_id
  | Empty_topic_key
  | Empty_evidence_id
  | Invalid_salience_bps of int
  | Negative_tick of int
  | Invalid_slot_budget of int
  | Invalid_policy_bps of string * int

val error_to_string : error -> string

type t

val validate_policy : policy -> (policy, error) result
val create : keeper_id:string -> posture:owner_posture -> (t, error) result
val keeper_id : t -> string
val posture : t -> owner_posture
val set_posture : owner_posture -> t -> t

val enqueue : stimulus -> t -> (t, error) result
(** Losslessly coalesces [stimulus] into an existing [(lane, topic_key)]
    envelope if one is pending, upgrading [wake_mode] monotonically
    ([Carry_only < Wake_at_tick < Wake_now]) and appending [evidence_id]. *)

val pending_envelope_count : t -> int
val total_coalesced_stimuli : t -> int

val actionable_wake_count : current_tick:int -> boundary_reached:bool -> t -> int
(** Counts envelopes that demand opening a turn now: zero when the owner is in
    [Paused_quarantine]; otherwise counts [Wake_now] envelopes plus
    [Wake_at_tick] envelopes when [boundary_reached] is true. *)

val effective_score_bps : policy:policy -> digest_envelope -> int

type turn_slice = {
  admitted : digest_envelope list;
  deferred_count : int;
  quarantined : bool;
}

val plan_turn_slice :
  policy:policy ->
  slot_budget:int ->
  include_carry:bool ->
  boundary_reached:bool ->
  t ->
  (turn_slice * t, error) result
(** Selects up to [slot_budget] ready envelopes ordered by lane priority and
    effective salience score while preserving unchosen or unready envelopes in
    the returned queue. When [posture t = Paused_quarantine], admits nothing and
    marks [quarantined = true]. *)

val envelope_to_yojson : digest_envelope -> Yojson.Safe.t
val turn_slice_to_yojson : turn_slice -> Yojson.Safe.t
