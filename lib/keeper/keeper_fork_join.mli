val stimulus :
  Keeper_fork_store.row -> receipt:string -> (Keeper_event_queue.stimulus, string) result
(** The queue carries a reference to a sealed result, never the fork's
    persona, private working context or mutable session state. *)

val read :
  base_path:string -> keeper:string -> trace:string -> post_id:string ->
  Keeper_event_queue.fork_completion -> (Yojson.Safe.t, string) result
(** Check the original owner, trace, destination and receipt before rendering
    the pocket against current execution progress. The queue retains a
    source on read error. *)
