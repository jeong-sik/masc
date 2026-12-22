(** The persisted identity, tables, indexes, triggers and input-history
    basis of a Keeper chat database. Callers choose the transaction and the
    connection mode in which to inspect or initialize it. *)
type input_history = Fresh_input_history | Prior_input_history_unavailable

val initialize_schema : Sqlite3.db -> (unit, Keeper_chat_sqlite.Store_error.t) result
val validate_schema : Sqlite3.db -> (unit, Keeper_chat_sqlite.Store_error.t) result
val ensure_failure_issue : Sqlite3.db -> (unit, Keeper_chat_sqlite.Store_error.t) result
(** Called under the terminal writer lock. Add the nullable issue column only
    to the exact v3 layout without it, within the same transaction. *)

val read_input_history : Sqlite3.db -> (input_history, Keeper_chat_sqlite.Store_error.t) result
val validate_saved_state : Sqlite3.db -> (unit, Keeper_chat_sqlite.Store_error.t) result
(** Includes decoding every persisted semantic execution against its indexed fields. *)
val validate_open_candidate : Sqlite3.db -> (unit, Keeper_chat_sqlite.Store_error.t) result
(** An empty database is eligible for initialization only with an unset identity. *)
val application_id : int64
