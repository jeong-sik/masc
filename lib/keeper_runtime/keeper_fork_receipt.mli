(** A durable handoff receipt scoped to one queue owner. All operations
    run under the same owner lock as queue admission and retirement. *)
module Owner = Keeper_event_queue_owner_lock
module Q = Keeper_event_queue
module State = Keeper_event_queue_state

val path : owner:Owner.t -> directory:string -> id:string -> string

val consumed :
  owner:Owner.t -> directory:string -> state:State.t -> source:Q.stimulus ->
  otherwise:(unit -> (bool, string) result) -> (bool, string) result
(** Use the exact identity of a retired fork, independent of the calendar.
    [otherwise] supplies the existing evidence for other source kinds. *)

val validate_replacement : current:State.t -> next:State.t -> (unit, string) result
(** A whole-queue replacement cannot create a new fork arrival. *)

val record_removed :
  owner:Owner.t -> directory:string -> current:State.t -> next:State.t ->
  (bool, string) result
(** Cover a direct acknowledgement, including a whole-queue update. *)

val record_projected :
  owner:Owner.t -> directory:string -> state:State.t -> State.outbox_entry -> (bool, string) result
(** Commit the handoff before retiring the current transition outbox entry.
    A true result from either writer requires strict snapshot durability. *)
