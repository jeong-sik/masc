(** Keeper permissions for one synchronous read of shared memory. *)

val for_projection : reads_keeper:(string -> bool) -> string -> bool
(** Resolve each owner at most once, including refusals. Create this function
    inside the projection, after obtaining the raw data. Never store it in a
    database reader, a session or an answer. A new read checks rights anew. *)

val with_confirmed_reader :
  resolve:(unit -> ((string -> bool), string) result) ->
  (reads_keeper:(string -> bool) -> 'a) -> ('a, string) result
(** Use a single reader for an entire shared-memory lookup, including source
    observations after the database transaction. Recheck the decisions that
    affected visibility and counts before returning. The callback is read-only. *)
