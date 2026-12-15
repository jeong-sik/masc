(** Caller holds the durable lock of the resolved queue owner. The
    receipt remembers a local admission after the queue loses its last
    full reference. It says nothing about whether a human read a post. *)

val path :
  owner:Keeper_event_queue_owner_lock.t -> directory:string -> candidate_id:string -> string

val identity : Keeper_event_queue.stimulus -> (string * string) option

val classify :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  event_id:string ->
  Keeper_event_queue.stimulus ->
  Keeper_event_queue_state.t ->
  (Keeper_event_queue_transition_laws.Verdict.decision, string) result

val record_removed :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  current:Keeper_event_queue_state.t ->
  next:Keeper_event_queue_state.t ->
  (bool, string) result
(** [true] requires strict confirmation of the queue snapshot that removes
    the Board selection, including a direct ACK without a transition WAL. *)

val record :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  Keeper_event_queue.stimulus ->
  (unit, string) result
