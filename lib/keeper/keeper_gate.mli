(** Non-hierarchical authorization boundary for Keeper external effects.

    The Gate receives an already-normalized, opaque operation identity and its
    complete concrete input. It never parses a command, tool name, provider,
    connector, or product-specific payload. *)

include module type of struct include Keeper_gate_types end

val auto_judge_resume_failure_code_to_string :
  auto_judge_resume_failure_code -> string

(** Mutable only to serialize consumption inside one Keeper cycle, or to hand
    one already consumed approval from Gate replay to the worker of a run it
    starts in the background ({!carry_committed_cycle_grant}). The durable
    Gate journal, not the wake event, owns the exact authorization. A match
    requires the same workspace, Keeper, opaque operation identity, and
    canonical complete input; provenance fields never become constraints. *)
type cycle_grant

val cycle_grant_of_resolution :
  Keeper_event_queue.hitl_resolution -> cycle_grant option

(** The grant of an approval that another process read. The Gate journal says
    whether it is still unspent, so making it twice authorizes nothing twice. *)
val cycle_grant_of_approval :
  approval_id:string -> channel:Keeper_continuation_channel.t -> cycle_grant

(** What {!cycle_grant_of_approval} takes. [None] when nothing of it is left to
    spend here, or when it was already spent for one run of this process. *)
val approval_of_cycle_grant :
  cycle_grant -> (string * Keeper_continuation_channel.t) option

(** Whether [grant] holds an unspent approval of exactly this request. Only a
    read: {!decide} matches the approval again when it spends it. A caller with
    long work before its effect asks this first, does the work and spends the
    approval last. An approval that cannot be read gives [false], and {!decide}
    reports the failure. *)
val cycle_grant_covers :
  cycle_grant ->
  base_path:string ->
  keeper_name:string ->
  operation:string ->
  input:Yojson.Safe.t ->
  bool

(** A call that needs no decision here starts after this: a write inside the
    Keeper's own tree, or a speak under a standing voice permission. When the
    host makes the call for an approval, the approval is spent first, so a
    restart does not start the call again. An approval that stands for a call
    of the Keeper is left alone. [Error] starts nothing. *)
val start_exempt :
  ?cycle_grant:cycle_grant ->
  base_path:string ->
  unit ->
  (unit, unavailable_reason) result

type carried_grant_refusal =
  | Carried_grant_already_consumed
  | Carried_grant_not_matching
  | Carried_grant_unavailable of unavailable_reason

val carried_grant_refusal_to_string : carried_grant_refusal -> string

(** Consume the approval behind [grant] now, for a run that starts later on
    another fiber. [Ok carried] only when this call committed the
    consumption: [carried] authorizes exactly one {!decide} whose request has
    the same workspace, Keeper, operation and input fingerprint, and that
    decision writes the allow audit. The consumption audit is written here and
    travels with [carried]. [grant] is spent once the approval is consumed,
    by this call or before it.

    An approval that was already consumed, or that does not match, gives
    [Error] and no grant: the caller must not start the run. A store error
    also gives [Error], after the same [Gate_grant_unavailable] audit
    {!decide} writes. The carried state lives in memory only; the approval
    journal's consumption and the audit rows are all that is written. *)
val carry_committed_cycle_grant :
  cycle_grant ->
  base_path:string ->
  keeper_name:string ->
  operation:string ->
  input:Yojson.Safe.t ->
  ?turn_id:int ->
  ?task_id:string ->
  unit ->
  (cycle_grant, carried_grant_refusal) result

val observed_refusal :
  refusal_kind:refusal_kind ->
  status:Unix.process_status ->
  stderr:string ->
  Keeper_approval_queue_rules_types.observed_refusal
(** What a refused observe run becomes on the approval row and in the
    keeper's deferred receipt: the refusal kind, the status, and the stderr
    tail bounded by
    [approval.judge_stderr_bytes]. The Gate applies it when it
    defers on {!Observed_refused}; the tool_execute runtime applies the same
    function so the keeper reads the same bytes the judge does. *)

(** Evaluate one exact external-effect request. [keeper_always_allow] is the
    explicit Keeper profile switch; it carries no inferred semantics. The
    public decision and retry/recovery boundaries canonicalize workspace inputs
    through [Config_dir_resolver], so [base_path] and [base_path/.masc] share
    the same pending owner, mode, exact rules and approval audit. Manual,
    Auto Judge, and invalid-mode outcomes enqueue durably and return without
    suspending the caller. Explicit Keeper/workspace Always Allow modes do not
    depend on the optional exact-rule store being readable. A supplied one-shot
    grant that cannot be consumed returns [Unavailable] without evaluating a
    second authorization path, so the durable grant remains single-use.
    The approval of a call that the host makes is spent here even when the
    input is no longer the approved one, before the changed call is judged as a
    new request. So no call of the host starts while its approval is unspent.

    A patch's tool cable answers in place of the mode for the calls it takes,
    whatever the mode is ({!Keeper_gate_cable}): the caller's fiber waits for
    the judge that the cable names. The one-shot grant, the Keeper profile
    switch and an exact Always Allow rule come before it. [Refused] is a call
    that the cable stopped.

    [observe] is the executor's box: a [tool_execute] caller that
    can run the request boxed passes it, every other caller omits it. The
    Gate calls it at exactly one point — Auto Judge mode, after the one-shot
    grant, both Always Allow switches, the exact rules and the observation
    tables have all declined — and only there. A recognized request requiring
    prior judgment also skips [observe]. An always-allowed keeper never pays
    a box run and a Manual workspace still sees every request.
    [intent=Request_effect] bypasses static/Observe shortcuts in Auto Judge
    mode, but never bypasses permission or grants permission itself.
    [Observed_result] is returned through source {!Observed_in_box}.
    [Observed_refused] always defers to the judge under every network mode
    (review 5192723206): the box's ack channel can only report the box
    failing to apply, never the payload being blocked after "A", so no
    refusal kind stands in for the route the keeper's own boundary
    forecloses — until a path can observe attempts, a shortcut here would
    key on the box not applying. [Observation_unavailable] always defers —
    no box could be built at all, which says nothing about what the request
    would have reached, network isolation included. *)
val decide :
  ?intent:Keeper_tool_execute_typed_input.intent ->
  ?cycle_grant:cycle_grant ->
  ?shell_ir:Masc_exec.Shell_ir.t ->
  ?observe:(unit -> observation) ->
  keeper_always_allow:bool ->
  request ->
  decision

type review_authority = Scoped_review_laws.standing = Eligible | Ineligible | Unverified

type review_refusal =
  | Wrong_operation
  | Approval_not_applicable
  | Authority_changed
  | Authority_unverified

val decide_review :
  ?cycle_grant:cycle_grant ->
  authorize:
    (answer:Keeper_approval_queue_grant.review_answer ->
     approved:Keeper_approval_queue_rules_types.pending_approval ->
     review_authority) ->
  request ->
  (decision, review_refusal) result
(** Only for a {!Keeper_gate_types.scoped_review}. With no grant, park a
    request for one decision, under every Gate mode. {!Judge_first} asks the
    Auto Judge and leaves the row to a person when the judge cannot decide;
    {!Person_only} waits for a person.
    Resubmission checks a matching unspent decision outside the queue lock.
    [Unverified] leaves an unspent decision available and returns
    [Authority_unverified] without asking again. Only [Ineligible] makes
    the matching decision obsolete. Close that decision without running the tool
    and request a new decision. A pending question remains a single question.
    A Keeper asking for itself without a channel receives its own wake.
    An explicitly unrouted request is refused. With a grant, bind the
    original Keeper, workspace and exact continuation
    route, then ask [authorize] to compare the approved question ([approved], with
    the request it was asked in as its [origin]) and answer with the live request. The callback runs outside
    locks before consumption and immediately before returning the effect.
    A refusal never creates another request. A grant spent before the second
    check stays spent even if that check refuses or cannot verify the effect. *)

(** {!decide} for an effect that leaves the workspace for an attached outside
    service. Identical evaluation — one-shot grants, the Keeper profile
    switch, and exact Always Allow rules all apply — except the mode comes
    from {!Keeper_gate_mode.read_external} instead of the workspace lane, so
    opening the workspace ([Always_allow]) does not open outside writes. A
    separate entry point rather than an optional lane argument: the last hole
    in this area was an optional gate parameter that compiled when omitted. *)
val decide_external_service :
  ?cycle_grant:cycle_grant ->
  keeper_always_allow:bool ->
  request ->
  decision

(** What {!decide} would answer for [request] in the workspace lane with
    [intent=Auto], no one-shot grant and no box to observe in, without acting
    on it: no audit receipt, no approval row, no Auto Judge start, no log of
    an exact-rule store problem. The order is {!decide}'s own (the Keeper
    profile switch, the workspace mode, an exact Always Allow rule, then the
    mode's own answer), computed by the same function. A tool cable is not
    asked: it is for the calls that a Keeper's own turn makes.
    [Would_be_unavailable] is the base path that does not resolve; {!decide}
    alone can also fail to enqueue. A caller that has no one to answer an
    approval, such as a patch walk, decides over this answer itself. *)
type standing =
  | Would_allow of authorization_source
  | Would_ask of deferred_reason
  | Would_be_unavailable of unavailable_reason

val standing : keeper_always_allow:bool -> request -> standing

(** Recover durable Auto Judge work for exactly one workspace. Each exact
    [(base_path, keeper_name)] owner activates up to its configured bounded
    concurrency, in durable sequence order. An oldest entry that is failed,
    quarantined, released, uncertain, judged [Require_human], or otherwise
    ineligible carries no such work and is passed over instead of held as a
    FIFO barrier. None of those states leaves itself, so treating them as a
    barrier starved every later same-owner entry for as long as the owner
    stayed in one: observed on 2026-07-28 holding 25 approvals across two
    Keepers, the oldest for 2416s, while every drive path kept firing. Entries
    that do carry work keep durable sequence order among themselves.
    Completion refills only that owner's available slots. Decisive output without an exact
    attempt identity is retained pending and recorded as a recovery failure.
    Completed exact output is first idempotently strict-rewritten with the same
    identity and summary; only [Keeper_approval_queue_result.Fsync_completed] permits
    Gate finalization. Visible unconfirmed or failed rewrites leave the approval
    pending and record a recovery failure. Dispatch-uncertain, released,
    released-recovery-required, restart-quarantined, and quarantined entries
    never enter automatic restart recovery. Failed judgments are never retried
    merely because a process restarted. An entry the judge may not take
    ({!Keeper_gate_auto_judge_queue.judge_takes}: the modes leave it to a
    person) is not a candidate: a person decides it, even when its judgment was
    produced before the mode changed. Every
    recovery candidate id has an explicit started, finalized, skipped, or
    failed outcome. *)
val resume_persisted_auto_judges :
  base_path:string -> auto_judge_resume_report

val auto_judge_entry_claimed :
  Keeper_approval_queue_rules_types.pending_approval -> bool
(** Whether this process holds the live in-memory admission for the entry.
    The set starts empty with the process, so an in-flight row without an
    admission is one a restart stranded. *)

val retry_blocked_auto_judge :
  base_path:string ->
  requested_by:string ->
  expected_input_hash:string ->
  expected_sequence:int ->
  expected_exact_attempt:Keeper_approval_queue_rules_types.exact_attempt_state ->
  expected_disposition:Keeper_approval_queue_rules_types.summary_attempt_disposition ->
  string ->
  (unit, string) result
(** Explicitly rearm one typed blocked Auto Judge summary. The configured Gate
    mode, authenticated workspace, non-blank operator identity, and exact
    approval row identity must all match. No cadence or restart hook calls it. *)

(** One typed failure per distinct cause of an operator retry. {!retry_blocked_auto_judge}
    renders these through {!auto_judge_retry_error_to_string}; HTTP surfaces consume the
    variants directly and map failure to status without matching on rendered text. *)
type auto_judge_retry_error =
  | Retry_mode_unreadable of string
      (** The workspace or owner mode store could not be read. *)
  | Retry_row_missing of string
      (** No pending approval carries this id in the workspace. *)
  | Retry_row_lookup_failed of Keeper_approval_queue_result.storage_error
      (** The pending row could not be read. *)
  | Retry_not_auto_judge of string
      (** A person answers the entry
          ({!Keeper_gate_auto_judge_queue.judge_takes}): its lane is not in
          auto_judge, or a patch handed it over. *)
  | Retry_not_blocked of string
      (** The CAS predicate did not hold: the row is not a blocked summary. *)
  | Retry_cas_rejected of Keeper_approval_queue_result.exact_attempt_error
      (** The exact-attempt CAS refused the write (identity or state). *)
  | Retry_drain_failed of string
      (** The reservation landed but the drain could not start the summary;
          the row was re-blocked durably with this operator detail. *)

val auto_judge_retry_error_to_string : auto_judge_retry_error -> string
(** The exact strings {!retry_blocked_auto_judge} has always returned, one
    render per constructor. *)

val retry_blocked_auto_judge_typed :
  base_path:string ->
  requested_by:string ->
  expected_input_hash:string ->
  expected_sequence:int ->
  expected_exact_attempt:Keeper_approval_queue_rules_types.exact_attempt_state ->
  expected_disposition:Keeper_approval_queue_rules_types.summary_attempt_disposition ->
  string ->
  (unit, auto_judge_retry_error) result
(** {!retry_blocked_auto_judge} without the string render: the same mode
    inspection, row lookup, exact CAS, drain, and durable re-block on failure,
    returning the typed failure instead. HTTP surfaces that translate failure
    into a status code call this one. *)

(** Why one owner's Auto Judge drain stopped without starting more work. *)
type auto_judge_drain_blocker =
  | Drain_owner_at_capacity of string list
      (** Active worker approval ids holding every owner slot. *)
  | Drain_entry_changed of string
  | Drain_entry_missing of string
  | Drain_start_failed of string * string  (** approval id, reason *)
  | Drain_mode_manual
  | Drain_mode_always_allow

(** One drained owner and the typed blocker its drain reported. *)
type auto_judge_owner_blocker =
  { keeper_name : string
  ; blocker : auto_judge_drain_blocker
  }

type auto_judge_owner_failure =
  { keeper_name : string
  ; approval_id : string option
  ; operator_detail : string
  }

type auto_judge_workspace_drain_report =
  { started_ids : string list
  ; failures : auto_judge_owner_failure list
  ; blockers : auto_judge_owner_blocker list
  }

type operator_recovery_report =
  { started_ids : string list
  ; queued : int
  ; failures : auto_judge_owner_failure list
  ; blockers : auto_judge_owner_blocker list
      (** Per-owner typed reason the drain stopped short, so an operator
          recovery that starts nothing still says which owner is blocked
          and why. *)
  }

(** After an explicit operator selection of Auto Judge, fill the bounded worker
    slots for each Keeper owner with eligible current-schema work in the workspace.
    Exact-bound entries remain operator-visible but are never reconstructed or
    reopened. *)
val request_operator_auto_judge_recovery :
  base_path:string -> (operator_recovery_report, string) result

val authorization_source_to_string : authorization_source -> string
val unavailable_reason_to_string : unavailable_reason -> string
val decision_to_yojson : decision -> Yojson.Safe.t

(** One-way tool-result projection for an already committed authorization.
    Existing producer metadata is preserved under [producer]; consumers must
    keep using the typed decision as the authorization authority. *)
val authorization_metadata
  :  ?producer_metadata:Yojson.Safe.t
  -> authorization
  -> Yojson.Safe.t

(** Log an already committed authorization whose tool then failed. A failed
    result's metadata is rendered into the model-visible failure text, so the
    Gate decision and its audit receipts are kept in the log instead of being
    attached to that result. Failed audit appends are additionally published
    at decision time ([allow]). *)
val observe_authorization_of_failed_result : authorization -> unit

val start_judge :
  base_path:string ->
  keeper_name:string ->
  tool_name:string ->
  approval_id:string ->
  deferred_reason ->
  (deferred_reason, Keeper_approval_queue_result.storage_error) result
(** Start the judge of a submitted request that waits for one, in the process
    that holds the queue. The answer is what the request waits for now: a person
    when no judge could start, which is recorded with the request. *)

module For_testing : sig
  type exact_completion =
    id:string ->
    input_hash:string ->
    sequence:int ->
    slot_id:string ->
    call_id:string ->
    plan_fingerprint:string ->
    request_body_sha256:string ->
    summary:Keeper_approval_queue_rules_types.hitl_context_summary ->
    ( Keeper_approval_queue_result.exact_attempt_transition
    , Keeper_approval_queue_result.exact_attempt_error )
      result

  val auto_judge_entry_ready :
    Keeper_approval_queue_rules_types.pending_approval -> bool

  val ready_auto_judges_for_owner :
    base_path:string ->
    keeper_name:string ->
    Keeper_approval_queue_rules_types.pending_approval list ->
    Keeper_approval_queue_rules_types.pending_approval list

  val claim_auto_judge : Keeper_approval_queue_rules_types.pending_approval -> bool
  val release_auto_judge : Keeper_approval_queue_rules_types.pending_approval -> unit

  val active_auto_judges_for_owner
    :  base_path:string
    -> keeper_name:string
    -> string list

  type owner_drain_outcome =
    { started_ids : string list
    ; failures : (string * string) list
    ; blocker : auto_judge_drain_blocker option
    }

  val drain_auto_judge_owners_with
    :  drain_owner:
         (base_path:string ->
          keeper_name:string ->
          (owner_drain_outcome, string) result)
    -> (string * string) list
    -> auto_judge_workspace_drain_report
  (** Drain every supplied workspace/Keeper owner even when an earlier owner
      fails, preserving successful starts, typed owner-local failures, and
      each owner's typed drain blocker. *)

  type hitl_worker_spawner =
    sw:Eio.Switch.t ->
    entry:Keeper_approval_queue_rules_types.pending_approval ->
    on_summary:(Keeper_approval_queue_rules_types.hitl_context_summary -> unit) ->
    on_finish:(Hitl_summary_worker.finish_outcome -> unit) ->
    unit ->
    (Hitl_summary_worker.spawn_outcome, string) result

  val spawn_auto_judge_entry_with_worker
    :  spawn_worker:hitl_worker_spawner
    -> Keeper_approval_queue_rules_types.pending_approval
    -> (bool, string) result
  (** Run the production atomic claim, active-owner lifecycle, cleanup, and
      conclusive-only drain with only the worker spawner injected. *)

  val spawn_auto_judge_entry_with_detached_worker
    :  spawn_worker:hitl_worker_spawner
    -> Keeper_approval_queue_rules_types.pending_approval
    -> (bool, string) result
  (** Run the production server-root launcher with only the worker spawner
      injected. The worker-start path survives the submitting Keeper turn. *)

  val resume_persisted_auto_judges_with_exact_completion :
    complete_summary_exact_attempt:exact_completion ->
    base_path:string ->
    auto_judge_resume_report
end
