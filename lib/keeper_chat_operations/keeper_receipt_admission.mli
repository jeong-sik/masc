(** Serialize the creation of new wait owners against checking and retiring
    delivered receipts. Both operations use the Keeper's operation journal
    path. This guard is process-local, like the Keeper's outbox ownership.
    Do not acquire it while holding a journal transaction. *)
val with_lock : path:string -> (unit -> 'a) -> 'a
