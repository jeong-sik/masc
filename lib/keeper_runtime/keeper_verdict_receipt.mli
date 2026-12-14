(** Exact Task verdict replay under the durable queue owner lock.
    Keep a terminal digest after projection can forget a source. *)
type admission = Insert | Resume | Confirm

type retained_verdict = No_record | Forwarded_only | Incomplete_transfers | Delivered

val plan_incoming :
  owner:Keeper_event_queue_owner_lock.t -> directory:string ->
  retained_verdict:(Keeper_event_queue.stimulus -> (retained_verdict, string) result) ->
  current:Keeper_event_queue_state.t -> next:Keeper_event_queue_state.t ->
  inserted:bool -> Keeper_event_queue_state.accepted_transfer ->
  (unit -> (unit, string) result, string) result
(** Check one fresh destination binding under the queue lock. Only a new
    arrival can get a new return marker. Execute the returned write under
    the same lock immediately before installing the destination snapshot. *)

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

val import_history :
  ?save:(string -> string -> (unit, string) result) ->
  owner:Keeper_event_queue_owner_lock.t -> directory:string ->
  Keeper_event_queue.stimulus -> retained_verdict -> (unit, string) result
(** Save an exact older terminal receipt before acknowledging its handoff. *)

val record :
  owner:Keeper_event_queue_owner_lock.t ->
  directory:string ->
  Keeper_event_queue_state.transition_receipt -> (unit, string) result
(** Persist the previous full verdict immediately before displacing it.
    Other stimuli have their own lifetime rules and perform no I/O here. *)

val path :
  owner:Keeper_event_queue_owner_lock.t -> directory:string -> post_id:string -> string
