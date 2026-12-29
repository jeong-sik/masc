(** Keeper permissions for one synchronous read of shared memory. *)

val for_projection : reads_keeper:(string -> bool) -> string -> bool
(** Resolve each owner at most once, including refusals. Create this function
    inside the projection, after obtaining the raw data. Never store it in a
    database reader, a session or an answer. A new read checks rights anew. *)
