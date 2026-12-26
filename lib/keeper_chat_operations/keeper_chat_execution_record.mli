(** Reads and writes the execution record of an operation: its phase, what it waits for, and the exact step to the next one. *)

module Operation = Keeper_chat_operation
module Semantic = Keeper_semantic_execution

(** Semantic execution records share the Owner's SQLite journal. Suspended or
    recovering records reserve only their own sources, never the running slot. *)
type semantic_error =
  | Semantic_store_error of Keeper_chat_operation_store.error
  | Admission_conflict of Keeper_execution_scope_id.t
  | Sources_owned of Keeper_execution_scope_id.t list
  | Invalid_execution of Semantic.error

type semantic_admission = Semantic_created of Semantic.t | Semantic_existing of Semantic.t

val semantic_error_to_string : semantic_error -> string

val semantic_get : Keeper_chat_operation_store.t -> Keeper_execution_scope_id.t -> (Semantic.t option, semantic_error) result

val semantic_outstanding : Keeper_chat_operation_store.t -> (Semantic.t list, semantic_error) result

val semantic_prepare :
  Keeper_chat_operation_store.t -> id:Keeper_execution_scope_id.t -> input:Yojson.Safe.t -> sources:Semantic.source_member list -> now:float ->
  (semantic_admission, semantic_error) result
(** The identity is Direct_operation or Autonomous_admission without aliases.
    The canonical typed JSON key includes both origin and scalar. Commits the
    identity, initialized empty repetition frame, source membership and
    Preparing phase together. Reusing identity never clears recorded evidence.
    An uncertain commit is an error; reload by that identity before deciding a
    retry. Different outstanding operations may coexist with disjoint sources. *)

val semantic_is_running : Semantic.phase -> bool

val outstanding_semantic_rows : Masc_sqlite3.Sqlite3.db -> (Semantic.t list, Keeper_chat_sqlite.Store_error.t) result

val input_wait_state : Semantic.t option -> Semantic.input_wait option

val gate_state : Semantic.t option -> Semantic.gate_wait_state option

val update_semantic : Keeper_chat_operation_store.t -> expected:Semantic.t -> Semantic.t -> (unit, Keeper_chat_operation_store.error) result

val place_due_waits : Keeper_chat_operation_store.t -> now:float -> moving_last:Keeper_chat_operation.Operation_id.t option -> (Keeper_chat_operation.Operation_id.t * Semantic.t option) list -> (unit, Keeper_chat_sqlite.Store_error.t) result

val record_claimed_execution_with_db : Keeper_chat_operation_store.t -> now:float -> Operation.t -> (unit, Keeper_chat_operation_store.error) result
(** Records the execution of an operation the open transaction claims, in
    [Ready]. A continuation claimed again keeps its record. *)

type running_execution = { recorded : Semantic.t; begun : Semantic.t }

val begin_execution : now:float -> Semantic.t option -> (running_execution, Keeper_chat_operation_store.error) result
(** The execution of a Running operation once a model or a client may act on
    it. [recorded] is what the store holds and [begun] what the caller goes on
    from; they differ only for a [Ready] record, whose begin the caller commits
    with its own change. *)

val undispatched : Semantic.t option -> Semantic.t option
(** The record while it is [Ready]: the operation's own request was let through
    to neither a provider nor an official client. What prepares the turn before
    that can call a model without tools (reading an attachment, compacting the
    memory, asking whether a model answers at all) and runs again when the
    operation does. *)

val keeps_place : Semantic.t option -> bool
(** Whether a queued operation keeps its place when an interactive request
    comes in: a restart took the slot from it, and it did not give it up. *)

val undo_claim_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (unit, Keeper_chat_operation_store.error) result
(** Puts a Running operation whose record is {!undispatched} back in the queue
    at the place it had, and drops the record. A frozen batch keeps its [Ready]
    record, so a queued row with one is a batch that was claimed and not sent. *)

val direct_execution_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (Keeper_semantic_execution.t option, Keeper_chat_sqlite.Store_error.t) result

val requeue_continuation_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (Keeper_chat_operation_reducer.Operation.t, Keeper_chat_operation_store.error) result

val requeue_cut_call_with_db : Keeper_chat_operation_store.t -> now:float -> Operation.t -> expected:Semantic.t -> (Keeper_chat_operation_reducer.Operation.t, Keeper_chat_operation_store.error) result
(** Requeues a Running operation whose native call a restart cut, at the place
    it had: a message submitted after it reads a history that holds its turn.
    Its record leaves the running phase in the same transaction, because only
    the operation that holds the Keeper's slot has a running record. The next
    claim puts it back. *)

val reorder_released_execution_with_db : Keeper_chat_operation_store.t -> now:float -> Operation.t -> expected:Keeper_semantic_execution.t -> Semantic.t -> (Keeper_chat_operation_reducer.Operation.t, Keeper_chat_operation_store.error) result

val semantic_transition : now:float -> Semantic.action -> Semantic.t -> (Semantic.t, Keeper_chat_operation_store.error) result

val confirm_semantic_transition : Keeper_chat_operation_store.t -> (Semantic.t * 'a) option ref -> ('a, Keeper_chat_operation_store.error) result -> ('a, Keeper_chat_operation_store.error) result
