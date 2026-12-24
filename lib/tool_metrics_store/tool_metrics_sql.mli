(** Statements on the tool metrics database, with every SQLite failure turned
    into an [Error] that names the operation. *)

val sqlite_error : Sqlite3.db -> string -> Sqlite3.Rc.t -> string
val exec : Sqlite3.db -> operation:string -> string -> (unit, string) result

val prepare : Sqlite3.db -> operation:string -> string -> (Sqlite3.stmt, string) result
(** For a statement the caller keeps and finalizes with {!finalize_quietly}. *)

val finalize_quietly : Sqlite3.stmt -> unit

val with_statement
  :  Sqlite3.db
  -> operation:string
  -> string
  -> (Sqlite3.stmt -> ('a, string) result)
  -> ('a, string) result
(** Finalizes the statement whatever the body does. *)

val bind_all
  :  Sqlite3.db
  -> Sqlite3.stmt
  -> operation:string
  -> Sqlite3.Data.t list
  -> (unit, string) result
(** Binds the values to parameters 1, 2 and so on. *)

val expect_done : Sqlite3.db -> Sqlite3.stmt -> operation:string -> (unit, string) result

val fold_statement
  :  Sqlite3.db
  -> Sqlite3.stmt
  -> operation:string
  -> f:(Sqlite3.stmt -> (unit, string) result)
  -> (int, string) result
(** Calls [f] for every row the statement yields and returns how many rows it
    yielded. *)

val single_int : Sqlite3.db -> operation:string -> string -> (int, string) result
