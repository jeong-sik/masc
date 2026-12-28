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

val insert_semantic : Masc_sqlite3.Sqlite3.db -> Semantic.t -> (unit, Keeper_chat_operation_store.error) result

val direct_execution_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (Keeper_semantic_execution.t option, Keeper_chat_sqlite.Store_error.t) result

val requeue_continuation_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (Keeper_chat_operation_reducer.Operation.t, Keeper_chat_operation_store.error) result
(** Put a running operation that gave its turn up at the end of the queue. *)

val requeue_interrupted_with_db : Masc_sqlite3.Sqlite3.db -> Operation.t -> (Keeper_chat_operation_reducer.Operation.t, Keeper_chat_operation_store.error) result
(** Put a running operation whose run a restart ended back in the queue, where
    it stood. *)

val reorder_released_execution_with_db : Keeper_chat_operation_store.t -> now:float -> Operation.t -> expected:Keeper_semantic_execution.t -> Semantic.t -> (Keeper_chat_operation_reducer.Operation.t, Keeper_chat_operation_store.error) result

val semantic_transition : now:float -> Semantic.action -> Semantic.t -> (Semantic.t, Keeper_chat_operation_store.error) result

val confirm_semantic_transition : Keeper_chat_operation_store.t -> (Semantic.t * 'a) option ref -> ('a, Keeper_chat_operation_store.error) result -> ('a, Keeper_chat_operation_store.error) result
