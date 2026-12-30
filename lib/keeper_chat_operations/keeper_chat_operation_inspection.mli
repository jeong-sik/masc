(** Reads the store file of a Keeper from outside its Owner, without changing it. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

type outstanding_snapshot =
  | Missing_store
  | Stored_operations of { chat_operations : Operation.t list; semantic_executions : Semantic.t list; input_checkpoints : Keeper_checkpoint_ref.t list; input_history : Keeper_chat_operation_store.input_history }

type durable_snapshot =
  | Missing_durable_store
  | Stored_durable_records of
      { chat_operations : Operation.t list
      ; batch_member_inputs : Yojson.Safe.t list
      ; semantic_executions : Semantic.t list
      ; input_checkpoints : Keeper_checkpoint_ref.t list
      ; input_history : Keeper_chat_operation_store.input_history
      }

val inspect_outstanding : path:string -> (outstanding_snapshot, Keeper_chat_operation_store.error) result
(** Read-only current-schema/integrity checked snapshot of queued/running
    operations, nonterminal semantic executions except a direct
    [Interrupted_execution] whose operation already ended and which names no
    native call, checkpoint or Gate approval, and every
    trace's current input checkpoint. A checkpoint whose pending_input is None
    is still ownership evidence. Never creates, upgrades or recovers a store.
    Missing files remain distinct from a validated empty queue. Mutation callers
    must exclude the sole writer and creation for the whole enclosing commit. *)

val inspect_durable_records : path:string -> (durable_snapshot, Keeper_chat_operation_store.error) result
(** Read-only schema/integrity checked snapshot of every durable record in the
    operation store, including terminal operations, frozen batch-member
    original inputs, and settled semantic executions. Used by whole-workspace
    blob reference scanning so no reference retained in an authoritative SQLite
    column can be collected. *)

val inspect_pending_inputs : path:string -> (Operation.t list option, Keeper_chat_operation_store.error) result
(** Read-only, schema-checked transaction over queued/running inputs only.
    Does not scan terminal history or run a whole-database integrity audit.
    [None] means no database, distinct from an empty validated snapshot. *)

type request_approvals =
  { request_state : Operation.state
  ; handed_over : bool
      (** Only a semantic [Handed_over]. A cancellation may retain
          approvals too, and an answered operation also succeeds. *)
  ; approval_ids : string list
      (** What its run names ({!Semantic.gate_approval_ids}). *)
  }

val inspect_request_approvals :
  path:string ->
  operation_id:Operation.Operation_id.t ->
  (request_approvals option, Keeper_chat_operation_store.error) result
(** Facts about one request from one read-only, schema-checked
    transaction. [None]: there is no database, or no such request in it. Never
    creates, upgrades or recovers a store, and runs no whole-database integrity
    audit. *)

val inspect_batch_leader : path:string -> operation_id:Operation.Operation_id.t ->
  (Operation.Operation_id.t option, Keeper_chat_operation_store.error) result
(** Resolve an accepted member to its execution in a read-only transaction.
    An absent journal, operation or membership provides no alternate identity.
    A broken membership or unreadable journal is an error. *)

type native_history =
  { execution_operation_id : Operation.Operation_id.t
      (** The execution leader, including when a batch member was requested. *)
  ; calls : Keeper_native_call.history_ref list
  }

val inspect_native_history : path:string -> operation_id:Operation.Operation_id.t ->
  (native_history option, Keeper_chat_operation_store.error) result
(** Read one operation's immutable call associations in a read-only transaction,
    resolving its stored batch leader and checking the admitted digest. Reads
    settled records too, without installing an Owner, recovery or writes.
    [None] means the database is absent; an absent operation is [Unknown_operation].
    An existing operation with no native calls has an explicit empty list.
    This loads one semantic record; a public transport must page its call list.
    No input body, checkpoint payload or continuation authority is returned. *)

val inspect_file : path:string -> (Sqlite3.db -> ('a option, Keeper_chat_operation_store.error) result) -> ('a option, Keeper_chat_operation_store.error) result
