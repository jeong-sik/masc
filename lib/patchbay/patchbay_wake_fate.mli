(** Where a wake the patchbay sent stands, from what the server holds
    (RFC-patchbay-stages-first-class-modules-across-bays §7.14).

    A wake reaches its Keeper as a one-shot schedule. When the schedule runs,
    its consumer puts the wake in the Keeper's queue. A turn reads the queue
    and takes a batch from it, and the queue lets the batch go when the turn
    succeeds. The runtime reads the schedule, the batch of the Keeper's
    running turn and the Keeper's queue; {!fate} turns those reads into the
    {!Patchbay_wake_guard.wake_fate} the engine asks for. Nothing of it is
    stored: each step reads it again, so a restart reads the same. *)

(** The wake's schedule, found by {!schedule_id}. *)
type schedule_read =
  | Ledger_unreadable  (** The schedule ledger could not be read. *)
  | Not_scheduled  (** No schedule has the id. *)
  | Not_yet_queued  (** Scheduled, due or running. *)
  | Queued  (** It succeeded: the wake went into the Keeper's queue. *)
  | Never_queued  (** It failed, was cancelled or expired. *)

(** The Keeper's queue, read once the schedule says the wake went there. *)
type queue_read =
  | Queue_unreadable
  | Queue_holds_it
  | Queue_lacks_it

val fate :
  schedule:schedule_read ->
  on_its_way:bool ->
  in_running_turn:bool ->
  queue:(unit -> queue_read) ->
  Patchbay_wake_guard.wake_fate
(** [on_its_way] says the runtime decided to send the wake and has not yet
    written its schedule. [in_running_turn] says the batch of the Keeper's
    running turn holds it. [queue] is read only for a queued wake that no
    running turn holds.

    - A wake not yet in the queue waits, and so does one still in the queue:
      a turn that failed leaves its batch there.
    - A queued wake that a running turn holds, or that left the queue, was
      taken. A turn that does not read the queue, such as a chat turn, takes
      nothing.
    - A wake whose schedule failed, was cancelled or expired ended without a
      turn.
    - An unknown wake that is not on its way was never sent.
    - A read that failed counts as waiting: the cable stays held rather than
      announce a stall the Keeper may not have earned. The caller logs the
      failure. *)

val schedule_id : keeper_name:string -> wake_id:string -> string
(** The id of the schedule that carries the wake [wake_id]
    ({!Patchbay_engine.keeper_wake}) to [keeper_name]. A wake handed from a
    group inbox has the item's id, so its schedule never collides with one a
    cable wrote for the same envelope, such as one that ended without a
    turn. *)
