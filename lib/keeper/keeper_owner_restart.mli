(** What a restart of the process does to the operations the previous one left:
    {!open_store} settles at start what needs no journal, and {!complete} settles
    the calls whose journal must be read first. *)

type opened =
  { store : Keeper_chat_operation_store.t
  ; inventory : Keeper_operation_inventory.operation_projection
  ; cut_off : Keeper_chat_operation.Operation_id.t option
      (** {!Keeper_chat_operation_queue.operation_cut_off} before anything here
          was settled. *)
  ; failed : Keeper_chat_operation.t list
      (** Every durable [Failed] operation, those of earlier starts included. *)
  ; pending_calls : Keeper_chat_operation_settlement.restart_native_call list
      (** Running rows that {!complete} settles. *)
  ; inherited_calls : Keeper_native_call.t list
      (** Every call that is Active in the store. *)
  }

val open_store :
  path:string ->
  keeper_name:string ->
  base_path:string ->
  meta:Keeper_meta_contract.keeper_meta option ->
  operation_runner:Keeper_operation_runner.operation_runner option ->
  stored_answer:(Keeper_chat_operation.t list -> Keeper_operation_runner.answer_place) ->
  now:(unit -> float) ->
  (opened, Keeper_owner_error.error) result
(** [stored_answer] is {!Keeper_owner.start_supervised}'s. *)

val complete :
  Keeper_owner_actor.t ->
  prior_writers:Keeper_owner_command.prior_writers ->
  journal_terminal:
    (Keeper_chat_operation_settlement.restart_native_call ->
     (Agent_core.Agent.execution_terminal_disposition option, string) result) ->
  answer:((Keeper_chat_operation.t list, Keeper_owner_error.error) result -> unit) ->
  Keeper_owner_actor.next
(** A failed settlement closes the store and ends the drain. *)
