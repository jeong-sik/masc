(** Whose walk it is: a Keeper's turn, a person's, a guest's, a fork's, a patch's or a one-shot call, and the name, account, seat, spare lane and tools that owner gives the walk. *)

(** Who a walk runs for.
    [Fleet_keeper_turn turn]: a fleet Keeper's turn. It comes back every
    cycle, so a failure it sees names the Keeper as the recorder
    ({!Runtime_candidate_backpressure.keeper_recorder}). An official CLI
    starts for it only on an account the access authorizes for that Keeper's
    turn ({!Runtime_account_access.Operator_keeper_turn}).
    [One_shot_walk]: a walk no cycle repeats, such as a completion review. It
    records no failed-attempt mark (timeout, 5xx, 529, network): a mark naming it
    would have no one to retry it, and would hold the candidate behind for
    every Keeper until something else dispatched it and got an answer. Its
    429 and 402 evidence is recorded as any walk's. An answer it receives
    still clears the candidate's evidence, whoever recorded it. An official CLI
    starts for it as an operator call ({!Runtime_account_access.Operator_call}). *)
type fleet_turn = { keeper_name : string  (** The Keeper, which is the name of its TOML. *) }

type person_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  ; channel : Authz_types.Channel.t
  ; stored_scope : Authz_types.Authorization_scope.t
  ; pat : Authz_types.Pat_binding.t
  }

(** A person's Keeper turn that a Slack guest of its owner opened (RFC
    connector-requests-and-human-approval §3.4). It is that
    Keeper's turn as {!Person_keeper_turn} is, but for three things: it asks
    for its accounts as {!Runtime_account_access.Guest_turn}, which runs only
    on the owner's own Runtime; a reading it makes on no Runtime asks the
    same way; and its principal is nobody, whatever the guest's link. *)
type person_guest_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  }

type fork_owner = { forked_keeper : string }
(** The operator Keeper whose fork this is. Made only inside
    {!Keeper_turn_driver.run_fork}, which starts [run_named] with no agent,
    checkpoint or continuation. *)

(** The walk [walk_id] that the patch [patch_id] declares, run once with the
    persona, lane and accounts of the operator Keeper [host]. Made only inside
    {!Keeper_turn_driver.run_patch_walk}, so the tools a patch walk carries are always the
    closures of its declaration. *)
type patch_walk_owner =
  { patch_id : string
  ; walk_id : Patchbay_first_class.slug
  ; host : string
  }

type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Person_keeper_guest_turn of person_guest_turn
  | Fork_walk of fork_owner
      (** A sessionless computation of a registered operator Keeper.
          The assignment and account belong to this Keeper. The request
          runs under its own name and base with all tools disabled. *)
  | Patch_walk of patch_walk_owner
      (** A sessionless walk a patch cable runs (RFC
          a-patch-cable-runs-a-named-keeper-walk §3.4). Like [Fork_walk] it
          asks for its accounts as its host's turn, keeps to the host's own
          assignment, records no failed-attempt mark and runs with
          [Native_none]. Unlike it, {!Keeper_turn_driver.run_named} keeps the [tools] and
          [agent_core_tools] it is given: the lookup closures of the walk's
          declaration. {!Keeper_turn_driver.run_named} refuses it on any input but
          [Keeper_request_source.Sessionless Patch_walk], and refuses that
          input to every other owner. *)
  | One_shot_walk

(** Whether the walk goes on into [\[runtime\].spare]: an operator Keeper's own
    turn does; a person's Keeper turn, a guest's turn of one, a fork walk, a
    patch walk and a one-shot walk keep to their assignment. *)
val spill_of_walk_owner : walk_owner -> Runtime.spill

val delivers_masc_tools : walk_owner -> Keeper_masc_tools.t -> bool
(** Whether {!Keeper_turn_driver.run_named} hands this walk the tools it was given, which were
    built for that set. A person's Keeper turn gets them only when the set is
    [Board_reads] and the request's scope has [read_state]. A turn that a
    guest of its owner opened has no scope and gets none. *)

val account_refused : Runtime_account_access.refusal -> Agent_core.Error.t
(** Converts an account authorization refusal to the non-rotating driver error. *)

val recorder : walk_owner -> Runtime_candidate_backpressure.recorder option
(** Who retries a candidate that failed in this walk: the Keeper the turn runs
    for. A fork walk, a patch walk and a one-shot walk never walk again, so a
    failed-attempt mark of theirs would have no one to retry it, and they
    leave none. *)

(** Whose walk orders the lane.
    [Fresh_walk_by recorder]: a fleet Keeper's turn without a deferred
    suffix. A failed attempt that Keeper recorded does not demote its
    candidate, so its next cycle dispatches the first such candidate again
    (normally the head) and the answer renews or clears the mark; without this
    the fallback kept answering and the head never came back until restart
    (#38174). Failed attempts other Keepers recorded still demote.
    [Every_mark_demotes]: a failed turn's deferred suffix, a rotation inside a
    walk, a fork or patch walk, or a one-shot walk. Every failed attempt
    demotes. *)
type walk_start = Runtime_candidate_standing.walk_start =
  | Fresh_walk_by of Runtime_candidate_backpressure.recorder
  | Every_mark_demotes

val fresh_walk_of : walk_owner -> walk_start

val keeper_name_of_walk_start : walk_start -> string option

val keeper_name_of_walk_owner : walk_owner -> string option

val account_request : walk_owner -> runtime_id:string -> Runtime_account_access.request

val with_walk_seat :
  walk_owner -> runtime:Runtime_instance.t -> has_remaining_candidates:bool ->
  on_busy:(Agent_core.Error.t -> 'a) -> (unit -> 'a) -> 'a

val reading_account_request :
  walk_owner -> keeper_name:string -> runtime_id:string -> Runtime_account_access.request

val walk_input_pairing :
  walk_owner -> Keeper_request_source.t -> (unit, Agent_core.Error.t) result
