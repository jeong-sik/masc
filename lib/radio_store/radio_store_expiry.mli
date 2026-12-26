(** Expiry of queued audio and the notices that depend on it. These run
    within the caller's write transaction, before it chooses the next piece. *)

val queue : Radio_store_database.writing -> now:float -> (string list, string) result
(** Removes expired pieces on all channels, including songs introduced by
    expired words. Returns the ids to forget outside the database after
    commit. No question, script receipt or notice is retired separately. *)

val on_boot :
  Radio_store_database.writing -> installation:string -> outputs:string list -> now:float ->
  (string list, string) result
(** After interrupted playout has been reconciled. Also repairs outstanding
    invitations and notices left by older stations, without sending them. *)
