(** Shared private-file and schema checks. The two owners keep separate
    connections. A durable handoff requires a full sync on both WALs. *)

val station : state:string -> durable:bool -> (Addon_database.db, string) result
val broadcast : state:string -> (Addon_database.db, string) result
