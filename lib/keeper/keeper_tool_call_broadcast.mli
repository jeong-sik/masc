(** Says that a tool call of a Keeper ended.

    The event is [{"type":"keeper_tool_call","name":<keeper>,"keeper_turn_id":...,
    "tool_name":...,"duration_ms":...,"disposition":...,"ts_unix":...}], with
    the {!invocation_fields} of a call Agent Core made. It goes to every reader
    of the Keeper's events, so it names the call and carries neither what the
    tool was given nor what it answered; the Keeper's tool-call ledger holds
    those. *)

val ended :
  keeper_name:string ->
  keeper_turn_id:int option ->
  tool_name:string ->
  duration_ms:int ->
  disposition:('completed, 'deferred, 'failed) Tool_result.disposition ->
  agent_core_invocation:Agent_core.Tool_contract.Invocation.t option ->
  ts_unix:float ->
  unit
(** [keeper_turn_id] is the keeper turn the ledger files the call under; [None]
    is written as null. *)

val invocation_fields :
  Agent_core.Tool_contract.Invocation.t option -> (string * Yojson.Safe.t) list
(** Which call of the turn it was and how it was scheduled. Blank or repeated
    [tool_use_id] values are preserved because [turn] and [planned_index]
    provide the scope. The batch fields and execution mode come directly from
    the invocation rather than elapsed-time inference. *)
