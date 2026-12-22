(** Whether the directory entry itself exists. A link whose target vanished
    is present. An inaccessible name cannot establish an empty store. *)
type t = Present | Absent | Unavailable of string

val local_presence : string -> t
