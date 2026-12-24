(** The worker's own records, one SQLite file each. Several workers can use one
    at the same time. An [Error] is the trouble that SQLite or the file system
    has with the file, and is written to stderr, too; nothing of that call was
    kept. *)

type db

val read : string -> (db -> ('a, string) result) -> ('a option, string) result
(** [None]: nothing was ever kept there. The function sees one state of the
    file, whatever others write. *)

val write : string -> tables:string list -> (db -> ('a, string) result) -> ('a, string) result
(** Makes the file and the tables when they are missing. No other writer comes
    in between, and what the function did is kept only when it ends in [Ok]. *)

type value
type row

val text : string -> value
val number : int -> value
val real : float -> value
val bytes : string -> value

val rows : db -> string -> value list -> (row -> ('a, string) result) -> ('a list, string) result

val change : db -> string -> value list -> (int, string) result
(** How many rows changed. *)

(** {1 One column of a row} [Error] when it holds something else. *)

val text_at : row -> int -> (string, string) result
val number_at : row -> int -> (int, string) result
val real_at : row -> int -> (float, string) result
val bytes_at : row -> int -> (string, string) result

val only : 'a list -> ('a, string) result
(** Of a question that has one row for an answer. *)
