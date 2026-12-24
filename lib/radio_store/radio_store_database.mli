(** The station's file, [radio.sqlite3] in its state folder. *)

type t

type writing
(** An open transaction. Only it can change the file, so a change that belongs
    with others cannot be kept alone. *)

val open_ : state:string -> (t, string) result
(** Opens the file, or makes the folder and the file for this user alone. A
    file with tables must have every table, column, index and trigger of
    [schema.sql] as it is there. Tables and columns of earlier radios may be
    there too, if a new row can leave them out. Nothing is upgraded. *)

val close : t -> unit

val transaction : t -> (writing -> ('a, string) result) -> ('a, string) result
(** Takes the file's write lock at the start. What was written is kept only
    when the function ends in [Ok]. *)

(** {1 Questions}
    A question of [t] inside a transaction sees what the transaction wrote. *)

val reading : writing -> t
(** The file, for the questions of a transaction itself. *)

val rows :
  t -> string -> Addon_database.value list -> (Addon_database.row -> ('a, string) result) -> ('a list, string) result

val change : writing -> string -> Addon_database.value list -> (int, string) result
(** How many rows changed. *)

(** {1 Single values by name} *)

val meta : t -> string -> (string option, string) result
val set_meta : writing -> string -> string -> (unit, string) result
