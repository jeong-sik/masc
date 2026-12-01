type cache = Revalidate | No_store | Private_no_store

val stream : cache -> (string * string) list
(** Headers for a live SSE response. Callers add their authorization,
    workspace and protocol metadata before starting the stream. *)
