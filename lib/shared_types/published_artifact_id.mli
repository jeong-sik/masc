(** Published reports have the same id on the host and in a record citation. *)
val valid : string -> bool
val fresh : unit -> string
val invalid_message : string
