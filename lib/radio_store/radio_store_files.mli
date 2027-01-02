(** Shared private-file and schema checks. Each owner keeps a separate
    connection. A durable handoff syncs the station and broadcast WALs. *)

val station : state:string -> durable:bool -> (Addon_database.db, string) result
val resume : state:string -> (Addon_database.db, string) result
(** Open the owner's existing station for startup repairs without initializing it. *)

val archive : state:string -> (Addon_database.db, string) result
val broadcast : state:string -> (Addon_database.db, string) result
val notes : directory:string -> (Addon_database.db, string) result
val notes_archive : directory:string -> (Addon_database.db option, string) result
(** Open the existing song notes read-only, including committed WAL
    changes. [None] means the file was absent in an owner-controlled
    directory. Ownership, schema and open failures remain errors. *)

(** Two offline, standalone backups, distinct from a reader of a live station.
    The caller keeps other writers out for the lifetime of both connections. *)
type copies

val copies : state:string -> (copies, string) result
(** Check both SQLite headers and refuse any journal before SQLite opens
    either file. Never create, convert or recover a database. *)

val directory : copies -> string
val unchanged : copies -> (unit, string) result
(** Check the private directory, both selected files and the absence of
    sidecars again. Path checks detect replacement but do not lock the files. *)

val broadcast_copy : copies -> (Addon_database.db, string) result
(** Open the validated broadcast copy read-only and check its schema. *)
