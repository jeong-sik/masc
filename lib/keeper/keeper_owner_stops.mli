(** Interrupting the running turn and cancelling queued operations. *)

val signal_exact :
  Keeper_owner_actor.t -> Keeper_turn_slot.interrupt_target -> Keeper_turn_slot.operation_interrupt_result
(** Interrupt the running turn if it is the one named. *)

val pause_and_interrupt :
  Keeper_owner_actor.t ->
  target:Keeper_turn_slot.interrupt_target ->
  expected_control_token:string option ->
  (Keeper_turn_slot.pause_result * string, Keeper_owner_error.error) result

val cancel_queued :
  Keeper_owner_actor.t ->
  Keeper_chat_operation.Operation_id.t ->
  answer:((Keeper_chat_operation.t, Keeper_owner_error.error) result -> unit) ->
  unit
(** Answers after the running child when that child can still publish events for
    the operation. *)

val stop_matching :
  Keeper_owner_actor.t ->
  matches:(Yojson.Safe.t -> bool) ->
  authorize:(unit -> (bool, string) result) ->
  (Keeper_owner_command.pending_stop, Keeper_owner_error.error) result
