(** All timestamps in the event, including a scheduled due time and
    Board updates, must be representable in standard JSON before this
    event reaches a model. This check does not change queue ownership. *)
val finite : Keeper_event_queue.stimulus -> bool

(** Clock representation on disk. Signed zeroes differ. Stored NaN values
    compare equal to one another so an unrelated row can be preserved. *)
val same_clock : float -> float -> bool

(** Compare stored rows when reconciling a queue, including damaged siblings. *)
val retained : Keeper_event_queue.stimulus -> Keeper_event_queue.stimulus -> bool

(** Match a source for a claim or a replay. All clocks must also be finite. *)
val exact : Keeper_event_queue.stimulus -> Keeper_event_queue.stimulus -> bool
