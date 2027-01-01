(** Pure deterministic routing engine for the unified MASC modular patchbay:
    - 1:N async [Tap Out] routing across enabled patches
    - 4 polyphonic Group [In] jacks ([dispatch_one], [route_owner],
      [broadcast], [quorum:<n>]) with [exclude_actor]
    - a condition on a cable ([gate]) and the Gate and Switch utilities,
      which pass an event on within their patch

    The engine keeps nothing between events: each answer comes from the
    patches, the rosters and the event it is given. *)

type member_status = Patchbay_loop_laws.Roles.member_status =
  | Member_idle
      (** Running, with no open turn and no row waiting in its queue that
          opens one. *)
  | Member_busy
      (** Running, in a turn or with a row waiting that opens one. *)
  | Member_stopped
      (** A wake does not reach it now. One that is declared and not running
          keeps the row in its queue; one whose queue a shutdown closed
          refuses it. *)

(** The first row for each group supplies membership to hearing, delivery
    and the loop graph. A repeated name uses its first status in that row. *)
type group_roster = {
  group_id : Patchbay_first_class.slug;
  members : (string * member_status) list;
}

type act_authority =
  | Operator_declared

(** A cable, named with its patch: a cable id is unique within its patch
    only. [ref_ends] are the jacks it joined in this step. *)
type cable_ref = {
  ref_patch_id : string;
  ref_cable_id : string;
  ref_ends : Patchbay_signal.cable_ends;
}

(** The delivery a loop keeps back. *)
type loop_delivery =
  | Loop_wake of {
      keeper_name : string;
      wake : Patchbay_first_class.wake_mode;
    }
  | Loop_act of {
      run_id : string;
      installation_id : string;
      action_id : string;
    }
  | Loop_refresh of { run_id : string; installation_id : string }
  | Loop_walk of { walk_id : Patchbay_first_class.slug }

(** Why an assignment must wait for another reading. *)
type delivery_gap = Patchbay_loop_laws.Recipients.gap = Delivery_history | Membership | Sending_group

(** The durable receipt for one Keeper and the event being routed. *)
type prior_delivery = Patchbay_loop_laws.Recipients.receipt =
  | Receipt_found
  | Receipt_absent
  | Receipt_unread

(** What a condition answers as things stand when an event is routed. *)
type gate_reading = Patchbay_loop_laws.Cable.gate =
  | Gate_opens
  | Gate_shuts
  | Gate_unread
      (** A record the condition asks about could not be read. *)

(** Why a patch's row did not reach a Keeper: the admission law
    ({!Patchbay_loop_laws.Recipients.admission}) waits for a reading or
    withholds it for a reason. *)
type held =
  | Awaits_reading  (** The Keeper's or the patch owner's record was not read. *)
  | Withheld of Patchbay_loop_laws.Recipients.withhold

(** Every effect names its cable three ways: [patch_id], [cable_id] and
    [ends], the two jacks the cable joined when it carried the event. An id
    alone does not say which cable it was: an end can be moved under the same
    id, and a removed cable's id can be given to a new one. *)
type dispatched_effect =
  | Wake_keeper of {
      keeper_name : string;
      wake : Patchbay_first_class.wake_mode;
      envelope : Patchbay_signal.trigger_envelope;
      patch_id : string;
      cable_id : string;
          (** The cable whose wake this is: the most urgent of the cables
              that carried the event to the Keeper in this step, and the
              first of those. *)
      ends : Patchbay_signal.cable_ends;
      also_via : cable_ref list;
          (** The other cables that carried the same event to the same Keeper
              in this step. They merged into this one wake and add no row of
              their own. *)
      operator_authority : bool;
          (** The cable's patch vouched for this Keeper's turn
              ({!Patchbay_loop_laws.Recipients.admission}): an operator patch
              does, and so does a person's patch at that person's own Keeper.
              When several cables to one Keeper merge into one wake, it is
              true if any of them vouched. The queue row keeps it as
              [pe_receiver_admitted]. *)
    }
  | Withheld_from_keeper of {
      (** This cable's patch is not admitted at [keeper_name]
          ({!Patchbay_loop_laws.Recipients.admission} with [step_trigger]'s
          [receiver]): it waits for a reading or is withheld. Nothing is
          delivered to it. Named
          for a cable into the Keeper's inbox, for each such member of a
          [broadcast], for the subject's owner at [route_owner], and for the
          member an event would have gone to when a group has only such
          members. *)
      keeper_name : string;
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      wake : Patchbay_first_class.wake_mode;
      envelope : Patchbay_signal.trigger_envelope;
      held : held;
    }
  | Withheld_goal_links_unread of {
      (** The cable needs an unread Task or group link to a Goal to decide
          whether this event passes. Nothing is delivered
          at the cable's [to_end]. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_no_member of {
      (** The event rang a cable into a group jack, and the group has no
          member the cable reaches. Nothing is delivered at the cable's [to_end]. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_loop of {
      (** The event is a turn's end or a group falling idle, which follow a
          turn with nobody choosing them, and the delivery [held] would
          start work whose end leads back to that turn
          ({!Patchbay_loop.leads_back}). Nothing is delivered. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      held : loop_delivery;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_quorum_short of {
      (** The event rang a cable into a group's [quorum:<required>] jack and
          only [available] members can take it: the ones that take rows from
          the patch, without the event's actor when the cable sets
          [exclude_actor]. Nothing is delivered at the cable's [to_end]. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      required : int;
      available : int;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_delivery_unread of {
      (** An incomplete roster could satisfy the request on recovery,
          or an unread receipt could cause duplicate delivery. *)
      gap : delivery_gap;
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_gate_unread of {
      (** The event reached a cable whose [gate] could not be decided, or a
          cable into a Gate whose condition could not: a record the
          condition asks about was not read. Nothing is delivered through
          the cable. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Withheld_gate_shut of {
      (** The event reached a cable whose [gate] is shut as things stand, or
          a cable into a Gate whose condition is. The cable's filter reads
          the event, so the event was the cable's to carry. Nothing is
          delivered through the cable, and nothing holds the event for when
          the condition opens. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Passed_on of {
      (** The event went on through a cable into a Gate that is open, or
          into a Switch one of whose branches reads it. The utility takes
          nothing itself: what the cables that leave it deliver has effects
          of its own. *)
      patch_id : string;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
      envelope : Patchbay_signal.trigger_envelope;
    }
  | Trigger_addon_refresh of {
      patch_id : string;
      authority : Patchbay_toml.authority;
          (** Whose patch the cable is in. Any patch may refresh an add-on, so
              the host judges which ones this patch reaches. *)
      run_id : string;
      installation_id : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }
  | Trigger_addon_act of {
      (** [request_id] names this event through this cable. The same event
          names the same request again; the same state reached by a later
          event names another, so the action runs again. [revision_digest]
          is the state the event pointed at. *)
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
      ends : Patchbay_signal.cable_ends;
    }
  | Trigger_panel_deliberate of {
      (** A cable woke [panel:<preset>.in.deliberate]. The host derives the
          request id from these fields and the envelope's event id with
          [Patchbay_panel_receipt]; the engine names none, so there is one
          derivation. [wiring] holds the seats and cables of the patch
          that heard this event. *)
      patch_id : string;
      authority : act_authority;
      wiring : Patchbay_panel_wiring.t;
      subject_key : string;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }
  | Trigger_patch_walk of {
      (** A cable woke [walk:<id>.in.run]. [walk] is the declaration of
          [patch_id], which carries operator authority, and [reviewer] the
          walk that reviews its answers, as the same patch declares it at
          this step. Two cables that bring one event into one walk give two
          of these; the walk's receipt names no cable, so the host runs the
          walk once. *)
      patch_id : string;
      authority : act_authority;
      walk : Patchbay_walks.walk;
      reviewer : Patchbay_walks.reviewer;
      envelope : Patchbay_signal.trigger_envelope;
      cable_id : string;
      ends : Patchbay_signal.cable_ends;
    }

val steering_output :
  wake:Patchbay_first_class.wake_mode ->
  Patchbay_signal.trigger_envelope ->
  (string * string) option
(** The add-on installation and output a [steer] delivery of the envelope
    shows a running turn: [Some] when [wake] is [Wake_steer] and the envelope
    is an add-on's committed reading. [None] for every other wake and event,
    and such a delivery wakes as [Wake_now] does. *)

val heard_at :
  rosters:group_roster list ->
  Patchbay_signal.trigger_envelope ->
  Patchbay_first_class.module_addr list
(** Ordered deduplicated module addresses where [trigger_envelope] is heard. *)

type skip_reason =
  | Actor_excluded
  | Goal_mismatch
  | Tool_mismatch
  | Reference_missing
  | Filter_mismatch
  | Branch_mismatch

type preview = {
  effects : dispatched_effect list;
  skipped : (string * skip_reason) list;
}

type 'result routing_step =
  patches:Patchbay_toml.patch_doc list ->
  rosters:group_roster list ->
  owner_of_subject:(subject_key:string -> string option) ->
  eval_gate:(assuming:(Patchbay_first_class.slug * string) option ->
             Patchbay_signal.gate_condition -> gate_reading) ->
  ?receiver:(string -> string Patchbay_loop_laws.Recipients.receiver) ->
  ?owner_standing:(string -> Patchbay_loop_laws.Recipients.standing) ->
  ?prior_delivery:(string -> prior_delivery) ->
  ?unread_members:string list ->
  ?unread_aliases:string list ->
  ?source_unread:(Patchbay_first_class.slug -> string -> bool) ->
  ?keeper_absent:(string -> bool) ->
  ?group_scan:(Patchbay_first_class.slug -> string Patchbay_loop_laws.Roles.roster) ->
  ?group_goals:(Patchbay_first_class.slug -> Patchbay_signal.group_goals) ->
  ?goal_links:Patchbay_signal.goal_links ->
  Patchbay_signal.trigger_envelope ->
  'result

type step = dispatched_effect list routing_step

val preview_step : source:Patchbay_first_class.module_addr -> preview routing_step
(** Run [step_trigger] on one draft, also reporting cable ids skipped by
    actor exclusion, a filter or a Switch. Only report a path heard at the
    requested source. Probes of possible deliveries and unrelated sources
    never produce evidence. A skip is not a dispatch or a receipt. *)

val step_trigger : step
(** Deterministically route an incoming [trigger_envelope] across all enabled
    patches that have a unique [patch.id] among enabled patches and do not
    participate in a turnless cross-patch SCC or a cycle of utilities
    (defense in depth via {!Patchbay_first_class.validate_turnless_cycles}). Any enabled entries sharing a
    duplicate [patch.id] are excluded fail-closed. [Trigger_addon_act],
    [Trigger_panel_deliberate] and [Trigger_patch_walk] are emitted only for patches carrying
    [operator_authority = true] (witnessed by [Operator_declared]).

    Every cable the envelope matches delivers, whether or not the same
    subject and revision passed that cable before. The Keeper event queue
    takes one row per event id, so the same event reaches a Keeper once.

    A cable whose filter stops the event adds no effect: the event was not
    the cable's to carry. [eval_gate] answers a condition as things stand
    when the event is routed. [assuming] names the group and sender
    needed for a possible group source. It follows the event through
    utilities but cannot authorize delivery. A known filter rejection skips it.
    When a Goal link or source membership is unknown, a shut gate still
    rules out delivery. No missing fact alone can authorize a wake.
    A known source whose [gate] it answers [Gate_shuts] delivers
    nothing and answers [Withheld_gate_shut]. An unread gate answers
    [Withheld_gate_unread] only on a path with a possible receiver. The
    same restriction applies to missing source and Goal readings. The
    engine follows the filters and gates of utility outputs in this
    patch without looking up any delivery receipts. Required idle
    groups on that path and missing receiving seats draw from the same
    set of declarations. One file can meet both needs in its own group.
    A negated conjunction allows separate alternatives. When the
    designated owner is the only possible idle member, that alternative
    must respect its access restriction. [eval_gate] can be asked again
    about individual conditions and must give stable answers in a pass.
    A cable into a Gate's [in.trigger] delivers nothing itself.
    When [eval_gate] opens the
    Gate the cable answers [Passed_on], and the same event goes on through
    the cables that leave the Gate's [out.fire] in the same patch, each with
    its own filter and gate; a Gate that is shut or unread answers as a
    cable's [gate] does. A Switch sends the event on through
    [out.branch:<name>] for every branch whose filter reads it, and the cable
    into it answers [Passed_on] when one does and
    [Withheld_goal_links_unread] once when an undecided branch could
    still reach a receiver. An event no branch reads adds no effect.
    Every other effect names the cable that makes the delivery, the
    one into the receiver's jack. An event
    passes a utility once on a way. A cable into a panel seat delivers
    nothing: a seat only declares a preset's wiring.

    [receiver keeper] says whose Keeper [keeper] is: the operator's
    ([Open]), a person's ([Person]), one whose owner is disabled, or not
    read yet ([Unread]); absent, every Keeper is [Open]. [owner_standing]
    reads the standing of a patch's owner, and only for a patch that has
    an owner; absent, every owner is [Inactive]. {!Patchbay_loop_laws.Recipients.admission} decides from these
    and the patch's authority whether the patch's row reaches the Keeper.
    A cable of a patch that is not admitted into that Keeper's inbox
    answers [Withheld_from_keeper], with the verdict's reason in [held], and
    delivers nothing. In a group such a
    Keeper is no member for that patch. [dispatch_one] chooses among the
    others, and names the one it would have chosen when none of the others
    can take the event.
    [route_owner] names the subject's owner when the owner is such a Keeper,
    and tells no other member in its place. [broadcast] names each.

    A cable that names members ([Patchbay_signal.These_members]) reads the
    group as those members alone, at each of the group's jacks. What follows
    is said of the members the cable reads. A group with none of them answers
    [Withheld_no_member].

    A cable into a group's [dispatch_one] hands the event to one member. The
    members that can take it soonest come first: the idle ones, then the busy
    ones, then the stopped ones. In the first of these that has a member the
    members stand in name order, and [sha256 (event id)] modulo their number
    picks one. Events that arrive before a turn opens spread over the idle
    members, since a member with a row waiting that opens a turn is not idle.
    [prior_delivery keeper] checks the pending queue, transition
    outbox, panel claim and reaction ledger for this event. The default
    reports no prior delivery. A previously chosen member keeps its seat
    across changes in standing. If a receipt is unread and confirmed
    holders cannot fill the request, [Withheld_delivery_unread] leaves
    the cable for a retry. [unread_members] lists admitted Keepers whose
    declarations could not be read. They cannot receive this pass. A
    possible prior receipt from one of them also prevents a new assignment.
    [unread_aliases] are disputed identities with no file of their
    own. They cannot increase capacity. [source_unread] concerns only
    the sending group and the Keeper named by this event. If hearing a
    cable requires that Keeper in the sending group, the same missing
    declaration cannot fill a seat in another group.
    [group_scan] distinguishes an absent group, a listed group, a group
    awaiting its definition with a known list of declarations naming it,
    and a failed Keeper directory listing. [keeper_absent] rules out a
    retry for a direct receiver only when its file is definitively absent.
    A Keeper at which the patch's verdict is [Await] may still be
    admitted once it is read. When such Keepers could fill a short
    quorum, the source can retry. Broadcasts preserve the known destinations.
    [route_owner] waits for the named owner's missing declaration before
    falling back when a member could still receive. [exclude_actor] rules
    the actor out before this check. Actor and owner comparisons trim
    surrounding whitespace and leave the envelope intact. It delivers
    to the subject's owner when the owner is a
    member that takes rows from the patch, and picks as [dispatch_one] does
    when the subject has no owner in the group or [exclude_actor] left the
    owner out.
    [broadcast] delivers to every member. [quorum:<n>] delivers to [n]
    members, each once: the ones that already took the event first, then the
    ones that can take it soonest, and within one standing in name order
    turned by [sha256 (event id)]. With fewer than
    [n] possible recipients even after a complete reading the cable
    answers [Withheld_quorum_short] and delivers to none. A group known
    to have no member answers [Withheld_no_member].

    [group_goals] reads group declarations from this step's roster snapshot,
    including for filters inside a Switch. An omitted lookup is unread.
    [goal_links] is what the envelope's producer read of its Task's Goal
    links ({!Patchbay_producer.goal_links}); absent, it read them. When it
    did not, a cable whose filter asks for a Goal pointer answers
    [Withheld_goal_links_unread] if its source is known and its gate
    cannot already rule out delivery.

    A turn's end and a group falling idle are not chosen by a Keeper. A wake,
    an add-on action, an add-on's new reading or a walk that one of them would
    start
    answers [Withheld_loop] when the end of that work leads back to the turn
    that ended, under the rosters given. A return path must be able to
    wake its receivers under each patch's authority, with enough eligible
    members for any quorum it needs. [receiver] and [owner_standing] must
    give the same answer for a name throughout one step. The check is made for
    each cable and each Keeper it reaches: the other members of a [broadcast] are still told, and
    [dispatch_one] does not choose again. A patch is saved only when it
    closes no such loop ({!Patchbay_toml.save_atomic}); a roster that changes
    afterwards, or a file edited by hand, can close one.

    The end of a walk or panel reaches no cable here. Its host supplies the
    patch id to {!step_walk_end} or {!step_panel_end}. *)

val some_port_hears :
  patches:Patchbay_toml.patch_doc list ->
  Patchbay_signal.trigger_envelope ->
  bool
(** Whether a cable of an enabled patch leaves a port that rings for the
    envelope's fact. [false] means all three routing steps have
    no effect for these patches, whatever the rosters: a caller need not read
    them. [true] promises nothing: the jack may be another module's. *)

val walk_end_cables :
  patch:Patchbay_toml.patch_doc ->
  Patchbay_signal.trigger_envelope ->
  string list
(** The ids of the cables of [patch], in its order, that leave the jack of
    the walk the event came from for the port its fact names: the cables a
    walk's end can be sent through, before their filters and gates. None for
    an event of no walk. *)

val onward_cables : patch:Patchbay_toml.patch_doc -> string -> string list
(** The cable of [patch] with the given id, then every cable an event that
    takes it can go on through: past each Gate and Switch, the cables that
    leave it. Each once. None when the patch has no such cable. *)

val effect_cables : dispatched_effect -> string list
(** The cables an effect is written to: the one that carried the event to the
    receiver, and those that merged into its wake. Past a Gate or a Switch
    that is the last cable, and a walk's host finds the cable it sent the
    event through with {!onward_cables}. *)

val step_panel_end : patch_id:string -> step
(** A result from [panel:<preset>] reaches only cables in the patch named
    by the receipt, even when another patch uses the same preset name.
    A non-panel event or an absent or disabled patch sends nothing. *)

val step_walk_end : patch_id:string -> cable_ids:string list -> step
(** Routes an event a walk made through the cables [cable_ids] of the patch
    [patch_id], as {!step_trigger} routes a workspace event through every
    cable: each cable's filter, its gate, its delivery, and on through the
    Gates and Switches it reaches in that patch. It is one step, so wakes of
    one Keeper by several of the cables merge as {!step_trigger} merges them;
    a step per cable would leave the row with the wake of the cable that came
    first. The patch is chosen among the enabled patches {!step_trigger}
    would route through with [Patch_walk_laws.Fanout.on_patch]. A cable the
    patch does not have, or that does not leave the jack the event rings,
    sends nothing. Nothing at all when no such patch has the id or the event
    is not a walk's. *)
