(** Sole-writer SQLite storage for Keeper chat operations.
    [sequence] is the current queue position; [created_at] is the admission time.
    This module opens the file, reads its operations and commits every change;
    the modules that name this one's [t] change one part of it each. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

type t = private
  { db : Sqlite3.db
  ; path : string
  (* [close] used to test this and then set it. Two closers could both see
     [false] and both call [Sqlite3.db_close] on the same handle. As an
     [Atomic] the test and the set are one step, so exactly one caller
     reaches the close. *)
  ; closed : bool Atomic.t
  (* References the semantic writes of the open transaction stopped naming.
     The transaction checks them against every owning execution before it
     commits, and empties this either way. *)
  ; dropped : Keeper_checkpoint_ref.t list Atomic.t
  (* References committed transactions released, until
     [take_released_checkpoints] hands them to the caller that removes the
     files. *)
  ; released : Keeper_checkpoint_ref.t list Atomic.t
  }

type error = Keeper_chat_sqlite.Store_error.t =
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

type input_history = Keeper_chat_operation_schema.input_history = Fresh_input_history | Prior_input_history_unavailable
(** A prior journal cannot prove that a missing trace row never had input.
    This durable global floor also covers omitted historical traces. *)

type input_checkpoint_observation =
  | Input_unobserved
  | Input_observed of Keeper_checkpoint_ref.t
  | Prior_input_unavailable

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

type 'source delivery_scope =
  { current_input : 'source
  ; read_source : Yojson.Safe.t -> ('source, string) result
  ; hears_failure : input:'source -> failed:'source -> bool
  }

type delivery_notices =
  { replies : Operation.t list
  ; unreadable_sources : int
  }

val undelivered_replies
  :  t
  -> scope:'source delivery_scope
  -> (delivery_notices, error) result
(** Replies recorded as [Delivery_failed] after a turn ended, oldest first.
    [hears_failure] selects which notices an input receives. Only a later
    settled input that could hear a notice retires it. An operation resumed
    from a checkpoint began at its first run.
    [read_source] receives only the recorded source. A source it cannot
    decode is counted, never shown and never used to retire a notice. *)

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

val batch_operations : t -> operation_id:Operation.Operation_id.t -> (Operation.t list, error) result
(** Ordered original member inputs and digests, including the execution owner.
    The claimed owner carries the aggregate input; this read preserves each
    original user message for transcript delivery. Terminal bodies are released.
    A singleton returns itself. *)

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

val next_recovery_commit_fault : Keeper_chat_sqlite.Transaction.commit_fault option Atomic.t

val next_runtime_retry_read_fault : bool Atomic.t

val next_preparation_retry_read_fault : bool Atomic.t

val close_db : Masc_sqlite3.Sqlite3.db -> bool

val ensure_open : t -> (unit, error) result

val canonical_json : string -> Yojson.Safe.t -> (string, error) result

val get_with_db : Masc_sqlite3.Sqlite3.db -> Keeper_chat_operation.Operation_id.t -> (Keeper_chat_operation.t option, Keeper_chat_sqlite.Store_error.t) result

val batch_execution_with_db : Masc_sqlite3.Sqlite3.db -> Keeper_chat_operation.Operation_id.t -> (Keeper_chat_operation.batch_membership option, Keeper_chat_sqlite.Store_error.t) result

val project_batch_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (Operation.t, Keeper_chat_sqlite.Store_error.t) result

val sqlite_journal : Sqlite_file.journal

val semantic_get_with_db : Masc_sqlite3.Sqlite3.db -> Keeper_execution_scope_id.t -> (Keeper_semantic_execution.t option, Keeper_chat_sqlite.Store_error.t) result

val semantic_rows : Masc_sqlite3.Sqlite3.db -> active_only:bool -> (Semantic.t list, Keeper_chat_sqlite.Store_error.t) result

val input_observation_with_db : Masc_sqlite3.Sqlite3.db -> trace_id:Keeper_id.Trace_id.t -> (input_checkpoint_observation, Keeper_chat_sqlite.Store_error.t) result

val input_checkpoint_rows : Masc_sqlite3.Sqlite3.db -> (Keeper_checkpoint_ref.t list, Keeper_chat_sqlite.Store_error.t) result

val owning_semantic_rows : Masc_sqlite3.Sqlite3.db -> (Semantic.t list, Keeper_chat_sqlite.Store_error.t) result

val record_dropped : t -> before:Semantic.t -> after:Semantic.t -> unit

val in_transaction : t -> begin_operation:string -> store_error:(error -> 'a) -> (unit -> ('b, 'a) result) -> ('b, 'a) result

val with_transaction : t -> (unit -> ('a, error) result) -> ('a, error) result

val next_sequence : Masc_sqlite3.Sqlite3.db -> (Int64.t, Keeper_chat_sqlite.Store_error.t) result

val reducer_error : Keeper_chat_operation.Operation_id.t -> Keeper_chat_operation_reducer.error -> error

val operation_or_unknown : Masc_sqlite3.Sqlite3.db -> Keeper_chat_operation.Operation_id.t -> (Keeper_chat_operation.t, Keeper_chat_sqlite.Store_error.t) result

val readback_exact : t -> Operation.t -> 'a -> (Operation.t, 'a) result

val persist_and_readback : t -> (unit -> (Operation.t, error) result) -> (Operation.t, error) result
