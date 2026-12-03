(** The persisted identity, tables, indexes, triggers and input-history
    basis of a Keeper chat database. Callers choose the transaction and the
    connection mode in which to inspect or initialize it. *)
type input_history = Fresh_input_history | Prior_input_history_unavailable

val initialize : Sqlite3.db -> (unit, Keeper_chat_operation_store_error.t) result
val validate : Sqlite3.db -> (unit, Keeper_chat_operation_store_error.t) result
val read_input_history : Sqlite3.db -> (input_history, Keeper_chat_operation_store_error.t) result
val validate_saved_state : Sqlite3.db -> (unit, Keeper_chat_operation_store_error.t) result
(** Includes decoding every persisted semantic execution against its indexed fields. *)
val validate_open_candidate : Sqlite3.db -> (unit, Keeper_chat_operation_store_error.t) result
(** An empty database is eligible for initialization only with an unset identity. *)
val application_id : int64
val table_column_counts : (string * int) list
