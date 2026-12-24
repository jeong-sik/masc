(** Sole-writer SQLite storage for Keeper chat operations.
    [sequence] is the current queue position; [created_at] is the admission time. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

type t

type error =
  | Invalid_input of string
  | Unknown_operation of Operation.Operation_id.t
  | Not_queued of Operation.Operation_id.t
  | Not_running of Operation.Operation_id.t
  | Idempotency_conflict of Operation.Operation_id.t
  | Store_unavailable of string
  | Integrity_error of string
  | Native_call_unsettled
      (** The operation's native call blocks this change: it is still active
          without a terminal disposition, or it holds an unknown-effect receipt
          that cannot complete or resume. The store is intact. An active call
          is settled by recording its disposition; an unknown-effect receipt
          allows only a failed or cancelled settlement. *)

type admission =
  | Accepted of Operation.t
  | Existing of Operation.t

type inventory =
  { queued_count : int
  ; oldest_queued_created_at : float option
      (** [created_at] of the oldest operation counted in [queued_count];
          [None] exactly when that count is zero. *)
  ; running_operation_id : Operation.Operation_id.t option
  ; terminal_count : int
  ; interrupted_count : int
  }

val database_file : string
val path_for_keeper : keepers_runtime_dir:string -> keeper_name:string -> string

type input_history = Fresh_input_history | Prior_input_history_unavailable
(** A prior journal cannot prove that a missing trace row never had input.
    This durable global floor also covers omitted historical traces. *)
type input_checkpoint_observation =
  | Input_unobserved
  | Input_observed of Keeper_checkpoint_ref.t
  | Prior_input_unavailable

type outstanding_snapshot =
  | Missing_store
  | Stored_operations of { chat_operations : Operation.t list; semantic_executions : Semantic.t list; input_checkpoints : Keeper_checkpoint_ref.t list; input_history : input_history }

type durable_snapshot =
  | Missing_durable_store
  | Stored_durable_records of
      { chat_operations : Operation.t list
      ; batch_member_inputs : Yojson.Safe.t list
      ; semantic_executions : Semantic.t list
      ; input_checkpoints : Keeper_checkpoint_ref.t list
      ; input_history : input_history
      }

val inspect_outstanding : path:string -> (outstanding_snapshot, error) result
(** Read-only current-schema/integrity checked snapshot of queued/running
    operations, nonterminal semantic executions except a direct
    [Interrupted_execution] whose operation already ended and which names no
    native call, checkpoint or Gate approval, and every
    trace's current input checkpoint. A checkpoint whose pending_input is None
    is still ownership evidence. Never creates, upgrades or recovers a store.
    Missing files remain distinct from a validated empty queue. Mutation callers
    must exclude the sole writer and creation for the whole enclosing commit. *)

val inspect_durable_records : path:string -> (durable_snapshot, error) result
(** Read-only schema/integrity checked snapshot of every durable record in the
    operation store, including terminal operations, frozen batch-member
    original inputs, and settled semantic executions. Used by whole-workspace
    blob reference scanning so no reference retained in an authoritative SQLite
    column can be collected. *)

val inspect_pending_inputs : path:string -> (Operation.t list option, error) result
(** Read-only, schema-checked transaction over queued/running inputs only.
    Does not scan terminal history or run a whole-database integrity audit.
    [None] means no database, distinct from an empty validated snapshot. *)

type receipt_owners
(** Which unsettled execution owns each background-run request whose receipt
    it waits for, at one read. *)

val inspect_receipt_owners : path:string -> (receipt_owners, error) result
(** Read-only, schema-checked transaction over the unsettled semantic
    executions. A missing database is an empty set: nothing was admitted, so
    nothing is owned. A request that two executions list is an integrity
    error, never an arbitrary pick. Never creates, upgrades or recovers a
    store, and runs no whole-database integrity audit. *)

val receipt_owner : receipt_owners -> request_id:string -> Keeper_execution_scope_id.t option
(** [None] when no unsettled execution owns the request. *)

val inspect_pending_receipt_requests : path:string -> (string list, error) result
(** The requests whose receipt an unsettled execution still waits for, from the
    same read-only transaction as {!inspect_receipt_owners}. A missing database
    is an empty list. *)

type request_history_cursor =
  { created_at : float
  ; operation_id : Operation.Operation_id.t
  }

type request_history_entry =
  { cursor : request_history_cursor
  ; state : Operation.State_name.t
  ; completed_at : float option
  }

type request_history_page =
  { entries : request_history_entry list
  ; next_cursor : request_history_cursor option
  }

type request_index
(** A candidate view of one pinned recipient journal. Older values from the
    same generation may be discarded, but closing any value releases the
    shared read-only pin. The caller owns that lifetime. *)

type request_history_index_advance =
  | Index_advance_behind of
      { index : request_index
      ; through_sequence : int64
      ; observed_next_sequence : int64
      }
  | Index_advance_ready of request_index
  | Index_advance_changed

type covered_request_history =
  | Covered_page of request_history_page
  | Covered_behind
  | Covered_source_changed

val open_request_index : path:string -> (request_index option, error) result
(** Open a process-local generation pin. [None] means the journal is absent
    with no orphan sidecars. Never creates or changes it. *)

val close_request_index : request_index -> (unit, error) result
(** Release the pin. Idempotent. The caller retires and closes the generation
    after either operation reports a source change. Both operations treat a
    closed pin as a changed generation. *)

val advance_request_history_index
  : request_index
  -> scan_limit:int
  -> (request_history_index_advance, error) result
(** Read at most [scan_limit] source rows from the recipient's v3 sequence
    index to advance the candidate view. A source without a readable sender adds
    no candidate. Keep the returned view for later reads or advances.
    [Index_advance_ready] describes the inspected snapshot. The next read
    verifies coverage against a current snapshot again. *)

val read_covered_request_history
  : request_index
  -> sender:string
  -> validate_source:(Yojson.Safe.t -> (unit, error) result)
  -> before:request_history_cursor option
  -> limit:int
  -> (covered_request_history, error) result
(** Check source generation and coverage without advancing the index. A
    [Covered_page], even when empty, proves coverage in the same snapshot
    used for bounded point reads of typed selected requests and their batch
    states. No page is returned when coverage lags or the source changes.
    [sender] is the canonical filter key. The caller authorizes both Keepers
    before reading. [validate_source] must confirm each matching durable
    source with the current typed decoder. The cursor is exclusive in
    descending [(created_at, operation_id)] order. No input or reply is read. *)

type native_history =
  { execution_operation_id : Operation.Operation_id.t
      (** The execution leader, including when a batch member was requested. *)
  ; calls : Keeper_native_call.history_ref list
  }

val inspect_native_history : path:string -> operation_id:Operation.Operation_id.t ->
  (native_history option, error) result
(** Read one operation's immutable call associations in a read-only transaction,
    resolving its stored batch leader and checking the admitted digest. Reads
    settled records too, without installing an Owner, recovery or writes.
    [None] means the database is absent; an absent operation is [Unknown_operation].
    An existing operation with no native calls has an explicit empty list.
    This loads one semantic record; a public transport must page its call list.
    No input body, checkpoint payload or continuation authority is returned. *)

type input_checkpoint_update =
  | Input_checkpoint_updated
  | Input_checkpoint_source_changed of input_checkpoint_observation

val input_checkpoint : t -> trace_id:Keeper_id.Trace_id.t ->
  (input_checkpoint_observation, error) result
(** Input_unobserved is only available in a fresh journal. A missing trace in
    a journal with unresolved prior input history is Prior_input_unavailable,
    never Unobserved. Input_observed points to exact retained bytes, including
    consumed pending_input=None. None of these grants dispatch authority. *)

val update_input_checkpoint : ?allow_turn_reset:bool -> t ->
  observed:Keeper_checkpoint_ref.t option ->
  checkpoint:Keeper_checkpoint_ref.t -> (input_checkpoint_update, error) result
(** Owner-serialized predecessor CAS for the trace in checkpoint. The caller
    retains and validates the exact payload first. A stale predecessor returns
    the actual reference without writing. Uncertain commit remains an error;
    reread the actual relation to reconcile it, never blindly retry.
    This relation survives immutable operation/semantic terminal settlement. *)

val register_created_input_checkpoint : t -> checkpoint:Keeper_checkpoint_ref.t ->
  (input_checkpoint_update, error) result
(** Explicit new-trace registration, called only after the Owner validates the
    producer-owned creation seed for an empty actor. Registers this one exact
    retained reference even when prior history is unavailable; never changes
    the global floor. A different existing reference is refused. An exact
    existing reference is an idempotent observation, not permission to replay
    metadata or dispatch. This low-level storage function cannot validate the
    creation capability or filesystem evidence; the Owner must do so first. *)

val history_clear_input_checkpoint : t -> trace_id:Keeper_id.Trace_id.t ->
  (Keeper_checkpoint_ref.t option, error) result
(** Maintenance admission in a journal transaction. Refuse unavailable prior
    input, running operations and nonterminal semantic executions, whatever
    native call they hold. A settled execution never resumes, so the native
    receipt it keeps does not refuse the clear. Neither does a direct
    [Interrupted_execution] whose operation already ended and which names no
    native call, checkpoint or Gate approval. None is a genuinely unobserved
    input, never a forgotten consumed request. *)

val commit_history_clear_input_checkpoint : ?allow_turn_reset:bool -> t ->
  trace_id:Keeper_id.Trace_id.t ->
  observed:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t option ->
  (input_checkpoint_update, error) result
(** Recheck the same unsettled-state guard and exact input predecessor in one
    transaction before publishing a confirmed operator clear. None revalidates
    genuinely fresh no-payload clears only; it cannot remove an observed input.
    The Owner must validate its original maintenance capability and the actual
    retained/canonical installation receipt. Filesystem and journal commits are
    separate. An uncertain commit remains Error and does not authorize replay. *)

val open_or_create : path:string -> (t, error) result
(** Create a fresh store or open the current authoritative schema. Before
    configuring an existing database or returning a handle, decode every
    semantic execution, including settled records, and validate its indexed
    identity, revision and phase. Initial saved-record refusal reports its
    scope before database configuration; no record is rewritten, converted or
    recovered. Existing candidates are rechecked under the writer lock. *)

val open_existing : path:string -> (t, error) result
(** Open without creating or migrating a database, with the same saved-record
    validation and refusal contract as {!open_or_create}. Used only by the
    serialized Owner recovery path. *)
type released_checkpoint
(** A retained checkpoint a committed transaction of this store released.
    Only {!take_released_checkpoints} makes one, so holding one is the proof
    that its file is no longer named. *)

val take_released_checkpoints : t -> released_checkpoint list
(** Hand over, once, the retained checkpoints that committed transactions on
    this handle released, oldest commit first. A transaction releases a
    reference one of its semantic writes stopped naming when, after all its
    writes, no execution or input owner {!inspect_outstanding} would select still names that
    sha256; it computes this before its COMMIT and publishes it only when the
    COMMIT returns success. A failed or uncertain commit releases nothing.
    Unavailable prior history discards release candidates without deleting
    files; after reconciliation, startup sweeping must rediscover orphans.
    The caller removes the files; nothing here touches the filesystem. *)

val released_reference : released_checkpoint -> Keeper_checkpoint_ref.t
val released_session_dir : session_root:string -> released_checkpoint -> string
(** The session directory holding the released file, under [session_root]. *)

val is_open : t -> bool
(** Whether this handle still names a live database. Every command is guarded,
    so this is not a precondition callers must check; it lets a caller that
    already knows why the handle was closed report that cause rather than the
    closure. *)

val close : t -> (unit, error) result
val path : t -> string

type batch_plan = { members : Operation.Operation_id.t list; input : Yojson.Safe.t }
type batch_selector = Operation.t -> Operation.t list -> (batch_plan option, string) result

val submit
  :  ?priority:batch_selector
  -> t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> source:Yojson.Safe.t
  -> input:Yojson.Safe.t
  -> (admission, error) result

val get : t -> Operation.Operation_id.t -> (Operation.t option, error) result

(** How many operations whose id begins with a given id a caller-chosen test
    counts. Only the one-operation case carries the id. *)
type id_prefix_match =
  | No_counted_operation
  | One_counted_operation of Operation.Operation_id.t
  | Several_counted_operations

(** The operations whose id begins with [prefix], an id equal to [prefix]
    included, in any state, that [counted] accepts. [counted] is given each
    row's stored source and must be pure: it runs inside the store call, as a
    {!batch_selector} does. The read stops at the second counted row. It is a
    lookup of the id index, not a way to name an operation: {!get} still takes
    the whole id.

    A row whose stored source or id cannot be read is passed over, neither
    counted nor reported: this read never returns [Integrity_error]. {!get}
    reports the integrity of the row it is asked for, and
    {!inspect_durable_records} that of every row.

    Every row in that key range is read until the second counted one, so the
    time this takes grows with the number of ids that begin with [prefix],
    counted or not. *)
val operations_beginning_with
  :  t
  -> prefix:Operation.Operation_id.t
  -> counted:(source:Yojson.Safe.t -> bool)
  -> (id_prefix_match, error) result

val undelivered_replies : t -> (Operation.t list, error) result
(** The operations whose turn ended and whose reply the store records as
    [Delivery_failed], oldest first, unless an operation that began after that
    settled a delivery of its own, made or failed: its input could name the
    failure. An operation that waited and then went on from its checkpoint
    began at its first run. One that failed before delivery is passed over. *)

val list_failed : t -> (Operation.t list, error) result
(** Every durable [Failed] record, including settled batch members, in queue
    order. The members of a batch stand together where its execution stands,
    the execution first, as {!batch_operations} orders them. Re-reading after
    startup permits interrupted projection writes to retry; it is independent
    of newly running operations. *)
val running_operation_id : t -> (Operation.Operation_id.t option, error) result
(** Only the current running leader, if present. Used by the Owner before
    recovery to hold its identity across an uncertain settlement commit. *)

val inventory : t -> (inventory, error) result
(** Pure selector receives the contiguous fresh, unbound queued operations
    starting at the claimable head and ending before the next continuation.
    Members must be a contiguous prefix beginning with the head. The store freezes membership
    and combined input atomically with claim; resumed executions never acquire
    new members. *)
val claim_next : ?may_start:(Operation.t -> bool) -> ?batch:batch_selector -> t -> now:float -> (Operation.t option, error) result
(** [may_start] excludes operations and batch members with an external
    predecessor. Use the same rule for readiness and claim. It must be
    stable for this call, must not yield, and must not reenter this store. *)

val batch_operations : t -> operation_id:Operation.Operation_id.t -> (Operation.t list, error) result
(** Ordered original member inputs and digests, including the execution owner.
    The claimed owner carries the aggregate input; this read preserves each
    original user message for transcript delivery. Terminal bodies are released.
    A singleton returns itself. *)

val list_queued
  :  t
  -> after_sequence:int64 option
  -> limit:int
  -> (Operation.t list, error) result

val edit_queued
  :  t
  -> operation_id:Operation.Operation_id.t
  -> input:Yojson.Safe.t
  -> (Operation.t, error) result

val move_queued_to_end
  :  t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> (Operation.t, error) result

(** Put one queued operation first, preserving the relative order and
    identity/input of every other operation in one transaction. *)
val move_queued_to_front : t -> now:float -> operation_id:Operation.Operation_id.t ->
  (Operation.t, error) result

(** Move a sender's still-queued priority cohort to the front in the supplied
    accepted order. A predecessor already running or terminal is skipped. A
    queued predecessor with a different source is rejected. All positions
    change in one transaction, so a running Keeper cannot claim an
    intermediate reversed order. *)
val move_queued_priority_cohort_to_front :
  t -> now:float -> operation_id:Operation.Operation_id.t ->
  predecessors:Operation.Operation_id.t list -> (Operation.t, error) result

val cancel_queued
  :  t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> (Operation.t, error) result
(** Cancel a [Queued] operation and settle its execution in one transaction.
    An operation a restart settlement requeued still holds its Active native
    call, and no executor holds that call. The cancel closes it with
    {!Keeper_native_call.unknown_effect_disposition} and the settled execution
    keeps that receipt. *)

val succeed_running
  :  t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> outcome_ref:string
  -> (Operation.t, error) result

val fail_running
  :  ?issue:Connector_laws.issue
  -> t
  -> now:float
  -> operation_id:Operation.Operation_id.t
  -> kind:Operation.failure_kind
  -> detail:string
  -> outcome_ref:string option
  -> (Operation.t, error) result
(** Commit the failure and its issue for this operation and every batch
    member. The transaction reads the native receipt. An unknown effect
    requires [Check_effect] unless [issue] already proves [Already_done].
    Otherwise the supplied issue is preserved, including [None].
    In a v3 store without the issue column, the first classified failure adds
    that column in the same transaction. Older binaries validate the original
    table definition exactly and will refuse the extended store. *)

(** Durable cooperative checkpoint continuation, independent of provider retry. *)
val direct_checkpoint : t -> operation_id:Operation.Operation_id.t -> (Keeper_semantic_execution.gate_checkpoint option, error) result
val direct_native_call : t -> operation_id:Operation.Operation_id.t ->
  (Keeper_native_call.state, error) result
val update_direct_native_call : t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> Keeper_native_call.change -> (unit, error) result
(** Owner-serialized native-call identity and checkpoint CAS. Every change
    verifies the current direct-operation execution digest. *)
val update_direct_input_checkpoint : ?allow_turn_reset:bool -> t -> now:float ->
  operation_id:Operation.Operation_id.t -> execution_digest:string ->
  call_id:string -> observed:Keeper_checkpoint_ref.t ->
  observed_input:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t ->
  (input_checkpoint_update, error) result
(** Atomically advance the active direct native call and the trace's input
    owner. A stale input predecessor leaves both unchanged. The native-call
    identity, operation digest and phase retain their existing validation.
    An uncertain commit remains Error even if it installed both references.
    Reread native and input ownership together before reconciling; semantic
    readback alone is not confirmation and blind retry is not permitted. *)

val bind_direct_input_checkpoint : t -> now:float ->
  operation_id:Operation.Operation_id.t -> execution_digest:string ->
  observed:Keeper_native_call.state -> call:Keeper_native_call.t ->
  observed_input:Keeper_checkpoint_ref.t option -> checkpoint:Keeper_checkpoint_ref.t ->
  (input_checkpoint_update, error) result
(** Atomically bind the next native call and publish a verified input history
    cut. Owner validates the transformation before using this storage primitive.
    Both predecessor comparisons are transactional; uncertain commits stay Error. *)

val direct_input_wait : t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_wait option, error) result
val direct_input_restart : t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_restart option, error) result
(** The restart a stalled operation waits on, or [None] when it waits on none. *)
val defer_direct_input_wait : t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> waiting:Keeper_semantic_execution.input_wait -> (Operation.t, error) result
(** Atomic original direct-operation input wait. The Owner must first validate
    its original child, trace and exact retained request. The transaction checks
    current input ownership, the execution digest and matching native Retire;
    it acknowledges that receipt, records the wait and requeues the same input.
    Active/unknown effects, stale references and conflicting waits are refused.
    Waiting is blocked from claiming and priority indefinitely; no time-based
    expiry or generic resume. An uncertain commit stays Error; read actual
    state before reconciliation. This grants no response admission. *)

val direct_input_response_intent : t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_response_intent option, error) result
(** The actual persisted intent, or None when no intent is recorded. Files or
    matching checkpoint hashes never supply a missing intent. *)
val direct_input_branch : t -> operation_id:Operation.Operation_id.t ->
  (Keeper_semantic_execution.input_branch option, error) result
(** Read this exact operation's stored branch, never the trace's global head. *)
val prepare_direct_input_response : t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> intent:Keeper_semantic_execution.input_response_intent ->
  (unit, error) result
(** Record one response intent under the original queued operation/digest/wait,
    acknowledged native state and current input predecessor in one transaction.
    The Owner must first validate its original child, canonical source and frozen
    candidate and confirm candidate retention. This primitive does no checkpoint filesystem I/O
    and grants no response acceptance or resume. Source/candidate join semantic
    retention; duplicates preserve the fact, conflicting intents refuse. A
    same-payload canonical intent can advance only to Operation_input. That
    destination preserves the global input and the exact current branch wait;
    Canonical_input still requires the original global predecessor. Commit
    uncertainty stays Error without readback-to-success or cleanup authority. *)

val resolve_direct_input_wait : t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> installed:Keeper_semantic_execution.input_response_intent ->
  (unit, error) result
(** The Owner first validates its exclusive response child and sealed physical
    installation receipt. One transaction consumes the exact queued wait and
    current input predecessor, publishes its consumed checkpoint and enables the
    same operation's checkpoint continuation. This is never a new prompt.
    The transaction requires the exact prepared intent from the receipt,
    including its destination. Operation_input consumes its candidate into the
    operation's branch without updating the trace's global input. Duplicate/stale
    responses refuse; uncertain commit acknowledgement stays
    Error and grants no retry or retained-file deletion authority. *)

val defer_direct_checkpoint : ?receipt_waits:Keeper_semantic_execution.receipt_obligation list -> t -> now:float ->
  operation_id:Operation.Operation_id.t -> execution_digest:string ->
  checkpoint:Keeper_semantic_execution.gate_checkpoint -> (Operation.t, error) result
(** With [receipt_waits], the same transaction first adds each of those requests
    to the execution (Await_receipt) and then ends the turn, so the turn waits
    for all of them. A request another active execution owns is
    [Invalid_input] and nothing changes, so the turn continues. A repeated call
    after an uncertain commit confirms only when the execution holds every
    request. Without them the call is the plain cooperative yield. *)

type receipt_resolution_outcome =
  | Receipt_resolved
      (** A [Pending] entry became [Arrived], so the task may be claimable. *)
  | Receipt_already_arrived
      (** The owner's entry was not [Pending]. Nothing changed. *)
  | Receipt_without_owner
      (** No active execution owns the request. Nothing changed. *)

type receipt_entry =
  | Receipt_entry_pending  (** An active execution owns the request and waits for it. *)
  | Receipt_entry_arrived  (** An active execution owns the request and its receipt arrived. *)
  | Receipt_entry_absent  (** No active execution owns the request. *)

val receipt_entry : t -> request_id:string -> (receipt_entry, error) result
(** What the active executions hold for the request. Read only. *)

val resolve_receipt : t -> now:float -> request_id:string ->
  resolution:Keeper_semantic_execution.receipt_resolution -> (receipt_resolution_outcome, error) result
(** Records that the request's receipt arrived, in one transaction that reads
    every active execution. The owner is found by the request, not named by the
    caller, because the notification knows only the receipt. *)
val resume_direct_checkpoint : t -> now:float -> operation_id:Operation.Operation_id.t ->
  observed:Keeper_semantic_execution.gate_checkpoint -> (unit, error) result

val direct_runtime_retry :
  t -> operation_id:Operation.Operation_id.t ->
  (Semantic.runtime_retry option, error) result
(** A pending continuation is bound to the same operation's current canonical
    input digest. Terminal, edited or mismatched input cannot authorize replay. *)
val defer_direct_runtime_retry :
  t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:string ->
  continuation:Semantic.runtime_retry -> (Operation.t, error) result
(** Atomically preserve the original operation input and frozen checkpoint/runtime
    authority in the existing semantic journal, and return the same operation to
    Queued. The caller must already have persisted the canonical checkpoint. *)
(** Apply one Owner observation of all live retries. Return the ids
    whose exact witnesses matched. Place their releases and elapsed
    timers in previous queue order within the same transaction. *)
val update_direct_runtime_retry_waits :
  t -> now:float ->
  (Operation.Operation_id.t * Semantic.runtime_retry * Semantic.runtime_retry) list ->
  (Operation.Operation_id.t list, error) result

val update_direct_runtime_retry_wait :
  t -> now:float -> operation_id:Operation.Operation_id.t ->
  observed:Semantic.runtime_retry -> replacement:Semantic.runtime_retry -> (bool, error) result
(** Update only the exactly observed queued retry after a dependency change. The retained checkpoint,
    operation input and effect scope stay owned by the same execution. Returns
    [false] when another transition has replaced or consumed the witness. *)
val defer_direct_input_restart :
  t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:string ->
  restart:Semantic.input_restart -> (Operation.t, error) result
(** Return a running direct operation whose turn stalled before it saved any
    tool result to the queue, holding its admitted input, the run count and the
    earliest start. It resumes nothing: the next run begins from the input.
    Refused while a Gate obligation, an input branch or an unsettled native
    call exists, so a decision or an unknown effect is never dropped. An
    uncertain commit is read back before it is reported. *)
val begin_direct_input_restart :
  t -> now:float -> operation_id:Operation.Operation_id.t ->
  (Semantic.input_restart option, error) result
(** For the running operation a claim just took: [Some restart] when it was
    deferred by {!defer_direct_input_restart}, and its execution is [Running]
    again; [None] when it carries no restart. *)
val resume_direct_runtime_retry :
  t -> now:float -> operation_id:Operation.Operation_id.t ->
  observed:Semantic.runtime_retry -> (unit, error) result
(** The caller independently re-reads and validates the canonical checkpoint.
    After Owner claim, compare that observed checkpoint/runtime identity before
    consuming continuation into Running. An interrupted resumed execution needs
    reconciliation; it is never blindly replayed from a stale checkpoint. *)

(** What left [Running] rows without a live executor. *)
type running_settlement =
  | After_process_restart
      (** Boot: no executor survives a restart. An active native call resumes
          from its checkpoint unless the journal already holds its terminal;
          rows that cannot resume fail as [Interrupted_by_restart]. *)
  | After_store_recovery
      (** The store was reopened by the same process after an outage, with no
          chat child in flight. The child's terminal commit was lost to the
          outage, so rows fail as [Store_unavailable]. This process ran any
          call still active, and the lost commit may be the Owner closing it,
          so that call is closed with
          {!Keeper_native_call.unknown_effect_disposition} instead of resumed. *)

(** Settle every [Running] operation that has no executor. A row with a durable
    continuation (checkpoint, runtime retry, Gate, and after a restart an
    active native call whose journal holds no terminal) goes back to [Queued];
    every other row fails with the kind [cause] names. Returns
    the failed operations as they were read, so the caller can leave an
    operator-visible failure row for each: without one, a request cut off this
    way vanished from the transcript with no answer (msx-retro-mania, three
    requests on 2026-09-14). *)
val settle_running_without_executor :
  t -> cause:running_settlement -> now:float -> (Operation.t list, error) result
type restart_native_call = private
  { snapshot_store : t
  ; operation : Operation.t
  ; execution_revision : int64
  ; call : Keeper_native_call.t
  }

val running_native_calls : t -> (restart_native_call list, error) result
(** Exact Running operations with Active native calls. The Owner reads these
    before journal I/O; they grant no dispatch authority. *)

val active_native_calls : t -> (Keeper_native_call.t list, error) result
(** The Active native call of every unsettled execution, whether its operation
    is Running or a restart settlement put it back in the queue. The Owner
    reads these when it starts, before it claims anything; they grant no
    dispatch authority. *)

val settle_running_without_executor_with_journal_terminal :
  observations:(restart_native_call *
    (Agent_core.Agent.execution_terminal_disposition option, string) result) list ->
  t -> cause:running_settlement -> now:float -> (Operation.t list, error) result
(** Restart settlement from previously read journal observations. No callback
    or journal I/O runs in its transaction. An Active call without an
    observation remains Running, outside the interrupted result and batch
    settlement. A supplied observation must still match the exact operation,
    execution revision and native call or the transaction refuses unchanged.
    Some terminal records the disposition then fails as Interrupted_by_restart.
    None puts the operation back in the queue with its call still Active. A
    journal read Error closes the call with
    {!Keeper_native_call.unknown_effect_disposition} and fails the operation
    as Interrupted_by_restart: nothing read whether the call ended or what it
    did, so it is not run again. After_store_recovery retains its
    unknown-effect policy. A new or previously recorded unknown-effect
    receipt commits [Check_effect] with the failure of the whole batch.
    A retired or absent call leaves the interruption unclassified.
    The ungated wrapper above keeps its original immediate requeue contract. *)
val error_to_string : error -> string

module For_testing : sig
  type commit_fault =
    | Fail_before_commit
    | Fail_after_commit

  val fail_next_commit : commit_fault -> unit
  val fail_next_recovery_commit : commit_fault -> unit
  val fail_next_batch_read : unit -> unit
  val fail_next_inventory_read : unit -> unit
  val clear_commit_fault : unit -> unit
  val fail_next_runtime_retry_read : unit -> unit
  val clear_runtime_retry_read_fault : unit -> unit
  val fail_next_preparation_retry_read : unit -> unit
  val clear_preparation_retry_read_fault : unit -> unit
  val database_file : string
  val database_application_id : int64
  val owning_semantic_executions : t -> (Semantic.t list, error) result
  (** The executions a commit's release reads as live, selected partly in SQL. *)
end

(** Semantic execution records share the Owner's SQLite journal. Suspended or
    recovering records reserve only their own sources, never the running slot. *)
type semantic_error =
  | Semantic_store_error of error
  | Admission_conflict of Keeper_execution_scope_id.t
  | Sources_owned of Keeper_execution_scope_id.t list
  | Invalid_execution of Semantic.error

type semantic_admission = Semantic_created of Semantic.t | Semantic_existing of Semantic.t
val semantic_error_to_string : semantic_error -> string
val semantic_get : t -> Keeper_execution_scope_id.t -> (Semantic.t option, semantic_error) result
val semantic_outstanding : t -> (Semantic.t list, semantic_error) result
val semantic_prepare :
  t -> id:Keeper_execution_scope_id.t -> input:Yojson.Safe.t -> sources:Semantic.source_member list -> now:float ->
  (semantic_admission, semantic_error) result
(** The identity is Direct_operation or Autonomous_admission without aliases.
    The canonical typed JSON key includes both origin and scalar. Commits the
    identity, initialized empty repetition frame, source membership and
    Preparing phase together. Reusing identity never clears recorded evidence.
    An uncertain commit is an error; reload by that identity before deciding a
    retry. Different outstanding operations may coexist with disjoint sources. *)

(** Gate waiting remains the original queued operation, but cannot be claimed
    until a bound durable resolution is supplied. A deferred runtime retry
    whose provider-throttle [not_before] lies after [now] is likewise not
    claimable; the scheduled wake re-offers it once the backoff passes. *)
val has_claimable_queued : ?may_start:(Operation.t -> bool) -> t -> now:float -> (bool, error) result
(** Validate all semantic records before testing queue readiness. The blocked
    identities are indexed only for this observation; queue selection retains
    sequence order and evaluates retry deadlines at [now]. *)

val next_runtime_retry_wake : t -> now:float -> (float option, error) result
(** Earliest future [not_before] among cooling deferred runtime retries, so the
    owner can re-arm the drain wake after a restart (the defer-time sleeper
    dies with the process). [None] when nothing is cooling past [now]. *)
val direct_gate_state : t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_wait_state option, error) result
val direct_gate_obligations : t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_obligation list, error) result
val defer_direct_gate : t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:string ->
  waiting:Semantic.gate_wait -> (Operation.t, error) result
val resolve_direct_gate : t -> now:float -> operation_id:Operation.Operation_id.t ->
  resolution:Semantic.gate_resolution -> (Operation.t, error) result
val resume_direct_gate : t -> now:float -> operation_id:Operation.Operation_id.t ->
  waiting:Semantic.gate_wait -> resolution:Semantic.gate_resolution -> (unit, error) result

val discharge_direct_gate : t -> now:float -> operation_id:Operation.Operation_id.t ->
  obligation:Semantic.gate_obligation -> (unit, error) result

val direct_gate_waits : t -> ((Operation.Operation_id.t * Semantic.gate_wait_state) list, error) result

val defer_direct_gate_reconciliation : t -> now:float -> operation_id:Operation.Operation_id.t -> execution_digest:string ->
  binding:Semantic.gate_binding -> diagnostic:string -> (Operation.t, error) result

val direct_gate_binding : t -> operation_id:Operation.Operation_id.t -> (Semantic.gate_binding option, error) result

val direct_gate_bindings : t -> ((Operation.Operation_id.t * Semantic.gate_binding) list, error) result
val reconcile_direct_gate_binding : t -> now:float -> operation_id:Operation.Operation_id.t ->
  binding:Semantic.gate_binding -> waiting:Semantic.gate_wait -> (unit, error) result

(** A durable preparation failure blocks this operation until an operator retries
    the exact observed revision and original input digest. It is not a timer. *)
type preparation_wait_observation = private
  { revision : int64; execution_digest : string; waiting : Semantic.preparation_wait }
val direct_preparation_wait : t -> operation_id:Operation.Operation_id.t ->
  (preparation_wait_observation option, error) result
val wait_direct_preparation : t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> observed:Semantic.gate_checkpoint -> detail:string -> (Operation.t, error) result

(** A lost commit acknowledgement succeeds only after the exact queued operation
    and expected semantic transition are read back. A rolled-back retry keeps
    the original wait blocked. [Store_unavailable] does not prove rollback when
    confirmation also fails: a committed explicit retry already authorizes
    normal admission of the same operation after storage recovery. Read the
    operation and its preparation wait before deciding whether to retry. *)
val retry_direct_preparation : t -> now:float -> operation_id:Operation.Operation_id.t ->
  expected_revision:int64 -> execution_digest:string -> (Operation.t, error) result

(** Commit before any official-client account/session/transport entry. An
    uncertain write is Error even if its transaction committed. *)
val enter_direct_preparation : t -> now:float -> operation_id:Operation.Operation_id.t ->
  execution_digest:string -> (unit,error) result
val block_preparing_operations : t -> now:float -> (unit,error) result
