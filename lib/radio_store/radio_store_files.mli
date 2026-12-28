(** Shared private-file and schema checks. Each owner keeps a separate
    connection. A durable handoff syncs the station and broadcast WALs. *)

val station : state:string -> durable:bool -> (Addon_database.db, string) result
val archive : state:string -> (Addon_database.db, string) result
val broadcast : state:string -> (Addon_database.db, string) result
val notes : directory:string -> (Addon_database.db, string) result
