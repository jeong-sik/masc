(** Pure deterministic routing engine for the unified MASC modular patchbay:
    - 1:N async [Tap Out] routing across enabled patches
    - Stateful [Join] barriers with observable [[k/n]] progress
    - [Gate] (VCA) and [Switch] utility evaluation
    - 4 polyphonic Group [In] jacks ([dispatch_one] + durable work-stealing
      inbox, [route_owner], [broadcast], [quorum:k]) with [exclude_actor]
    - Sample & Hold wake guard: one check when a cable delivers, decided by
      {!Patchbay_wake_laws} through {!Patchbay_wake_guard}, with [out.stalled]
      once per held value and no numeric hop cap
    - Strict JSON state serialization ([state_to_yojson] / [state_of_yojson]). *)

type member_status =
  | Member_idle
  | Member_busy

type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
}

(** A cable an effect came from. *)
type cable_source = {
  patch_id : string;
  cable_id : string;
  from_jack : Patchbay_first_class.out_jack;
      (** The jack [cable_id] leaves. It names the module the cable listens
          to, which can differ from the envelope's [source]: a cable from
          [group:builders.out.task_submitted] carries a member Keeper's
          submission. *)
}

(** One envelope waiting in a group inbox. A group holds one item per
    envelope: a second cable that queues the same envelope joins the item, so
    no member takes it twice. Its id is {!inbox_item_id} of its group and its
    envelope, never stored. *)
type group_inbox_item = {
  group_id : Patchbay_first_class.slug;
  envelope : Patchbay_signal.trigger_envelope;
  wake : Patchbay_first_class.wake_mode;
      (** The most urgent wake among the cables that queued it. *)
  exclude_actor : string option;
      (** The sender, when any cable that queued it leaves the sender out. *)
  sources : cable_source * cable_source list;
      (** Every cable that queued it, in the order they did. *)
}

(** A wake for one Keeper and every cable it came from. A step wakes a Keeper
    once per envelope: cables that wake the same Keeper with the same envelope
    are merged into one wake with the most urgent mode. *)
type keeper_wake = {
  keeper_name : string;
  wake : Patchbay_first_class.wake_mode;
  envelope : Patchbay_signal.trigger_envelope;
  sources : cable_source * cable_source list;
      (** Every cable that made the wake, in the order the step met them. *)
}

type act_authority =
  | Operator_declared

type dispatched_effect =
  | Wake_keeper of keeper_wake
  | Enqueued_group_inbox of group_inbox_item
  | Announce_stall of {
      envelope : Patchbay_signal.trigger_envelope;
          (** The [Patch_stalled] notice. Its [event_id] is read from the
              patch, the stalled module, the subject, the held value and the
              envelope that met the block. *)
      stalled : cable_source * cable_source list;
          (** Every cable this notice announces, in the order the step met
              them. *)
    }
  | Emit_derived_trigger of Patchbay_signal.trigger_envelope
      (** A Join released: the [Barrier_released] envelope, whose [event_id]
          is read from the patch, the Join, the subject and the envelopes that
          arrived. *)
  | Quorum_understaffed of {
      group_id : Patchbay_first_class.slug;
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
  | Trigger_fusion_deliberate of {
      (** A cable woke [fusion:<preset>.in.deliberate]. The host derives the
          request id from these fields with [Patchbay_fusion_receipt]; the
          engine names none, so there is one derivation. *)
      patch_id : string;
      authority : act_authority;
      preset : Patchbay_first_class.slug;
      subject_key : string;
      revision_digest : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
    }

type state

val empty_state : state

val join_progress :
  patches:Patchbay_toml.patch_doc list ->
  state ->
  patch_id:string ->
  utility_id:Patchbay_first_class.slug ->
  subject_key:string ->
  int * int
(** Return [(arrived_slots, total_declared_slots)] for a [Join] barrier in the
    enabled patch [patch_id] on [subject_key]. Returns [(0, 0)] when [patch_id]
    is absent or disabled, or when [utility_id] is not a declared [Join] in
    that patch. *)

val group_inbox :
  state -> group_id:Patchbay_first_class.slug -> group_inbox_item list
(** Oldest-first view of durable pending items awaiting an idle eligible member
    of [group_id]. *)

val inbox_item_id : group_id:Patchbay_first_class.slug -> event_id:string -> string
(** The id of the item [group_id] holds for the envelope [event_id]. It is
    read from the two each time and the state file does not keep it, so no
    item can carry another item's id, and a state that lost its items cannot
    give the id to another item. *)

val last_sample_hold_digest :
  state ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  actor:string option ->
  string option
(** The value last delivered on [(patch_id, cable_id, subject_key, actor)]:
    what {!step_trigger} compares the next envelope from [actor] on that
    cable and subject with. *)

val record_progress :
  state ->
  keeper_name:string ->
  kind:Patchbay_progress.kind ->
  ref_id:string ->
  content_digest:string ->
  (state * Patchbay_wake_laws.progress_step, string) result
(** Count what [keeper_name] left behind ({!Patchbay_progress.record}). Only
    the progress part of the state changes: nothing is routed. *)

val forget_task_progress : state -> task_id:string -> state
(** The Task ended or is gone: drop the content kept for it, so the kept
    content stays bounded by the open Tasks. *)

val cable_last_activity :
  state ->
  patch_id:string ->
  cable_id:string ->
  (string * string * float option) option
(** Return [Some (subject_key, digest, fired_at)] for the most recent actual
    dispatch on [(patch_id, cable_id)], or [None] when the cable has never
    dispatched (blocked, filtered-out, excluded, understaffed, or Sample & Hold
    suppressed attempts are not recorded). *)

val heard_at :
  rosters:group_roster list ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_first_class.module_addr list
(** Ordered deduplicated module addresses where [trigger_envelope] is heard
    ([RFC-patchbay-stages-first-class-modules-across-bays] §2.2). *)

val step_trigger :
  patches:Patchbay_toml.patch_doc list ->
  eval_gate:(Patchbay_signal.gate_condition -> bool) ->
  rosters:group_roster list ->
  owner_of_subject:(subject_key:string -> string option) ->
  wakes:Patchbay_wake_guard.wake_fates ->
  ?now_unix:float ->
  state ->
  Patchbay_signal.trigger_envelope ->
  state * dispatched_effect list
(** Deterministically route an incoming [trigger_envelope] across all enabled
    patches that have a unique [patch.id] among enabled patches and do not
    participate in a turnless cross-patch SCC (defense in depth via
    {!Patchbay_first_class.validate_turnless_cycles}). Any enabled entries
    sharing a duplicate [patch.id] are excluded fail-closed so separate
    in-memory patch documents can never merge local utility namespaces, Join
    barriers, or Sample & Hold values. [Trigger_addon_act] and
    [Trigger_fusion_deliberate] are emitted only for patches carrying
    [operator_authority = true] (witnessed by [Operator_declared]).

    Before a cable delivers a non-[Patch_stalled] envelope, it asks
    {!Patchbay_wake_laws.decide}
    ([RFC-a-patch-cable-connects-named-jacks-across-modules] §6.2):
    - into a Keeper or a Group the cable compares the envelope's origin with
      the target's progress ({!Patchbay_wake_guard.turn_bearing_value}); a
      blocked cable emits [Patch_stalled] from the target module;
    - into an Add-on or a Fusion it compares the envelope's revision digest; a
      blocked cable emits [Patch_stalled] from the module the cable leaves
      (the owner of its [from] jack);
    - a cable announces a stall once per held value, a [carry] cable never;
    - a cable compares and remembers per subject and per sender (the
      envelope's [actor]): without progress it delivers once for each sender;
    - a Keeper or Group cable whose delivered wake on the same subject and
      sender still waits sends nothing ({!Patchbay_wake_guard.pending}). The
      step asks [wakes] for that. A wake the step itself sends waits for the
      rest of the step, whatever [wakes] says.

    The step wakes each Keeper once per envelope and announces each stall
    once; the effect names every cable that made it ({!keeper_wake},
    [Announce_stall]).

    A routing into a group first hands each idle member the oldest inbox item
    it may take, as its idle drain would have, so an item queued on a roster
    read before that drain does not wait for good. A [dispatch_one] or
    [route_owner] cable with no eligible member delivers nothing, as a
    [broadcast] cable does.

    A group remembers the Task and Goal refs its members were woken with, by
    a group cable or by an inbox item handed to them, one pointer per kind and
    id ({!Patchbay_signal.work_refs}). The group's [all_idle] envelope carries
    them as its refs, and the next round starts empty. Its origin stays the group's progress
    ({!Patchbay_wake_guard.origin}).

    Incoming or re-injected [Patch_stalled] envelopes are routed strictly with
    [stalled_only = true] and [allow_stall_route = false], so they match only
    [Out_stalled] cables (never [Out_all]) and cannot cascade further
    stalls. *)

val drain_group_on_member_idle :
  group_id:Patchbay_first_class.slug ->
  keeper_name:string ->
  wakes:Patchbay_wake_guard.wake_fates ->
  ?now_unix:float ->
  state ->
  state * dispatched_effect option
(** When [keeper_name] in [group_id] transitions to [Member_idle], pop the
    oldest [group_inbox_item] whose [exclude_actor <> Some keeper_name] and
    whose envelope [wakes] knows no wake of [keeper_name] for, and return
    [Some (Wake_keeper _)]. Every cable whose delivered wake waited on the
    item now waits on a turn of [keeper_name], and the group remembers the
    item's Task and Goal refs for its next [all_idle] ({!step_trigger}). When [?now_unix] is [Some ts],
    updates {!cable_last_activity} of each of the item's cables to [Some ts];
    otherwise preserves existing activity unchanged. *)

val state_version : int
(** The [version] {!state_to_yojson} writes and the only one
    {!state_of_yojson} reads. A state file with another version is an [Error]:
    no older layout is read. *)

val state_file_name : string
(** The state file's name under the config root: [patchbay-state.json]. The
    runtime writes it, and the rack and [validate-stores] read it. *)

val state_to_yojson : state -> Yojson.Safe.t
val state_of_yojson : Yojson.Safe.t -> (state, string) result
