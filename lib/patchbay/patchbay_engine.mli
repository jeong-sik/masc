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

(** Whether a roster's [members] are every member of its group. *)
type roster_reading =
  | Every_member_read
  | Members_unread of string
      (** Something that names the group's members could not be read: the
          group file, or a Keeper's declaration. A member may be missing
          from [members], so no one can say the group has no member that
          can take an item. *)

(** A group a Keeper declaration names, with the members that could be read.
    A group the rosters do not list has no group file, so no members. *)
type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
  reading : roster_reading;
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

(** A wake for one Keeper and every cable it came from. A Keeper holds an
    envelope through at most one wake: cables that reach a Keeper already
    holding the envelope join that wake, and a step merges the cables of one
    wake into one effect with the most urgent mode. *)
type keeper_wake = {
  keeper_name : string;
  wake : Patchbay_first_class.wake_mode;
  envelope : Patchbay_signal.trigger_envelope;
  wake_id : string;
      (** What the wake is known by ({!Patchbay_wake_guard.wake}): the
          envelope's [event_id] for a wake a cable sent, {!inbox_item_id} for
          a wake handed from a group inbox. The runtime names the wake's
          schedule after the Keeper and this id. *)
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

val with_unlisted_inbox_groups :
  reason:string -> group_roster list -> state -> group_roster list
(** [rosters] and, for every group whose inbox holds an item but that
    [rosters] does not list, a roster with no member read for [reason]. For
    when the group listing itself could not be read: a group left out is then
    not known to be gone. *)

val waiting_on_unread_rosters :
  rosters:group_roster list -> state -> (Patchbay_first_class.slug * string) list
(** The groups whose inbox holds an item and whose members could not all be
    read, with why. Their items stay: the engine drops an item no member can
    take only when it read every member. *)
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

val forget_deleted_task : state -> task_id:string -> state
(** A deleted Task: drop its progress rows and the compared values and sent
    wakes of every cable for it. *)

val forget_deleted_keeper : state -> keeper_name:string -> state
(** A deleted Keeper: drop its progress, and the compared values and sent
    wakes of every cable for envelopes it sent or that are about it. *)

val forget_task_progress : state -> task_id:string -> state
(** The Task ended: drop the content kept for it, one row for each Keeper
    that submitted or finished it. A Task that never ends keeps its rows. *)

val cable_last_activity :
  state ->
  patch_id:string ->
  cable_id:string ->
  (string * string * float option) option
(** Return [Some (subject_key, digest, fired_at)] for the most recent actual
    dispatch on [(patch_id, cable_id)], or [None] when the cable has never
    dispatched (blocked, filtered-out, excluded, understaffed, or Sample & Hold
    suppressed attempts are not recorded). *)

val cable_definition_digest : Patchbay_signal.cable -> string
(** The sha256 of every field of [cable] in a fixed order: id, jacks, wake
    mode, filter, [exclude_actor] and gate. Records of a cable are kept
    under it in the state's [cable_definitions]. *)

val forget_changed_cables :
  patches:Patchbay_toml.patch_doc list -> state -> state
(** [st] with every record of a cable that [patches] no longer hold as it
    was dropped: its last activity, its Sample & Hold values and its sent
    wakes. A cable is its patch id, its cable id and the digest of its
    definition (every field in a fixed order), so a cable that keeps its id
    but changes a field starts with no record, as does a patch and cable id
    pair that two patch files define differently. The result names the
    definitions of [patches]. {!step_trigger} does this first; a reader of a
    saved state does it before it shows a cable's records. *)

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

    A Keeper holds an envelope through at most one wake, from whichever
    cable or inbox: through a wake that waits or that a turn took. A cable
    that reaches a Keeper already holding the envelope sends no second wake;
    it waits on the one the Keeper holds it through, and a wake of this step
    takes the cable into its sources. The step announces each stall once;
    the effect names every cable that made it ({!keeper_wake},
    [Announce_stall]).

    A group gives an envelope to one member per [dispatch_one] delivery:
    when an eligible member already holds it, that member takes the delivery
    and no item is queued, so a second [dispatch_one] cable with the same
    envelope, or one behind a direct cable or a [broadcast], adds no second
    member. A [dispatch_one] or [route_owner] cable with no eligible member
    delivers nothing, as a [broadcast] cable does.

    A Keeper woken in the step, by any cable or inbox, counts as busy for the
    rest of it; a [carry] wake starts no turn and does not count. A routing
    into a group first lets each member still idle take its turn at the
    inbox, as its idle drain would have ({!drain_group_on_member_idle}), so an
    item queued on a roster read before that drain does not wait for good.

    A group remembers the Task and Goal refs of every envelope delivered into
    it, in the order they are routed, one pointer per kind and id
    ({!Patchbay_signal.work_refs}): a later revision of the same Task replaces
    the earlier. The group's [all_idle] envelope carries them as its refs,
    and the next round starts empty. Its origin stays the group's progress
    ({!Patchbay_wake_guard.origin}).

    Incoming or re-injected [Patch_stalled] envelopes are routed strictly with
    [stalled_only = true] and [allow_stall_route = false], so they match only
    [Out_stalled] cables (never [Out_all]) and cannot cascade further
    stalls. *)

val drain_group_on_member_idle :
  group_id:Patchbay_first_class.slug ->
  keeper_name:string ->
  rosters:group_roster list ->
  wakes:Patchbay_wake_guard.wake_fates ->
  ?now_unix:float ->
  state ->
  state * dispatched_effect list
(** [keeper_name] in [group_id] went idle: walk [group_id]'s inbox oldest
    first, passing over items that leave [keeper_name] out, until a turn is
    coming for [keeper_name].
    - An item whose envelope [keeper_name] already holds (through a wake that
      waits or that a turn took, from a cable or from any inbox of its groups
      in [rosters]) leaves the inbox into that wake. No wake is sent, and the
      walk goes on.
    - Any other item is handed to [keeper_name] as a [Wake_keeper] whose
      [wake_id] is the item's {!inbox_item_id}. A wake a cable sent with the
      same envelope that ended without a turn does not stand in its way, as
      its id differs. An earlier hand of the same item that ended without a
      turn does: the item was queued again, and the runtime sends no second
      wake under an id whose wake already ended.
    - A [carry] wake starts no turn, so [keeper_name] stays idle and the walk
      goes on after handing one. The walk stops after the first [now] or
      [at_tick] wake it hands. The result lists the wakes handed in order:
      any number of [carry] wakes, then at most one that starts a turn.

    So no item waits for a member that already has its envelope, or for an
    idle member that was handed only [carry] wakes. Every cable
    whose wake waited on an item that left now waits on the wake it left
    into. The group noted the item's refs when it was queued, so taking it
    notes nothing. When [?now_unix] is [Some ts], updates
    {!cable_last_activity} of each cable of the handed item to [Some ts];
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
