(** Questions and changes to an open SQLite file. An [Error] is the trouble
    SQLite has with it, or a record that holds something else than asked. *)

type db = Sqlite3.db
type value = Sqlite3.Data.t
type row = Sqlite3.Data.t array

val text : string -> value
val number : int -> value
val real : float -> value
val bytes : string -> value
val text_or_null : string option -> value
val number_or_null : int option -> value

val run : db -> string -> (unit, string) result
(** Statements without values or rows. *)

val rows : db -> string -> value list -> (row -> ('a, string) result) -> ('a list, string) result

val change : db -> string -> value list -> (int, string) result
(** How many rows changed. *)

(** {1 One column of a row} [Error] when it holds something else. *)

val text_at : row -> int -> (string, string) result
val text_or_null_at : row -> int -> (string option, string) result
val number_at : row -> int -> (int, string) result
val number_or_null_at : row -> int -> (int option, string) result
val real_at : row -> int -> (float, string) result
val bytes_at : row -> int -> (string, string) result

val only : 'a list -> ('a, string) result
(** Of a question that has one row for an answer. *)

val caught : (unit -> ('a, string) result) -> ('a, string) result
(** An exception of SQLite, [Unix] or a [Sys_error] becomes the error. *)

val within : db -> string -> (db -> ('a, string) result) -> ('a, string) result
(** [within db start act]: [start] is the statement that begins the
    transaction. It is committed when [act] ends in [Ok]. After an error, an
    exception or a failed commit it is rolled back. *)

val using : db -> (db -> 'a) -> 'a
(** Closes the file afterwards. *)
