(** Exact Task verdict replay under the durable queue owner lock.
    Keep a terminal digest after projection can forget a source. *)
type admission = Insert | Resume | Confirm

val capture_return :
  owner:Keeper_event_queue_owner_lock.t -> directory:string ->
  current:Keeper_event_queue_state.t -> next:Keeper_event_queue_state.t ->
  Keeper_event_queue_state.accepted_transfer -> (unit, string) result
(** Bind a fresh local arrival to its incoming transfer before installing
    the queue. Never invoked when attaching to an existing entry or replaying
    the same binding. *)

val classify :
  ?sync_receipt:(string -> (unit, string) result) ->
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  Keeper_event_queue.stimulus ->
  Keeper_event_queue_state.t -> (admission, string) result
(** Only canonical approval and rejection posts are eligible. An unreadable or
    contradictory receipt cannot authorize insertion or confirmation. A
    matching digest must pass its own file and parent directory sync. *)

val is_verdict : Keeper_event_queue_state.transition_receipt -> bool

val fingerprint : Keeper_event_queue.stimulus -> string
(** Binds the typed payload and post independently of timing. *)

val import_terminal :
  ?save:(string -> string -> (unit, string) result) ->
  owner:Keeper_event_queue_owner_lock.t -> directory:string ->
  Keeper_event_queue.stimulus -> (unit, string) result
(** Save an exact older terminal receipt before acknowledging its handoff. *)

val record :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  Keeper_event_queue_state.transition_receipt -> (unit, string) result
(** Persist the previous full verdict immediately before displacing it.
    Other stimuli have their own lifetime rules and perform no I/O here. *)

val path :
  owner:Keeper_event_queue_owner_lock.t -> directory:string -> post_id:string -> string
