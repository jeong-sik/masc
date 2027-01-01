(** Chat operations entering, moving in and leaving the queue. *)

module Operation_id = Keeper_chat_operation.Operation_id

val submit :
  Keeper_owner_actor.t -> operation_id:Operation_id.t -> source:Yojson.Safe.t -> input:Yojson.Safe.t ->
  (Keeper_operation_inventory.operation_acceptance, Keeper_owner_error.error) result
(** A generic submission can only join the ordinary queue. It shares
    the operation identity space with [submit_connector], but can never
    claim a connector's receipt. *)

val submit_connector :
  Keeper_owner_actor.t ->
  operation_id:Operation_id.t ->
  source:Yojson.Safe.t ->
  input:Yojson.Safe.t ->
  offer:Keeper_fork_admission.offer option ->
  answer:((Keeper_operation_inventory.connector_acceptance, Keeper_owner_error.error) result -> unit) ->
  unit

val submit_interactive :
  Keeper_owner_actor.t ->
  operation_id:Operation_id.t ->
  source:Yojson.Safe.t ->
  input:Yojson.Safe.t ->
  intent:Keeper_turn_slot.interactive_intent ->
  answer:
    ((Keeper_operation_inventory.operation_acceptance * Keeper_turn_slot.interactive_receipt
      , Keeper_owner_error.error) result -> unit) ->
  unit

val run_next :
  Keeper_owner_actor.t ->
  operation_id:Operation_id.t ->
  observed:Keeper_turn_slot.interrupt_target option ->
  priority_predecessors:Operation_id.t list option ->
  answer:((Keeper_turn_slot.run_next_result, Keeper_owner_error.error) result -> unit) ->
  unit

val edit :
  Keeper_owner_actor.t -> operation_id:Operation_id.t -> input:Yojson.Safe.t ->
  (Keeper_chat_operation.t, Keeper_owner_error.error) result

val move_to_end :
  Keeper_owner_actor.t -> Operation_id.t -> (Keeper_chat_operation.t, Keeper_owner_error.error) result

val claim_next :
  Keeper_owner_actor.t -> Keeper_interrupt_token.t option ->
  (Keeper_chat_operation.t option, Keeper_owner_error.error) result
(** [Ok None] when nothing is claimable or the caller may not claim. A chat
    child's claim names the operation it publishes for until it ends. *)
