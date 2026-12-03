(** Prepared statements, bindings and scalar queries used by the Keeper chat
    store and its persisted schema. The caller owns the database handle. *)
val sqlite_error : Sqlite3.db -> string -> Sqlite3.Rc.t -> string
val exec : Sqlite3.db -> operation:string -> string -> (unit, Keeper_chat_operation_store_error.t) result
val with_statement :
  Sqlite3.db -> operation:string -> string ->
  (Sqlite3.stmt -> ('a, Keeper_chat_operation_store_error.t) result) ->
  ('a, Keeper_chat_operation_store_error.t) result
val expect_done : Sqlite3.db -> Sqlite3.stmt -> operation:string -> (unit, Keeper_chat_operation_store_error.t) result
val bind_text : Sqlite3.db -> Sqlite3.stmt -> operation:string -> int -> string -> (unit, Keeper_chat_operation_store_error.t) result
val bind_int64 : Sqlite3.db -> Sqlite3.stmt -> operation:string -> int -> int64 -> (unit, Keeper_chat_operation_store_error.t) result
val bind_float : Sqlite3.db -> Sqlite3.stmt -> operation:string -> int -> float -> (unit, Keeper_chat_operation_store_error.t) result
val bind_optional_text : Sqlite3.db -> Sqlite3.stmt -> operation:string -> int -> string option -> (unit, Keeper_chat_operation_store_error.t) result
val single_int64 : Sqlite3.db -> operation:string -> string -> (int64, Keeper_chat_operation_store_error.t) result
val single_text : Sqlite3.db -> operation:string -> string -> (string, Keeper_chat_operation_store_error.t) result
