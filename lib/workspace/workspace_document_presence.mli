(** Whether the directory entry itself exists. A link whose target vanished
    is present. An inaccessible name cannot establish an empty store. *)
type t = Present | Absent | Unavailable of string

val local_presence : string -> t

val local_names : string -> (string list, string) result
(** Preserve directory order. A failed listing is empty only if the path
    is verifiably absent. A non-directory or broken link is an error. *)
