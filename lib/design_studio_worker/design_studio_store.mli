(** The records of the studio: one SQLite file that rows are only added to.
    Bytes lie beside it ({!Design_studio_bytes}), and are on the disk before a
    row names them. An [Error] is the trouble that SQLite or the file system has
    with the file. It is written to stderr, too, and nothing of that call was
    kept. *)

type t

val create : state:string -> t
(** In this folder. A change of the tables begins another file. *)

type db

val read : t -> (db -> ('a, string) result) -> ('a, string) result
(** The function sees one state of the file. *)

val write : t -> (db -> ('a, string) result) -> ('a, string) result
(** What the function did is kept, and on the disk, when it ends in [Ok]. *)

type value
type row

val text : string -> value
val number : int -> value
val real : float -> value
val text_or_null : string option -> value
val number_or_null : int option -> value
val json : Yojson.Safe.t -> value
val texts : string list -> value

val rows : db -> string -> value list -> (row -> ('a, string) result) -> ('a list, string) result

val first : db -> string -> value list -> (row -> ('a, string) result) -> ('a option, string) result
(** Of a question with one row for an answer, or none. *)

val add : db -> string -> value list -> (unit, string) result

(** {1 One column of a row} [Error] when it holds something else. *)

val text_at : row -> int -> (string, string) result
val text_or_null_at : row -> int -> (string option, string) result
val number_at : row -> int -> (int, string) result
val number_or_null_at : row -> int -> (int option, string) result
val real_at : row -> int -> (float, string) result
val json_at : 'a Argument_shape.t -> row -> int -> ('a, string) result
val texts_at : row -> int -> (string list, string) result
