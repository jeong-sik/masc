(** Exact Task verdict replay under the durable queue owner lock.
    Keep a terminal digest after projection can forget a source. *)
type admission = Insert | Resume | Confirm

val classify :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  Keeper_event_queue.stimulus ->
  Keeper_event_queue_state.t -> (admission, string) result
(** Only canonical approval and rejection posts are eligible. An unreadable or
    contradictory receipt cannot authorize insertion or confirmation. *)

val is_verdict : Keeper_event_queue_state.transition_receipt -> bool

val record :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  Keeper_event_queue_state.transition_receipt -> (unit, string) result
(** Persist the previous full verdict immediately before displacing it.
    Other stimuli have their own lifetime rules and perform no I/O here. *)

val path :
  owner:Keeper_event_queue_owner_lock.t -> directory:string -> post_id:string -> string
