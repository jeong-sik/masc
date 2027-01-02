(** Expiry of queued audio and the notices that depend on it. *)

val check : Radio_store_database.t -> channel:string -> now:float -> (unit, string) result
(** Read only one channel. Refuse a snapshot taken before its expired
    recordings and the songs they introduce have left the queue. *)

val queue : Radio_store_database.writing -> now:float -> (string list, string) result
(** Removes expired pieces on all channels, including songs introduced by
    expired words. Returns the ids to forget outside the database after
    commit, including any companions removed by the script desk. Every
    question and reply in this set loses its pending notice. *)

val on_boot :
  Radio_store_database.writing -> installation:string -> outputs:string list -> now:float ->
  (string list, string) result
(** After interrupted playout has been reconciled. Also repairs outstanding
    invitations and notices left by older stations, without sending them. *)
