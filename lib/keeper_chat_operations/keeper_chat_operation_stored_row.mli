(** Persistence encodings and decoders for the current SQLite row. Query
    iteration, transaction scope and the policy for unreadable rows belong
    to the caller. *)

val operation_columns : string
(** All columns of [operations] in the order validated against the schema.
    The optional final column stores a classified failure. *)

val operation : Sqlite3.stmt -> (Keeper_chat_operation.t, Keeper_chat_sqlite.Store_error.t) result
val operation_state_name :
  Sqlite3.stmt -> int ->
  (Keeper_chat_operation.State_name.t, Keeper_chat_sqlite.Store_error.t) result

val semantic_columns : string
val semantic : Sqlite3.stmt -> (Keeper_semantic_execution.t, Keeper_chat_sqlite.Store_error.t) result

val input_checkpoint_columns : string
val input_checkpoint : Sqlite3.stmt -> (Keeper_checkpoint_ref.t, Keeper_chat_sqlite.Store_error.t) result

val batch_membership :
  Sqlite3.stmt -> (Keeper_chat_operation.batch_membership, Keeper_chat_sqlite.Store_error.t) result

val batch_member : Sqlite3.stmt ->
  (Keeper_operation_id.t * Yojson.Safe.t option * Agent_core_sha256.t, Keeper_chat_sqlite.Store_error.t) result

val retained_batch_input : Sqlite3.stmt -> (Yojson.Safe.t, Keeper_chat_sqlite.Store_error.t) result

val scope_key : Keeper_execution_scope_id.t -> string
val json_of_stored : string -> string -> (Yojson.Safe.t, Keeper_chat_sqlite.Store_error.t) result
val float_option : Sqlite3.stmt -> int -> float option
val required_option : string -> 'a option -> ('a, Keeper_chat_sqlite.Store_error.t) result
