(** The part of a Keeper's Owner that callers hold: the mailbox that takes
    their commands, and the values the Owner publishes for lock-free reads.

    The Owner's drain is the only writer of the published values. What the
    drain keeps for itself is in {!Keeper_owner_actor}. *)

module Chat_operation = Keeper_chat_operation

val mailbox_capacity : int

type t = private
  { keeper_name : string
  ; base_path : string
  ; admission_root : Keeper_registry_types.Registry_base_path.t
  ; mailbox : Keeper_owner_command.packed_command Eio.Stream.t
  ; projection : Keeper_owner_reducer.projection Atomic.t
  ; chat_control_token : string Atomic.t
  ; operation_projection : Keeper_operation_inventory.operation_projection Atomic.t
  ; turn_in_flight : Keeper_turn_slot.turn_in_flight option Atomic.t
  ; shutdown_operation_id : Keeper_shutdown_types.Operation_id.t option Atomic.t
  ; closed : bool Atomic.t
  ; closed_p : unit Eio.Promise.t
  ; resolve_closed : unit Eio.Promise.u
  ; meta_write_unsettled : bool Atomic.t
  ; autonomous_offers : int Atomic.t
  ; cut_off_at_start : Chat_operation.Operation_id.t option
  ; failed_at_start : Chat_operation.t list
  }

val create :
  keeper_name:string ->
  base_path:string ->
  admission_root:Keeper_registry_types.Registry_base_path.t ->
  projection:Keeper_owner_reducer.projection ->
  operation_projection:Keeper_operation_inventory.operation_projection ->
  cut_off_at_start:Chat_operation.Operation_id.t option ->
  failed_at_start:Chat_operation.t list ->
  t

val projection : t -> Keeper_owner_reducer.projection
val meta_write_unsettled : t -> bool
val chat_control_token : t -> string
val operation_projection : t -> Keeper_operation_inventory.operation_projection
val turn_in_flight : t -> Keeper_turn_slot.turn_in_flight option
val shutdown_operation_id : t -> Keeper_shutdown_types.Operation_id.t option

val busy : t -> bool
(** A turn runs or an operation waits. *)

(** {1 Published by the drain} *)

val publish_operation_projection : t -> Keeper_operation_inventory.operation_projection -> unit
val publish_turn_in_flight : t -> Keeper_turn_slot.turn_in_flight option -> unit
val publish_shutdown_operation_id : t -> Keeper_shutdown_types.Operation_id.t option -> unit

val invalidate_chat_control : t -> unit
(** Replace the control token, so an intent that names the old one is stale. *)

val stop_answering : t -> unit
(** The drain reads no more commands. Every caller that waits for an answer
    hears [Owner_closed]. Later calls do nothing. *)

(** {1 Commands} *)

val request : t -> 'answer Keeper_owner_command.command -> ('answer, Keeper_owner_error.error) result
(** Send a command and wait for its answer. *)

val notify : t -> 'answer Keeper_owner_command.command -> unit
(** Send a command without reading its answer. *)

val await_response :
  closed:unit Eio.Promise.t ->
  ('answer, Keeper_owner_error.error) result Eio.Promise.t ->
  ('answer, Keeper_owner_error.error) result
(** Wait for an answer, or for [closed], which answers [Owner_closed]. *)

val enqueue_unless_closed :
  'a Eio.Stream.t -> 'a -> closed:unit Eio.Promise.t -> [ `Enqueued | `Closed ]
(** The race {!request} runs to hand a command to the mailbox: [`Enqueued]
    once the mailbox has taken it, even when [closed] resolved in the same
    scheduler pass; [`Closed] only when it had not. *)
