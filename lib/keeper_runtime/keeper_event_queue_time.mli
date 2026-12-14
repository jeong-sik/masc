(** All timestamps in the event, including a scheduled due time and
    Board updates, must be representable in standard JSON before this
    event reaches a model. This check does not change queue ownership. *)
val finite : Keeper_event_queue.stimulus -> bool
