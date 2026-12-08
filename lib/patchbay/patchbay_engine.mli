(** Pure deterministic routing engine for the unified MASC modular patchbay:
    - 1:N async [Tap Out] routing across enabled patches
    - Stateful [Join] barriers with observable [[k/n]] progress
    - [Gate] (VCA) and [Switch] utility evaluation
    - 4 polyphonic Group [In] jacks ([dispatch_one] + durable work-stealing
      inbox, [route_owner], [broadcast], [quorum:k]) with [exclude_actor]
    - Dual-point Sample & Hold revision-advance feedback guard (per-cable check
      at [step_trigger] + turn-boundary check at [evaluate_turn_feedback]) with
      automatic [out.stalled] escape and zero numeric hop caps
    - Strict JSON state serialization ([state_to_yojson] / [state_of_yojson]). *)

type member_status =
  | Member_idle
  | Member_busy

type group_roster = {
  group_id : Keeper_group_config.id;
  members : (string * member_status) list;
}

type group_inbox_item = {
  item_id : string;
  group_id : Keeper_group_config.id;
  envelope : Patchbay_signal.trigger_envelope;
  wake : Patchbay_signal.wake_mode;
  exclude_actor : string option;
  cable_id : string;
}

type act_authority =
  | Operator_declared

type dispatched_effect =
  | Wake_keeper of {
      keeper_name : string;
      wake : Patchbay_signal.wake_mode;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }
  | Enqueued_group_inbox of group_inbox_item
  | Emit_derived_trigger of Patchbay_signal.trigger_envelope
  | Quorum_understaffed of {
      group_id : Keeper_group_config.id;
      required : int;
      eligible : int;
      cable_id : string;
    }
  | Trigger_addon_refresh of {
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }
  | Trigger_addon_act of {
      patch_id : string;
      authority : act_authority;
      run_id : string;
      installation_id : string;
      action_id : string;
      subject_key : string;
      revision_digest : string;
      request_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }

type state

val empty_state : state

val join_progress :
  patches:Patchbay_toml.patch_doc list ->
  state ->
  patch_id:string ->
  utility_id:string ->
  subject_key:string ->
  int * int
(** Return [(arrived_slots, total_declared_slots)] for a [Join] barrier in the
    enabled patch [patch_id] on [subject_key]. Returns [(0, 0)] when [patch_id]
    is absent or disabled, or when [utility_id] is not a declared [Join] in
    that patch. *)

val group_inbox :
  state -> group_id:Keeper_group_config.id -> group_inbox_item list
(** Oldest-first view of durable pending items awaiting an idle eligible member
    of [group_id]. *)

val last_sample_hold_digest :
  state ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  string option

val last_turn_feedback_digest :
  state ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  string option

val cable_last_activity :
  state ->
  patch_id:string ->
  cable_id:string ->
  (string * string * float option) option
(** Return [Some (subject_key, digest, fired_at)] for the most recent actual
    dispatch on [(patch_id, cable_id)], or [None] when the cable has never
    dispatched (blocked, filtered-out, excluded, understaffed, or Sample & Hold
    suppressed attempts are not recorded). *)

val step_trigger :
  patches:Patchbay_toml.patch_doc list ->
  eval_gate:(Patchbay_signal.gate_condition -> bool) ->
  rosters:group_roster list ->
  owner_of_subject:(subject_key:string -> string option) ->
  ?now_unix:float ->
  state ->
  Patchbay_signal.trigger_envelope ->
  state * dispatched_effect list
(** Deterministically route an incoming [trigger_envelope] across all enabled
    patches that have a unique [patch.id] among enabled patches and do not
    participate in a turnless cross-patch SCC (defense in depth via
    {!Patchbay_signal.validate_patch_union}). Any enabled entries sharing a
    duplicate [patch.id] are excluded fail-closed so separate in-memory patch
    documents can never merge local utility namespaces, Join barriers, or Sample
    & Hold digests. Join barriers and Sample
    & Hold digests are scoped by [patch.id]. [Trigger_addon_act] is emitted only
    for patches carrying [operator_authority = true] (witnessed by
    [Operator_declared]). For non-[Patch_stalled] deliveries to a [Keeper],
    [Group], or [Addon], if the envelope's revision digest equals the Sample &
    Hold digest already delivered on [(patch.id, cable_id, subject_key)],
    suppresses duplicate delivery and emits a [Patch_stalled] trigger from
    [envelope.source], routing it only to [Out_stalled] cables. Incoming or
    re-injected [Patch_stalled] envelopes are routed strictly with
    [stalled_only = true] and [allow_stall_route = false], so they match only
    [Out_stalled] cables (never [Out_trigger_all]) and cannot cascade further
    stalls. *)

val drain_group_on_member_idle :
  group_id:Keeper_group_config.id ->
  keeper_name:string ->
  ?now_unix:float ->
  state ->
  state * dispatched_effect option
(** When [keeper_name] in [group_id] transitions to [Member_idle], pop the
    oldest [group_inbox_item] whose [exclude_actor <> Some keeper_name] and
    return [Some (Wake_keeper _)]. When [?now_unix] is [Some ts] and the owning
    patch for the drained cable is uniquely identified in [state], updates its
    {!cable_last_activity} timestamp to [Some ts]; otherwise preserves existing
    activity unchanged. *)

type feedback_outcome =
  | Feedback_advance of { next_digest : string }
  | Feedback_stalled of Patchbay_signal.trigger_envelope

val evaluate_turn_feedback :
  actor:string ->
  group_id_opt:Keeper_group_config.id option ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  consumed_digest:string ->
  produced_digest_opt:string option ->
  ?refs:Patchbay_signal.payload_ref list ->
  state ->
  state * feedback_outcome
(** Evaluate a completed feedback turn without any numeric hop cap:
    - Advances only when [produced_digest_opt = Some next_digest] is non-blank,
      differs from [consumed_digest], and differs from the most recent recorded
      turn-feedback digest for [(patch_id, cable_id, subject_key)] (tracked
      independently from outbound [step_trigger] Sample & Hold digests).
    - Otherwise suppresses re-fire and emits [Feedback_stalled] carrying a
      [Patch_stalled] envelope sourced from [Mod_group gid] (or [Mod_keeper
      actor] when ungrouped). *)

val state_to_yojson : state -> Yojson.Safe.t
val state_of_yojson : Yojson.Safe.t -> (state, string) result
