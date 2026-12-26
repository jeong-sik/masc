(** Durable per-Keeper Event Layer state.

    Current writes go to [event-queue-v19.json] with the exact
    [keeper.event_queue.state.v24] compact-witness schema. The envelope holds
    revision, pending stimuli, the latest projected transition, an operation
    history of retained dispositions, a FIFO transition outbox and durable
    transfer projections. Multiple rows of [event-queue-transitions-v13.jsonl]
    can be waiting for projection. Each row carries its full pre-transition
    state for recovery. Retirement requires a confirmed snapshot that
    accounts for all rows, including rows unrelated to the triggering write.
    A separate Task verdict digest prevents a new publication after the
    corresponding terminal receipt leaves the queue.

    Only an absent primary snapshot permits WAL-only reconstruction. A present
    snapshot that cannot be decoded returns a read error; reads and mutations
    preserve its bytes and the transition WAL. It cannot authorize an empty
    queue, a state transform, publication, or WAL compaction. An incomplete
    [event-queue-quarantine-v1.json] similarly refuses all queue access until
    explicit operator quarantine completes its recorded moves. *)

(** The durable filenames this binary reads and writes. Callers outside
    OCaml — the deployment preflight script builds fixtures at these exact
    names — read them from here instead of repeating the version. *)
val snapshot_filename : string

val transition_wal_filename : string

val install_state_change_observer :
  ?on_scheduled_change:(base_path:string -> unit) ->
  (base_path:string -> keeper_name:string -> unit) -> unit
(** Install the process-wide non-yielding observer invoked after each durable
    event-queue snapshot or transition-WAL commit, with the workspace and the
    Keeper whose queue changed. [on_scheduled_change], when supplied, runs
    after that observer on a scheduled wake's transition commit, outbox
    retirement or transfer admission. Both run under the queue's owner lock.
    Observer failures are logged and never change the committed queue result. *)

type owner_identity
type owner_identity_error

val resolve_owner_identity :
  base_path:string ->
  keeper_name:string ->
  (owner_identity, owner_identity_error) result
(** Resolve the canonical process-local owner identity shared by every durable
    event-queue operation. The representation and owner-lock implementation
    remain private to [masc.keeper_runtime]. *)

val owner_identity_error_to_string : owner_identity_error -> string
val owner_identity_equal : owner_identity -> owner_identity -> bool
val owner_identity_hash : owner_identity -> int
val owner_identity_base_path : owner_identity -> string
val owner_identity_keeper_name : owner_identity -> string

val with_pending_locked_for_owner :
  owner_identity -> (Keeper_event_queue.t -> 'a) -> ('a, string) result
(** Read and publish the pending queue under the lock of a resolved owner. *)

type exact_write_outcome =
  | Fsync_completed
  | Visible_sync_unconfirmed of string
(** [Fsync_completed] means the payload and parent-directory [Unix.fsync]
    calls both returned successfully. It is the process-restart dispatch
    fence, not a hardware/power-loss persistence or Darwin [F_FULLFSYNC]
    guarantee. [Visible_sync_unconfirmed _] means rename is visible but the
    parent sync did not complete. *)

type accepted_cancellation = Keeper_event_queue_state.accepted_cancellation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }

type accepted_transfer = Keeper_event_queue_state.accepted_transfer =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  }

type source_terminal_receipt = Keeper_event_queue_state.source_terminal_receipt =
  | Hitl_terminal of Keeper_event_queue.hitl_resolution
  | Turn_completed

type accepted_source_terminal = Keeper_event_queue_state.accepted_source_terminal =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; source_receipt : source_terminal_receipt
  }

type transition = Keeper_event_queue_state.transition =
  | Cancel_accepted of accepted_cancellation
  | Transfer_accepted of accepted_transfer
  | Ack_source_terminal of accepted_source_terminal

type transition_receipt = Keeper_event_queue_state.transition_receipt
type outbox_entry = Keeper_event_queue_state.outbox_entry

(** What was still to do when a committed transition stopped short. *)
type followup_stage = [ `Checkpoint | `Wal_compaction | `Projection ]

val followup_stage_to_string : followup_stage -> string

type transition_result =
  | Transition_applied of transition_receipt
  | Transition_already_applied of transition_receipt
  | Transition_committed_followup_failed of
      { receipt : transition_receipt
      ; stage : followup_stage
      ; detail : string
      }

(** A turn terminal either commits (or replays) this attempt's receipt, or
    finds that another transition already took the admitted entry out of the
    pending queue, which leaves nothing to commit. *)
type pending_turn_terminal_result =
  | Turn_terminal_committed of transition_result
  | Turn_selection_withdrawn

(** A cancellation either commits (or replays) its receipt, or finds its
    source already gone from the pending queue, which leaves nothing to
    cancel. *)
type pending_cancellation_result =
  | Cancellation_committed of transition_result
  | Cancellation_source_withdrawn

type transfer_projection_result =
  | Transfer_projected
  | Transfer_already_projected

val load_result :
  base_path:string -> keeper_name:string -> (Keeper_event_queue.t, string) result
(** Strict pending projection after durable transition-WAL replay. Durable read
    failures remain explicit. *)

val load_pending_result :
  base_path:string -> keeper_name:string -> (Keeper_event_queue.t, string) result
(** Strict pending projection. Durable read failures remain explicit. *)

val peek_when_result :
  base_path:string ->
  keeper_name:string ->
  now:float ->
  ready:(Keeper_event_queue.stimulus -> bool) ->
  (Keeper_event_queue.stimulus option, string) result

val pending_selections_result :
  base_path:string ->
  keeper_name:string ->
  (Keeper_event_queue_state.pending_selection list, string) result
(** All pending entries in queue order, including held occurrences.
    Operator observations and repair can inspect the unfiltered queue. *)

type delivery_view =
  { state : Keeper_event_queue_state.t
  ; deliverable : Keeper_event_queue_state.pending_selection list
  ; held : (Keeper_event_queue_state.pending_selection * string) list
  }

val delivery_view_result :
  base_path:string -> keeper_name:string -> order:[ `Queue | `Intake ] ->
  (delivery_view, string) result
(** One owner-locked read. Each schedule needs a unique pending generation
    consistent with its projections and its own receipt. Other entries keep
    their queue order or the heartbeat's intake order. Held rows remain on
    disk and cannot participate in a turn. A duplicate of a proven
    terminal remains visible only on [state]. *)

val outstanding : delivery_view -> Keeper_event_queue_state.pending_selection list
(** All live and uncertain selections. Retired duplicates cannot keep an
    interval waiting or require a second cancellation. *)

val confirm_pending_result :
  after_commit:(Keeper_event_queue.t -> unit) ->
  refresh:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string -> source_incarnation:int64 ->
  Keeper_event_queue.stimulus -> (unit, string) result
(** Validate a pending source and its exact admission revision under the
    owner lock. A scheduled post must identify exactly one pending wake. Never insert, move or replace an item. An unchanged
    snapshot still needs strict confirmation on a cold or interrupted retry.
    Run [after_commit] after a successful checkpoint, or [refresh] on an
    already confirmed generation. Both update the current queue cell under
    the same lock. An error performs neither publication. *)

val admitted_selection_standing_result :
  base_path:string ->
  keeper_name:string ->
  selection:Keeper_event_queue_state.pending_selection ->
  (Keeper_event_queue_state.admitted_selection_standing, string) result
(** {!Keeper_event_queue_state.admitted_selection_standing} over the durable
    state. *)

val ack_pending_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  selection:Keeper_event_queue_state.pending_selection ->
  unit ->
  (unit, string) result

(** A bare ACK can remove a transient hint. Scheduled wakes must
    instead record their terminal transition before leaving the queue. *)

val ack_all_pending_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  selections:Keeper_event_queue_state.pending_selection list ->
  unit ->
  (unit, string) result
(** {!ack_pending_result} for each of [selections] in one commit. When one of
    them cannot leave, none does. *)

type 'kept guarded_ack =
  | Ack_committed
  | Ack_withheld of 'kept

val ack_pending_unless_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  selection:Keeper_event_queue_state.pending_selection ->
  withhold:(unit -> ('kept option, string) result) ->
  unit ->
  ('kept guarded_ack, string) result
(** {!ack_pending_result} decided under the owner lock. [withhold] runs there
    first. [Some kept] writes nothing and returns [Ack_withheld kept]: the
    source stays pending. [None] ACKs the selection. [Error] writes nothing
    and is returned as is. *)

type snapshot_read_error_kind =
  | Invalid_path
  | Read_failed
  | Parse_failed
  | Incoherent_read

type snapshot_read_error =
  { kind : snapshot_read_error_kind
  ; path : string option
  ; message : string
  }

type 'pending with_read_errors =
  { pending : 'pending
  ; read_errors : snapshot_read_error list
  }
(** A pending projection paired with the typed read errors that emptied it.
    [read_errors = []] means [pending] is the durable truth; a non-empty list
    means the durable state could not be read and [pending] is empty. *)

type snapshot_with_errors = Keeper_event_queue.t with_read_errors

type selections_with_errors =
  Keeper_event_queue_state.pending_selection list with_read_errors
(** The same read with each pending entry's exact source authority
    ([source_snapshot_ref] input plus [admitted_revision]), so an operator
    surface can address one entry without a second read. *)

type durable_discovery_issue =
  | Discovery_unavailable of { directory_entry : string option; detail : string }
  | Invalid_keeper_directory of { directory_entry : string; detail : string }

type durable_state_discovery =
  { keeper_names : string list
  ; read_error : string option
  ; issues : durable_discovery_issue list
  }

val snapshot_read_error_kind_to_string : snapshot_read_error_kind -> string
val discover_keeper_names_with_durable_state :
  base_path:string -> durable_state_discovery
(** Discover snapshot, WAL and quarantine entries without following them.
    Dangling file links remain candidates for the authoritative reader to
    reject. [issues] preserves failed entry inspection and invalid directory
    names separately. [read_error] renders those same issues for diagnostics. *)

val load_selections_with_errors :
  base_path:string -> keeper_name:string -> selections_with_errors
(** The durable queue read with typed read errors, projected through
    [Keeper_event_queue_state.pending_selections]; each entry keeps its
    [admitted_revision]. *)

val load_selections_for_keepers :
  base_path:string -> string list -> selections_with_errors list
(** One {!load_selections_with_errors} result per input name, in order,
    including duplicate and invalid names. Each read takes only its own
    owner lock. This is not an atomic snapshot of the fleet. A busy owner
    is awaited on the calling fiber, where cancellation remains possible.
    Once acquired, a queue's transaction finishes before cancellation. *)

val observe_state_result :
  base_path:string ->
  keeper_name:string ->
  (Keeper_event_queue_state.t, snapshot_read_error list) result
(** Lock-free read-only observation of the complete durable owner state.
    Pending selections, transition outbox and projected dispositions belong to
    the same two-identical-full-state observation. A missing store is [Ok]
    empty state; failed or incoherent reads are [Error], never healthy emptiness.
    Does not acquire the owner transaction lock, checkpoint, compact a WAL,
    project reactions, or make a state transition. Cancellation propagates.
    The caller owns I/O offloading, as for {!observe_snapshot_with_errors}. *)

val observe_snapshot_with_errors :
  base_path:string -> keeper_name:string -> snapshot_with_errors
(** Read-only operator projection of the pending queue. Unlike
    [load_selections_with_errors], this observer never acquires the canonical
    queue-owner transaction lock and never checkpoints or compacts the
    transition WAL. It accepts only two identical full-state observations, so
    a concurrent snapshot/WAL generation change is an explicit read error
    rather than a healthy empty projection. *)

type board_admission =
  | Board_enqueued
  | Board_present
  | Board_retired
  | Board_conflict
  | Board_receipt_unavailable of string

val board_identity : Keeper_event_queue.stimulus -> (string * string) option
(** Opaque Board candidate id paired with its normalized admission fingerprint. *)

val enqueue_board_result :
  retained_board:(Keeper_event_queue.stimulus ->
                  (Keeper_event_queue_transition_laws.Retained.result, string) result) ->
  after_commit:(Keeper_event_queue.t -> unit) ->
  refresh:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string -> event_id:string ->
  Keeper_event_queue.stimulus -> (board_admission, string) result
(** Check the producer's candidate id across pending entries, the outbox,
    the last full transition and local retirement receipts under one lock.
    Before a new admission [retained_board] checks the canonical transition
    history from before per-candidate receipts. Incomplete or conflicting
    evidence never authorizes insertion. A shared storage failure is an
    error. An unavailable private receipt is local to its candidate.
    Reconfirm the strict snapshot before publication on a cold replay.
    [Board_retired] confirms a prior admission and requires no wake. *)

type verdict_admission = Verdict_pending | Verdict_settled

type retained_verdict = No_record | Forwarded_only | Incomplete_transfers | Delivered

type transfer_history =
  { retained_verdict : Keeper_event_queue.stimulus -> (retained_verdict, string) result
  ; schedule_receipt : occurrence_id:string ->
      (Keeper_event_queue_state.projected_disposition_witness option, string) result
  ; source_finished : Keeper_event_queue.stimulus -> (bool, string) result
  }
(** [Forwarded_only] requires complete retained history and at least one
    matching transfer. [Incomplete_transfers] confirms the earlier handoff
    but a gap prevents a return until the ledger is repaired. [Delivered]
    means completion or cancellation was confirmed. [source_finished] is
    whether the target's retained ledger shows it finished or cancelled the
    source; a handover away from the target does not count, so a row can
    return to it. *)

val verdict_fingerprint : Keeper_event_queue.stimulus -> string
(** Digest of a typed verdict without its urgency or arrival time.
    Compare the Keeper and post identity separately. *)

val enqueue_verdict_result :
  retained_verdict:(Keeper_event_queue.stimulus -> (retained_verdict, string) result) ->
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
  (verdict_admission, string) result
(** Resolve all evidence for one approval or rejection under the owner lock.
    [Verdict_pending] covers a new or still-pending source. [Verdict_settled]
    confirms an earlier handoff without enqueueing or waking. Both require
    strict snapshot durability. Check [retained_verdict] only before
    insertion, under the owner lock, to recover an older full terminal
    receipt displaced before digest retention. An unavailable answer,
    a conflict or an unreadable receipt is an error. *)

module For_testing : sig
  val checkpoint_with_sync :
    ?after_commit:(Keeper_event_queue.t -> unit) ->
    sync:(string -> (unit, string) result) ->
    base_path:string -> keeper_name:string ->
    [ `Read | `Add of Keeper_event_queue.stimulus | `Project of string
    | `Confirm of Keeper_event_queue_state.pending_selection
    | `Ack of Keeper_event_queue_state.pending_selection
    | `Strict of Keeper_event_queue.stimulus ] -> (unit, string) result
  (** Call-scoped directory and WAL-retirement fault injection under the
      normal queue lock. The hook can also run on a blocking worker. *)

  val enqueue_verdict_with_confirmation :
    confirm_snapshot:(string -> Keeper_event_queue_state.t -> (unit, string) result) ->
    base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
    (verdict_admission, string) result

  val recover_retained_verdict_with :
    save_receipt:(string -> string -> (unit, string) result) ->
    sync_receipt:(string -> (unit, string) result) ->
    base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
    (verdict_admission, string) result
  (** Inject failure on the initial retained-receipt write or its
      confirmation without changing the queue checkpoint callbacks. *)

  val fork_receipt_path : owner_identity -> id:string -> string
  val board_receipt_path : owner_identity -> candidate_id:string -> string
  val verdict_receipt_path : owner_identity -> post_id:string -> string

  val ack_pending_with_before_write :
    before_write:(unit -> unit) ->
    ?after_commit:(Keeper_event_queue.t -> unit) ->
    base_path:string -> keeper_name:string ->
    selection:Keeper_event_queue_state.pending_selection -> unit ->
    (unit, string) result
  (** Pause after snapshot encoding, before the existing atomic writer, inside
      the production ACK transaction and durable owner lock. The callback does
      not supply state, bytes, a writer or a durability result. *)

  val ack_source_terminal_with_before_write :
    before_write:(unit -> unit) ->
    ?after_commit:(Keeper_event_queue.t -> unit) ->
    base_path:string -> keeper_name:string -> acked_at:float ->
    source_terminal:accepted_source_terminal -> unit ->
    (transition_result, string) result
  (** Pause after encoding a new transition WAL row, before its actual durable
      append, inside the production source-terminal ACK and durable owner lock.
      No callback runs for an already-applied transition. *)

  val move_aside_with_sync :
    sync_intent:(string -> (unit, string) result) ->
    base_path:string -> keeper_name:string ->
    rejected_path_of:(string -> string) -> (unit, string) result
  (** Exercise failure of the mandatory intent sync before any source move. *)

  val move_aside_with_rename :
    rename:(string -> string -> unit) -> before_clear:(unit -> unit) ->
    base_path:string -> keeper_name:string ->
    rejected_path_of:(string -> string) -> (unit, string) result
  (** Call-scoped failure/interruption seam through production quarantine. *)

  val move_aside_with_read_interleave :
    after_read:(unit -> unit) ->
    base_path:string -> keeper_name:string ->
    rejected_path_of:(string -> string) -> (unit, string) result
  (** Interleave the authoritative snapshot read and its identity check under
      the same lock and admission policy used by explicit quarantine. *)

  val validate_existing_state_with_interleave :
    after_read:(unit -> unit) ->
    before_reread:(unit -> unit) ->
    base_path:string -> keeper_name:string ->
    (Keeper_event_queue_state.t, string) result
  (** Interleave another process's writes with the production validation:
      [after_read] runs between reading a snapshot and checking its identity,
      [before_reread] before each repeated read. *)

  val enqueue_stimulus_once_with_confirmation :
    confirm_snapshot:(string -> Keeper_event_queue_state.t -> (unit, string) result) ->
    already_delivered:(unit -> (bool, string) result) ->
    base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
    (unit, string) result
  (** Call-scoped fault seam through the production one-shot transaction.
      The writer is used for the first publication and for same-source
      retries until one of its writes is confirmed; a retry after that writes
      nothing. *)

  val load_selections_with_contention :
    on_contention:(string -> unit) ->
    base_path:string -> string list -> selections_with_errors list
  (** Notify the calling fiber when a worker handed it a contested name,
      before the cancellable wait. No owner lock is held by the reader. *)

  val load_state_with_read_interleave
    : after_read:(unit -> unit)
    -> base_path:string
    -> keeper_name:string
    -> (Keeper_event_queue_state.t, string) result
  (** Call-scoped interleave between reading bytes and validating their file
      identity. Exercises the production loader without a global test hook. *)

  val observe_state_result_with_interleave :
    between_samples:(unit -> unit) ->
    base_path:string ->
    keeper_name:string ->
    (Keeper_event_queue_state.t, snapshot_read_error list) result

  val observe_snapshot_with_errors_with_interleave :
    between_samples:(unit -> unit) ->
    base_path:string ->
    keeper_name:string ->
    snapshot_with_errors

  val snapshot_cache_reads : unit -> int
  val snapshot_cache_hits : unit -> int

  val reset_snapshot_cache_for_testing : unit -> unit
  (** The decoded snapshot is reused while the file it came from has not
      moved. A test asserts on these because the state being right does not
      say whether it was parsed again: an unchanged file must be a hit, and a
      rewritten one must not.

      The reset drops that decoded snapshot and the hit/miss counters only. It
      keeps the durable confirmations this process recorded: a reset re-reads
      the file, it does not start a new process, so bytes this process already
      confirmed stay confirmed and a same-binding replay stays a no-op. *)
end

val load_state_result :
  base_path:string -> keeper_name:string -> (Keeper_event_queue_state.t, string) result
(** Strict state read used by tests and operator projection. A malformed
    current envelope or unknown schema is an [Error], never an empty
    queue. Committed current-schema WAL rows are replayed idempotently.
    The log can retire after strict confirmation when the original snapshot
    covers every row by projection evidence or an exact outbox copy. A row
    recovered only from the WAL needs a new checkpoint. Pending outbox copies
    must still be projected and retired. *)

val durable_state_exists_result :
  base_path:string -> keeper_name:string -> (bool, string) result
(** Whether the Keeper's snapshot, WAL or quarantine intent has a directory
    entry, including a dangling link. Inspection failures return [Error]. A
    missing queue loads as empty through {!load_result}; this tells the two apart. *)

val validate_existing_state_read_only_result :
  base_path:string -> keeper_name:string -> (Keeper_event_queue_state.t, string) result
(** Decode existing durable state and replay its WAL without checkpointing
    or WAL compaction. A present WAL must be a regular file before the locked
    JSONL read; indirect and non-regular entries are refused. A WAL-only owner is replayed from the row's exact
    complete pre-transition state;
    absence of both artifacts is an explicit error, matching
    {!load_state_result}. *)

type durable_file =
  | Snapshot
  | Transition_wal
  | Quarantine_intent

type file_failure_cause =
  | Io_failure
  | Inspection_failure
  | Coherence_failure
  | Invalid_json
  | Invalid_content
  | Invalid_entry
  | Incomplete_wal_tail
  | Quarantine_incomplete

type file_failure =
  { file : durable_file
  ; path : string  (** The file the read failed on. *)
  ; cause : file_failure_cause
  ; detail : string
  ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
  }

type state_failure =
  | State_missing of string  (** No snapshot, WAL or quarantine intent exists. *)
  | File_rejected of file_failure
      (** The snapshot, or the transition WAL replayed on top of it (or
          alone), did not read or decode; [Quarantine_intent] names an
          incomplete quarantine that refuses ordinary queue access. *)

type read_only_failure =
  | Owner_unresolved of string
  | Read_raised of string
  | State_failed of state_failure

type recovery_decision =
  | Refuse_recovery
  | Start_quarantine
  | Resume_quarantine

val recovery_decision : read_only_failure -> recovery_decision
(** One recovery policy for boot and the locked re-read. I/O, inspection,
    coherence, owner, missing-state and descriptor cleanup failures refuse
    recovery. JSON/content, deliberate entry-kind and incomplete WAL-tail
    rejection permit starting an explicit quarantine. Only an actually
    observed quarantine intent without cleanup failure permits explicit
    resume; its journal must still validate, and each entry identity must
    validate before that entry moves. Ordinary readers never resume a journal
    implicitly. *)

val read_only_failure_to_string : read_only_failure -> string

val validate_existing_state_read_only_classified_result :
  base_path:string ->
  keeper_name:string ->
  (Keeper_event_queue_state.t, read_only_failure) result
(** {!validate_existing_state_read_only_result} with the failure kept typed,
    including its original read/parse/content cause and any independent
    descriptor cleanup failure, so a boot refusal names the file that failed.
    No diagnostic re-read supplies this cause. The string form is
    [read_only_failure_to_string] of this one.

    The caller may be another process than the server that writes the queue. A
    read that fails while that server replaces the failing file (or advances
    the snapshot before WAL replay) is repeated a bounded number of times,
    releasing the in-process owner lock and yielding cooperatively between
    attempts. If the files keep changing across every attempt, validation fails
    closed with [Coherence_failure]. Failures over unchanged failing files,
    [Quarantine_incomplete], and descriptor cleanup failures are returned at
    once. *)

type moved_aside =
  { path : string  (** The rejected file, as the read under the lock found it. *)
  ; rejected_path : string  (** Where [path] went. *)
  ; moved_with : (string * string) option
      (** The other file of the pair and where it went, when it existed. *)
  }

val move_aside_undecodable_result :
  base_path:string ->
  keeper_name:string ->
  rejected_path_of:(string -> string) ->
  (moved_aside, string) result
(** Explicit boot quarantine. Re-read under the owner lock; readable or absent
    state and operational read failures are left in place. Only an original
    JSON, content, deliberate entry-kind or incomplete WAL-tail rejection can
    start a new quarantine. Before moving either entry, strict-sync an intent
    recording both original entries and their unused rejected sibling paths.
    Move the WAL first, then the snapshot, preserving dangling links as entries.
    Every ordinary read, mutation and boot scan refuses while the intent exists,
    even if both originals are absent. A later explicit quarantine resumes the
    recorded moves after verifying entry identities and bytes; it never computes
    new destinations or overwrites existing entries. No rollback is attempted.
    Only after both moves and directory sync does it clear and sync the intent.
    The next load can then start empty. Malformed intent or conflicting entries
    require owner repair and remain a refusal; they are never deleted here. *)

val cancel_pending_accepted_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  applied_at:float ->
  cancellation:accepted_cancellation ->
  unit ->
  (transition_result, string) result
(** Append and fsync an external cancellation before checkpointing the
    exact pending source removal. This entry point rejects automatic ids
    before replay. WAL replay uses the committed pre-removal state. The reason
    is stored with its control characters turned into spaces. *)

val cancel_pending_if_present_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  applied_at:float ->
  cancellation:accepted_cancellation ->
  unit ->
  (pending_cancellation_result, string) result
(** Withdraw a scheduled wake by its exact Keeper, source and admission
    address. A source another transition already removed
    answers [Cancellation_source_withdrawn] under the same lock and nothing is
    written ({!Keeper_event_queue_state.pending_cancellation_source_withdrawn}). *)

val transfer_pending_accepted_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  applied_at:float ->
  transfer:accepted_transfer ->
  unit ->
  (transition_result, string) result
(** Append and fsync the canonical source-bearing transfer transition before
    checkpointing removal of the exact pending source. *)

val ack_pending_source_terminal_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  acked_at:float ->
  source_terminal:accepted_source_terminal ->
  unit ->
  (transition_result, string) result
(** Append and fsync the canonical source-bearing ACK transition before
    checkpointing removal of the exact pending source. *)

val terminalize_pending_turn_completed_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  applied_at:float ->
  selection:Keeper_event_queue_state.pending_selection ->
  unit ->
  (pending_turn_terminal_result, string) result
(** Atomically construct and commit a source-bearing completion receipt for one
    successful admitted turn. The selection carries the exact source
    incarnation. An entry another transition removed while the turn ran
    answers [Turn_selection_withdrawn] under the same lock, and nothing is
    written ({!Keeper_event_queue_state.pending_turn_selection_withdrawn}). *)

val project_transition_outbox_result :
  append_before_retire:(Keeper_event_queue_state.t -> outbox_entry -> (unit, string) result) ->
  retain_previous:(transition_receipt -> bool) ->
  base_path:string ->
  keeper_name:string ->
  (unit, string) result
(** Read the FIFO head pending transition under the canonical lane identity,
    invoke the supplied ledger append with the preceding durable state, and
    retire only after that append succeeds, keeping any remaining FIFO outbox
    entries intact in the checkpoint. [retain_previous] decides, once at this
    retirement, whether the prior receipt enters the projected-dispositions
    list or is dropped (#38527). Raw outbox entries and the retirement
    primitive are not exported independently. *)

val project_transition_outbox_entry_result :
  transition_id:string ->
  append_before_retire:(Keeper_event_queue_state.t -> outbox_entry -> (unit, string) result) ->
  retain_previous:(transition_receipt -> bool) ->
  base_path:string ->
  keeper_name:string ->
  (unit, string) result
(** Like {!project_transition_outbox_result}, targeting the specific outbox
    entry matching [transition_id] so concurrent transitions project without
    head-of-line blocking while preserving all other FIFO outbox entries. *)

val persist :
  base_path:string -> keeper_name:string -> Keeper_event_queue.t -> unit

val update :
  base_path:string -> keeper_name:string -> (Keeper_event_queue.t -> Keeper_event_queue.t) -> unit

val update_result :
  ?after_commit:(unit -> unit) ->
  base_path:string ->
  keeper_name:string ->
  (Keeper_event_queue.t -> Keeper_event_queue.t) ->
  (unit, string) result

val update_checked_result :
  ?after_commit:(unit -> unit) ->
  base_path:string ->
  keeper_name:string ->
  (Keeper_event_queue.t -> (Keeper_event_queue.t, string) result) ->
  (unit, string) result

val update_checked_for_owner :
  owner_identity ->
  after_commit:(Keeper_event_queue.t -> unit) ->
  (Keeper_event_queue.t -> (Keeper_event_queue.t, string) result) ->
  (unit, string) result
(** Commit and publish under the same resolved queue owner. New scheduled
    entries require a fresh occurrence at that owner, including its archive.
    The callback must retain all scheduled entries. Returns use transfer
    projection and removals use the source-bearing transition APIs. *)

val reprioritize_pending_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  selection:Keeper_event_queue_state.pending_selection ->
  urgency:Keeper_event_queue.urgency ->
  unit ->
  (int64, string) result
(** Source-incarnation-fenced priority change. Unrelated queue mutations do
    not invalidate the selected source. *)

type checkpoint_retention =
  { withdrawn : Keeper_event_queue_state.pending_selection list
  ; failures : (Keeper_event_queue_state.pending_selection * string) list
  }

val retain_checkpoint_batch_report :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string ->
  selections:Keeper_event_queue_state.pending_selection list ->
  unit -> (checkpoint_retention, string) result
(** The same transaction as {!retain_checkpoint_batch_result}. Report the
    original selections found withdrawn under the owner lock in input
    order. An outer error supplies no confirmed withdrawal. *)

val retain_checkpoint_batch_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string ->
  selections:Keeper_event_queue_state.pending_selection list ->
  unit -> ((Keeper_event_queue_state.pending_selection * string) list, string) result
(** Retain a checkpoint batch in one owner-locked, strictly confirmed snapshot
    transaction. Count only valid admitted selections, then rotate their
    sources within urgency lanes. Connector conversations include every
    pending member so an admitted prefix cannot move behind its own suffix.
    Original payload, first admission and execution scope remain bound.
    Selections withdrawn while the turn ran are skipped under the owner lock;
    they are neither restored nor reported as retention failures. Changed
    selections appear in the failure list and prevent rotating their own
    conversation; valid siblings still retain their counts and independent
    conversations/results rotate. An outer Error means the batch commit was
    not confirmed. Old successful selections become stale; no source is ACKed. *)

type enqueue_stimulus_result =
  | Enqueued
  | Already_present

val enqueue_stimulus_if_absent_result :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  Keeper_event_queue.stimulus ->
  (enqueue_stimulus_result, string) result
(** Atomically enqueue only when the same typed stimulus is absent from the
    full durable state, pending and transition outbox. Retry a visible but
    unconfirmed write through the same strict snapshot and publication path.
    A new scheduled entry also needs a fresh occurrence at this owner. *)

val enqueue_tool_results :
  after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string -> Keeper_event_queue.tool_result_ready list ->
  (Keeper_event_queue_state.result_wakes, string) result
(** Confirm one durable snapshot for the whole discovery pass. The caller
    may publish a wake only after strict confirmation, including on retry. *)

val unique_delivery_seen_result :
  already_delivered:(unit -> (bool, string) result) ->
  base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
  (bool, string) result
(** Observe the same pending, outbox and earlier evidence used by
    {!enqueue_or_claim_once_result}, without claiming or inserting.
    [already_delivered] runs under the owner lock only for an absent
    source. A negative result grants no permission to insert later. *)

val enqueue_or_claim_once_result :
  already_delivered:(unit -> (bool, string) result) ->
  claim:(unit -> ('a option, string) result) ->
  after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
  ((enqueue_stimulus_result, 'a) Either.t, string) result
(** Under the owner lock, after proving absence from the queue, outbox
    and the source's durable receipts, [claim] may commit the source to a different
    durable owner. Return [Some] only for a committed claim or its exact
    replay. [None] admits to the normal queue before releasing the lock.
    No model, network I/O or re-entry into this queue is permitted in [claim]. *)

val enqueue_stimulus_once_result :
  already_delivered:(unit -> (bool, string) result) ->
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string -> keeper_name:string -> Keeper_event_queue.stimulus ->
  (enqueue_stimulus_result, string) result
(** One-shot completion delivery under the owner lock. A same-source payload
    conflict is rejected; two sources are one event when
    {!Keeper_event_queue.admission_identity_equal} holds, so a
    [Patchbay_event] delivered again with another wake is a replay, not a
    conflict. Exact pending/outbox replays and consumed sources
    return [Already_present] only after strict snapshot durability is
    confirmed: by this call, or by an earlier strict commit in this process
    whose snapshot and transition WAL are still the files on disk. That replay
    writes nothing and does not run [after_commit] again.
    [already_delivered] must return an error when absence is unproven. It
    runs only when the source is absent from the full state. Forks have
    their own date-independent identity receipt in place of this lookup. *)

val with_stimulus_admission :
  ?after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  ((Keeper_event_queue.stimulus -> (enqueue_stimulus_result, string) result) -> 'a) ->
  ('a, string) result
(** Run [f] while holding this Keeper's queue owner lock. [f] receives
    [admit], which commits one stimulus before it returns: the
    {!enqueue_stimulus_once_result} deduplication, same-source conflict
    rejection and strict snapshot durability, with no delivery-evidence read.
    Whatever [f] writes after a successful [admit] lands before any other
    queue transaction for this Keeper, an ACK of that stimulus included.
    [admit] called after [f] returns commits nothing and returns [Error].
    An outer [Error] means the owner did not resolve or the lock or [f]
    raised; a stimulus [f] already admitted stays committed. *)

type 'authorization_error guarded_transfer_projection_result =
  | Transfer_projection_result of transfer_projection_result
  | First_projection_rejected of 'authorization_error

val check_fresh_transfer_result :
  history:transfer_history -> base_path:string -> keeper_name:string ->
  transfer:accepted_transfer -> (unit, string) result
(** Read-only destination check under its owner lock before committing a
    new source operation. Replays must use the guarded projection. *)

val project_accepted_transfer_guarded_result :
  history:transfer_history ->
  authorize_first_projection:(unit -> (unit, 'authorization_error) result) ->
  after_commit:(Keeper_event_queue.t -> unit) ->
  base_path:string ->
  keeper_name:string ->
  transfer:accepted_transfer ->
  ('authorization_error guarded_transfer_projection_result, string) result
(** Atomically distinguish an exact durable replay from a first target effect.
    [authorize_first_projection] runs under the target queue lock only when the
    exact accepted transfer is not already durable. A replay therefore
    converges after target identity rotation, while a first projection cannot
    create state for an absent or replaced Keeper. *)

type queue_residence_unknown_reason = Keeper_event_queue_fleet_projection.queue_residence_unknown_reason =
  | First_admission_not_recorded
  | Queue_observation_incomplete
  | Clock_observation_invalid
      (** Queue storage observation is unavailable/incomplete. *)

type queue_residence = Keeper_event_queue_fleet_projection.queue_residence =
  | Empty
  | Observed of { oldest_admitted_at : float; oldest_age_seconds : float }
  | Unknown of queue_residence_unknown_reason
(** Complete observed admission evidence, an empty queue, or explicit unknown
    evidence. Source age does not supply missing admission clocks. *)

val queue_residence_to_yojson : queue_residence -> Yojson.Safe.t
val queue_residence_of_yojson : Yojson.Safe.t -> queue_residence option
val queue_residence_of_selections :
  now:float -> complete:bool -> Keeper_event_queue_state.pending_selection list -> queue_residence

type owner_lifecycle = Keeper_event_queue_fleet_projection.owner_lifecycle =
  | Runnable
  | Recoverable
  | Retained_disabled
  | Paused_dead
  | Shutdown_fenced
  | Lifecycle_unknown of string

(** Fleet projection split by the caller's canonical durable owner-lifecycle
    read. [Runnable] requires a live owner fiber; [Recoverable] is permitted
    owner truth with durable demand but no live fiber. Disabled, paused/dead,
    and shutdown-fenced owners remain distinct closed variants. Queue
    persistence deliberately does not infer owner truth from event contents or
    elapsed time. [counts_complete] and [read_errors] report queue storage
    reads only. [Lifecycle_unknown] leaves successfully read counts complete
    and retains its cause as [owner_lifecycle_detail] on the keeper and backlog
    rows; its pending work remains in [unclassified_count].
    The document reports observations only: it carries
    no [status] and no [operator_action_required], because deciding which
    backlog needs an operator belongs to the health surface that serves it. *)
val fleet_summary_json :
  now:float ->
  base_path:string ->
  owner_lifecycle:(keeper_name:string -> owner_lifecycle) ->
  Yojson.Safe.t
