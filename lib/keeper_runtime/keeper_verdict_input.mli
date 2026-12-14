(** Validate verdict fields before publication, a first transfer or turn
    admission. Preserve the original bytes in legacy snapshots and receipts.
    Explicit transfers may change the recipient. Other stimulus kinds have
    their own validation and pass through here. *)
val check : Keeper_event_queue.stimulus -> (unit, string) result
