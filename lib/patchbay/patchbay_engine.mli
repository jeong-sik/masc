(** Pure deterministic routing engine for the unified MASC modular patchbay:
    - 1:N async [Tap Out] routing across enabled patches
    - Stateful [Join] barriers with observable [[k/n]] progress
    - [Gate] (VCA) and [Switch] utility evaluation
    - 4 polyphonic Group [In] jacks ([dispatch_one] + durable work-stealing
      inbox, [route_owner], [broadcast], [quorum:k]) with [exclude_actor]
    - Wake-time feedback detection on the actual cable, Keeper and admitted
      source revisions, with one [out.stalled] edge per held value
    - Strict JSON state serialization ([state_to_yojson] / [state_of_yojson]). *)

type member_status =
  | Member_idle
  | Member_busy

type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
}

type cable_endpoints = Patchbay_first_class.out_jack * Patchbay_first_class.in_jack
(** The two jacks at selection, independent of later edits to either end. *)

type group_inbox_item = {
  item_id : string;
  endpoints : cable_endpoints option;
  patch_id : string;
  group_id : Patchbay_first_class.slug;
  envelope : Patchbay_signal.trigger_envelope;
  wake : Patchbay_first_class.wake_mode;
  exclude_actor : string option;
  cable_id : string;
}

type act_authority =
  | Operator_declared

type cable_ref = { ref_patch_id : string; ref_cable_id : string }

type wake_receipt = {
  steer : bool;
  primary : cable_ref;
  also_via : cable_ref list;
  active_via : cable_ref list;
  event : Patchbay_signal.trigger_envelope;
}
(** One event at one Keeper. [primary] delivered its strongest wake mode.
    [also_via] names each other cable that delivered it in the routing step.
    [steer] records an explicit active-turn cue on the primary cable.
    Historical receipts without the field keep normal queue semantics. *)

val wake_receipt_to_yojson : wake_receipt -> Yojson.Safe.t
val wake_receipt_of_yojson : Yojson.Safe.t -> (wake_receipt, string) result
val wake_cables_to_yojson : wake_receipt -> Yojson.Safe.t
(** The primary cable followed by every other cable in this receipt. *)

val wake_cables_of_yojson : ctx:string -> Yojson.Safe.t -> (cable_ref * cable_ref list, string) result
(** The cable list must be nonempty and each patch/cable pair must be distinct. *)

type keeper_wake = {
  endpoints : cable_endpoints option;
  keeper_name : string;
  wake : Patchbay_first_class.wake_mode;
  envelope : Patchbay_signal.trigger_envelope;
  patch_id : string;
  cable_id : string;
  also_via : cable_ref list;
  active_via : cable_ref list;
}

val receipt_of_wake : keeper_wake -> wake_receipt

val steering_output : wake_receipt -> (string * string) option
(** The add-on installation and named output that requested mid-turn attention. *)

val roots_of_event : Patchbay_signal.trigger_envelope -> Patchbay_signal.causal_root list
val causal_roots_to_yojson : Patchbay_signal.causal_root list -> Yojson.Safe.t
val causal_roots_of_yojson : Yojson.Safe.t -> (Patchbay_signal.causal_root list, string) result
val admitted_causes : keeper_name:string -> active:bool -> wake_receipt -> Patchbay_signal.causal_root list
(** Snapshot the upstream event(s) at admission. An active wake records the
    cables through which the event actually reached this recipient. *)

type dispatched_effect =
  | Wake_keeper of keeper_wake
  | Enqueued_group_inbox of group_inbox_item
  | Emit_derived_trigger of Patchbay_signal.trigger_envelope
  | Quorum_understaffed of {
      group_id : Patchbay_first_class.slug;
      required : int;
      eligible : int;
      cable_id : string;
    }
  | Trigger_addon_refresh of {
      patch_id : string;
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      endpoints : cable_endpoints;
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
      endpoints : cable_endpoints;
      cable_id : string;
    }
  | Trigger_fusion_deliberate of {
      (** A cable woke [fusion:<preset>.in.deliberate]. The host derives the
          request id from these fields with [Patchbay_fusion_receipt]; the
          engine names none, so there is one derivation. *)
      patch_id : string;
      authority : act_authority;
      preset : Patchbay_first_class.slug;
      graph : Fusion_seat_graph.t option;
      subject_key : string;
      revision_digest : string;
      envelope : Patchbay_signal.trigger_envelope;
      endpoints : cable_endpoints;
      cable_id : string;
    }

type state

type evidence_recipient = Public_input | Unregistered_recipient | Recipient of string

type addon_executor = Package_action of string | Webhook_action of string | Unverified_action
(** [Package_action] pins the Lane execution revision. [Webhook_action]
    holds only the private authority digest at selection.
    [Unverified_action] can reconcile an existing receipt but cannot acquire
    new authority, even if the installation later has a valid grant. *)

type addon_act_hold =
  | Authority_unverified
  | Authority_unavailable
  | Authority_changed
  | Worker_not_ready
  | Request_target_conflict
      (** The original operation already belongs to a different port or
          immutable input. Retrying this conflicting plan cannot authorize it. *)

type delivery_target =
  | Keeper of {
      name : string; wake : Patchbay_first_class.wake_mode; also_via : cable_ref list;
      active_via : cable_ref list; due_at : float option; evidence_recipient : evidence_recipient;
    }
  | Addon_refresh of { run_id : string; installation_id : string }
  | Addon_observation of { run_id : string; installation_id : string; instance_id : string }
  | Addon_act of {
      authority : act_authority; run_id : string; installation_id : string;
      action_id : string; request_id : string; revision_digest : string; executor : addon_executor;
    }
  | Fusion of { authority : act_authority; preset : Patchbay_first_class.slug; graph : Fusion_seat_graph.t option; revision_digest : string }

type delivery_status =
  | Ready
  | Addon_act_held of addon_act_hold
  | Receiver_refused of string
  | Awaiting_receipt of string
  | Outcome_unknown of string
      (** The receiver started the delivery and cannot tell whether it
          finished. Its answer will not change, so the row stays as the
          record of that and is not offered again. *)

type pending_delivery = private {
  id : int;
  planned_at : float;
  endpoints : cable_endpoints option;
  primary : cable_ref;
  event : Patchbay_signal.trigger_envelope;
  target : delivery_target;
  status : delivery_status;
}

type group_idle_check = {
  close_id : string;
  keeper : string;
  group : Patchbay_first_class.slug;
}
type source_owner = Owner_in_backlog | Owner_at_event of string option
type source_order =
  | Independent_source
  | Requested_addon_output
  | Commits_task of int
  | Commits_turn_task of { revision : int; turn_ref : string }
  | Follows_task of int
type pending_source = private {
  sequence : int;
  order : source_order;
  required_board : Board_work_ref.t list;
  required_measurements : Patchbay_causes.Measurement.t list;
  code_turn_ref : string option;
  idle_check : group_idle_check option;
  observed_at : float;
  owner : source_owner;
  envelope : Patchbay_signal.trigger_envelope;
}
val remember_task_output : state -> keeper_name:string -> task_id:string -> revision_digest:string -> state * bool
val idle_event_id : group_idle_check -> string
val pending_idle_checks : state -> pending_source list
val enqueue_idle_check : state -> group_idle_check -> now:float -> order:source_order ->
  required_board:Board_work_ref.t list -> required_measurements:Patchbay_causes.Measurement.t list ->
  code_turn_ref:string option -> Patchbay_signal.trigger_envelope -> state
val apply_closed_causes : state -> close_id:string -> Patchbay_signal.causal_root list -> state
val decide_idle_check : state -> expected:pending_source ->
  roster:group_roster option -> complete:bool -> state * dispatched_effect option
val measurement_witnesses : state -> Patchbay_causes.Measurement.t list
val settle_measurement : state -> (Patchbay_causes.Measurement.t * Patchbay_causes.Measurement.resolution) -> state
val board_witnesses : state -> Board_work_ref.t list
val resolve_board_witness : state -> Board_work_ref.t -> confirmed:bool -> state
(** Resolve the exact Board reference in pending events and parked code
    sources. A refusal removes only that reference and adds no work. *)

val enqueue_source : ?required_measurements:Patchbay_causes.Measurement.t list -> ?required_board:Board_work_ref.t list -> ?order:source_order -> ?code_turn_ref:string -> state -> now:float -> owner:source_owner -> Patchbay_signal.trigger_envelope -> state
(** [code_turn_ref] associates the observed roots of a code-producing invocation
    with its durable receiver reservations. A pending or acknowledged delivery
    counts only for its actual recipient and active cables. The invocation's
    close and pending source obligations determine the receipt lifetime. *)

val addon_observation_checkpoint : state -> instance_id:string -> (int * string) option
val enqueue_addon_observation : state -> instance_id:string -> sequence:int -> observed_at:float ->
  Patchbay_signal.trigger_envelope -> (state,string) result
(** Retain the exact native observation coordinates with an independent source. *)

val accept_addon_observation : state -> instance_id:string -> previous:int option -> sequence:int ->
  digest:string -> observed_at:float -> Patchbay_signal.trigger_envelope list -> (state,string) result
(** Transfer one binding commit and all of its named outputs in the same state write. *)

val accept_webhook_source : state -> previous:string option -> receipt:string -> observed_at:float ->
  Patchbay_signal.trigger_envelope -> (state, string) result
(** Transfer an immutable receipt into the real source FIFO in the same state
    change as its predecessor checkpoint. An absent checkpoint means this
    workspace has never accepted an authenticated webhook source. *)

val accept_task_input : state -> Patchbay_task_input.committed -> Patchbay_signal.trigger_envelope -> (state, string) result
(** Checkpoint creations separately so a blocked move can still be accepted
    after an unrelated creation. Neither stream can overwrite the other's
    pending acknowledgement or advance the other's routing watermark. *)

val first_source : state -> pending_source option
val first_ready_source : ?deferred:int list -> state -> pending_source option
val take_source : ?deferred:int list -> state -> int -> state option
(** Sources held for routing inputs or signed occurrence authority remain durable.
    Creation, moves and decisions keep their order per Task. Moves also
    keep their order within a turn. A move without a turn reference may
    belong to any turn by its actor. A dependent source waits for its own
    revision and earlier unscoped moves that may belong to that turn.
    Selection and removal use the same deferred set for this drain pass. *)

type goal_replay = New_event | Already_routed | Identity_conflict

val envelope_to_yojson : Patchbay_signal.trigger_envelope -> Yojson.Safe.t
val envelope_of_yojson : ctx:string -> Yojson.Safe.t -> (Patchbay_signal.trigger_envelope, string) result

val retain_goal_input : state -> event:Patchbay_signal.trigger_envelope -> Patchbay_goal_input.t -> (state,string) result
val retain_task_input : state -> event:Patchbay_signal.trigger_envelope -> Patchbay_task_input.evidence -> (state,string) result
val frozen_inputs_for_event : state -> event_id:string -> Patchbay_frozen_input.t list
val goal_inputs_for_event : state -> event_id:string -> Patchbay_goal_input.t list
(** Private custody for the last Goal checkpoint and live domain references.
    Never serialize these rows through envelope or wake codecs. *)
val goal_replay : state -> Patchbay_signal.trigger_envelope -> goal_replay
type schedule_wake = {
  primary_cable : cable_ref;
  other_cables : cable_ref list;
  active_cables : cable_ref list;
  wake_at : float;
}
(** Only the routing decision. The schedule owns the occurrence, message,
    recipient and reply address for as long as it can be retried or cancelled. *)
val schedule_wake_to_yojson : schedule_wake -> Yojson.Safe.t
val schedule_wake_of_yojson : Yojson.Safe.t -> (schedule_wake, string) result

type schedule_decision = Tick_only | Wake_scheduled_keeper of schedule_wake
val scheduled_inbox :
  due_for:(keeper_wake -> float option) -> keeper_name:string -> needs_reply:bool ->
  dispatched_effect list -> (schedule_decision * dispatched_effect list, string) result
(** An active schedule cable selects the original occurrence's inbox.
    Only passive effects are left for the ordinary Patchbay outbox. *)

val schedule_decision : state -> schedule_id:string -> occurrence_id:string -> schedule_decision option
val note_schedule_routed : state -> schedule_id:string -> occurrence_id:string -> schedule_decision -> state
(** Keep the last decision for each schedule. A replay of the same occurrence
    reuses its original cable even if the operator has since edited the patch. *)

val stage_deliveries :
  ?goal_event:Patchbay_signal.trigger_envelope -> ?recipient_for:(keeper_wake -> evidence_recipient) ->
  ?addon_executor_for:(run_id:string -> installation_id:string -> action_id:string -> addon_executor) ->
  now:float ->
  due_for:(keeper_wake -> float option) ->
  state -> dispatched_effect list -> state * pending_delivery list
(** Allocate an identity and freeze the recipient, executor and timing of each
    external delivery. An Act without a selection remains unverified. A
    repeated request ID can only recover the same port and input. *)

val keeper_offer : pending_delivery -> (float Patchbay_wake_laws.Delivery.offer, string) result
(** Recover the original Keeper handoff from the frozen plan. Reject non-Keeper
    targets and inconsistent routes, timing or activity before any handoff. *)

val check_delivery : pending_delivery -> (unit, string) result
(** Validate a staged or decoded outbox entry before accepting the state. *)

(** Live producer custody: retain/enqueue atomically, record staged receiver IDs
    with routing, and release only after their durable ACK and producer ACK. *)
val retain_terminal_source : ?subject_inputs:Patchbay_frozen_input.t list ->
  state -> now:float -> Patchbay_signal.trigger_envelope -> (state,string) result
val note_terminal_source_routed : state -> event:Patchbay_signal.trigger_envelope -> deliveries:pending_delivery list -> state
val terminal_source_deliveries : state -> event_id:string -> pending_delivery list
val terminal_source_ready : state -> event_id:string -> bool

val ready_terminal_source : state -> event_id:string -> Patchbay_signal.trigger_envelope option
(** The exact routed event once its last receiver has acknowledged. *)

val ready_terminal_sources : ?delivery_id:int -> state -> Patchbay_signal.trigger_envelope list
(** Only routed sources whose complete receiver set has durably acknowledged.
    [delivery_id] limits the result to sources owning that actual receiver. *)

val forget_terminal_source : state -> event_id:string -> state

val pending_deliveries : state -> pending_delivery list
val find_delivery : state -> int -> pending_delivery option
val settle_delivery : state -> id:int -> delivery_status option -> state
(** [None] acknowledges custody by the receiver. *)

val reopen_refresh : state -> id:int -> state
(** Turn an observation request back into the refresh discovery it came
    from, for an instance that ended before the request ran. Any other row
    is left as it is. *)

val bind_refresh_instances : state -> id:int -> string list -> state * pending_delivery list
(** Replace one refresh discovery with a separate durable request for every
    selected live instance. Repeating the bind does not change its result. *)

val empty_state : state

type join_subject =
  | Referenced_subject of Patchbay_first_class.payload_ref_kind * string
  | Output_revision of { output_id : string; revision_digest : string }
  | Named_subject of string
  | Event_occurrence of { event_id : string; subject_key : string }

val subject_pointer :
  Patchbay_signal.trigger_envelope -> Patchbay_first_class.payload_ref option
(** The business pointer identifying [subject_key]. Typed correlation
    survives Fusion, Join and stall derivations independently of the
    payload refs that these producers publish to recipients. An action's
    own output is distinct from the optional subject it answered. *)

val input_matches_subject : Patchbay_signal.trigger_envelope -> Patchbay_frozen_input.t -> bool
(** An exact typed match to the original business subject and its revision. *)

val input_matches_event : Patchbay_signal.trigger_envelope -> Patchbay_frozen_input.t -> bool
(** A public reference or the private subject retained for a later action.
    A subject alone never adds a public reference to an envelope. *)

val join_subject : Patchbay_signal.trigger_envelope -> join_subject
(** Tasks and Goals keep their business identity across revisions. An
    Add-on output names a port, so only its specific revision and answers
    carrying that same pointer can fill a round together. A pulse without
    a reference can fill slots only while routing that occurrence. *)

val active_joins : state -> (string * string * string * string list) list
(** Patch, utility, subject label and arrived slots for each waiting subject. *)

val join_progress :
  patches:Patchbay_toml.patch_doc list ->
  state ->
  patch_id:string ->
  utility_id:Patchbay_first_class.slug ->
  subject:join_subject ->
  int * int
(** Return [(arrived_slots, total_declared_slots)] for a [Join] barrier in the
    enabled patch [patch_id] on [subject]. Returns [(0, 0)] when [patch_id]
    is absent or disabled, or when [utility_id] is not a declared [Join] in
    that patch. *)

val group_inbox :
  state -> group_id:Patchbay_first_class.slug -> group_inbox_item list
(** Oldest-first view of durable pending items awaiting an idle eligible member
    of [group_id]. *)

val last_sample_hold_digest :
  state ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  string option
(** The latest envelope revision dispatched for this subject across all Goal
    phases, or [None] before its first dispatch. An active wake can follow a
    causal root and still establish the revision for an independent resubmission.
    Routing retains each Goal phase separately. *)

val wake_target_kind :
  Patchbay_first_class.module_addr -> Patchbay_wake_laws.target_kind
(** The [target_kind] the wake decision table needs for a cable's target:
    [Turn_bearing] for [Mod_keeper]/[Mod_group], [Turnless] for
    [Mod_addon]/[Mod_fusion]. Other targets have no Sample & Hold call site and
    answer [Turn_bearing]. *)

val wake_mode_of_cable :
  Patchbay_signal.cable -> Patchbay_wake_laws.wake_mode
(** The extracted [wake_mode] for a cable, so callers and tests compare the
    engine's classifier with [Patchbay_wake_laws] instead of restating it. *)

val cable_last_activity :
  state ->
  patch_id:string ->
  cable_id:string ->
  (string * string * float option) option
(** Return [Some (subject_key, digest, fired_at)] for the most recent actual
    dispatch on [(patch_id, cable_id)], or [None] when the cable has never
    dispatched (blocked, filtered-out, excluded, understaffed, or Sample & Hold
    suppressed attempts are not recorded). The record may belong to an earlier
    wiring of the same cable id; {!cable_activity_on_wiring} tells them apart. *)

type cable_activity_reading =
  | Activity_unrecorded  (** No dispatch was ever recorded under this id. *)
  | Activity_on_wiring of {
      subject_key : string;
      digest : string;
      fired_at : float option;
    }
      (** The latest record was made over the cable's current jack pair, or
          was read from a state that predates kept jack pairs. *)
  | Activity_on_other_wiring
      (** The id has a record, but it was made over another jack pair: the
          cable was rewired under the same id since. *)

val cable_activity_on_wiring :
  state -> patch_id:string -> cable:Patchbay_signal.cable ->
  cable_activity_reading
(** The activity of [cable] as it is wired now. A routed input records the
    jack pair it travelled. A queued group input taken after a rewire keeps
    its original pair and leaves the new wiring's record in place. *)

val heard_at :
  rosters:group_roster list ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_first_class.module_addr list
(** Ordered deduplicated module addresses where [trigger_envelope] is heard
    ([RFC-patchbay-stages-first-class-modules-across-bays] §2.2). *)

val has_matching_source :
  ?require_membership:(group_id:Patchbay_first_class.slug -> Patchbay_signal.trigger_envelope -> unit) ->
  patches:Patchbay_toml.patch_doc list ->
  eval_gate:(Patchbay_signal.gate_condition -> bool) ->
  rosters:group_roster list ->
  Patchbay_signal.trigger_envelope -> bool

val step_trigger :
  ?require_membership:(group_id:Patchbay_first_class.slug -> Patchbay_signal.trigger_envelope -> unit) ->
  ?require_roster:(Patchbay_first_class.slug -> unit) ->
  patches:Patchbay_toml.patch_doc list ->
  eval_gate:(Patchbay_signal.gate_condition -> bool) ->
  rosters:group_roster list ->
  owner_of_subject:(subject_key:string -> string option) ->
  ?now_unix:float ->
  state ->
  Patchbay_signal.trigger_envelope ->
  state * dispatched_effect list
(** Optional completeness checks run only when the actual route reads a group
    alias or recipient set. They must use preloaded data and perform no I/O; a
    refusal must abort the caller's state commit, leaving the source in custody.
    Deterministically route an incoming [trigger_envelope] across all enabled
    patches that have a unique [patch.id] among enabled patches and do not
    participate in a turnless cross-patch SCC (defense in depth via
    {!Patchbay_first_class.validate_turnless_cycles}). Any enabled entries sharing a
    duplicate [patch.id] are excluded fail-closed so separate in-memory patch
    documents can never merge local utility namespaces, Join barriers, or Sample
    & Hold digests. Join barriers and Sample
    & Hold digests are scoped by [patch.id]. [Trigger_addon_act] and
    [Trigger_fusion_deliberate] are emitted only for patches carrying
    [operator_authority = true] (witnessed by [Operator_declared]). An active Keeper wake carrying only
    roots that already visited this cable and Keeper is held. Group dispatch
    considers each concrete recipient. A new committed root can cross the same
    cable. The target's [Out_stalled] fires on the transition into the held
    value. Add-on and Fusion cables hold and announce by subject revision
    even when successive inputs carry different roots. A Keeper or group
    carry has no active visit and cannot start the escape path. *)

val has_pending_group_inputs : state -> bool

val reconcile_group_inboxes :
  observed:state -> rosters:group_roster list -> unreadable_members:string list ->
  ?idle_group:Patchbay_first_class.slug -> now:float -> state -> state
(** Reconsider entries present before reading the roster. If every possible
    recipient has already consumed the root, retire its entry and stage the
    group's stall in the same state. Empty groups and passively carried
    inputs keep their pending entries. *)

val drain_group_on_member_idle :
  group_id:Patchbay_first_class.slug ->
  keeper_name:string ->
  ?now_unix:float ->
  state ->
  state * dispatched_effect option
(** When [keeper_name] in [group_id] transitions to [Member_idle], pop the
    oldest [group_inbox_item] whose [exclude_actor <> Some keeper_name] and
    return [Some (Wake_keeper _)]. When [?now_unix] is [Some ts], updates
    {!cable_last_activity} for [(item.patch_id, item.cable_id)] to [Some ts];
    otherwise preserves existing activity unchanged. The item keeps the jack
    pair it was routed over; when the cable id already records another pair,
    that record is kept and the taken item records nothing. *)

val state_version : int
(** The [version] {!state_to_yojson} writes and the only one
    {!state_of_yojson} reads. A state file with another version is an [Error]:
    no older layout is read. *)

val state_to_yojson : state -> Yojson.Safe.t
val state_of_yojson : Yojson.Safe.t -> (state, string) result
(** Recorded endpoints must form a valid pair. A group inbox must belong to
    that group and a direct recipient must match the saved destination. *)

type pending_code_source = {
  source_event_id : string;
  required_task : int option;
  required_board : Board_work_ref.t list;
  required_measurements : Patchbay_causes.Measurement.t list;
  observed_at : float;
  envelope : Patchbay_signal.trigger_envelope;
  source : Patchbay_code_obligation.t;
}
val pending_code_sources : state -> pending_code_source list
val park_code_source : state -> pending_code_source -> state
val remove_code_source : state -> source_event_id:string -> state
val find_code_source : state -> source_event_id:string -> pending_code_source option
