(** Append one TurnRecord per keeper turn. A turn that returns writes it
    where it writes the execution receipt. A turn left by any exception before
    that write (an operator interrupt, a restart's stop, any other
    cancellation or failure) still writes this record before the exception
    leaves the turn, whether or not its receipt was written, so the accepted
    start it observed
    ([Turn_record.response_observed_model_input]) is there for the next turn.
    A committed autonomous record emits
    [keeper_chat_appended] so an open dashboard transcript re-reads its
    authoritative history without waiting for a page reload. Direct turns
    already emit that invalidation from their chat-store append path. Every
    appended record, either kind, is told to {!Keeper_memory_health_input}:
    the Librarian gap reads the newest one.

    Append failures never fail the turn: they log a WARN with the
    keeper/trace coordinates (the receipt path already guards turn
    integrity). The next turn's accepted start is read from this store
    (RFC librarian-lifecycle §4.10 rule 2), so a lost append can make that
    turn start from an older point. *)

val context_window_of_turn
  :  turn_budget:int
  -> [ `Produced_result | `Errored ]
  -> int option
(** Which number goes in a TurnRecord's [context_window].

    [turn_budget] is the ceiling this turn's prompt was shaped to. Under
    #28765 that is the minimum effective budget across the lane's candidates,
    so it is not the same number as the window declared by whichever candidate
    ended up serving the turn. Passing the serving runtime's own window here
    makes the dashboard's ctx-fill denominator larger than the ceiling the turn
    actually ran under.

    [`Errored] gives [None]: the turn_record contract asks for absence on the
    error path rather than a number the inspector would render as a real
    ceiling. *)

val write :
  config:Workspace.config ->
  keeper_name:string ->
  agent_name:string ->
  turn_kind:Turn_record.turn_kind ->
  trace_id:string ->
  absolute_turn:int ->
  runtime_profile:string ->
  selected_model:string option ->
  finish_reason:string option ->
  context_window:int option ->
  ?provider_context_window:int ->
  price_input_per_million:float option ->
  price_output_per_million:float option ->
  request_latency_ms:int option ->
  ttfrc_ms:float option ->
  request_wire_observation:Turn_record.request_wire_observation option ->
  model_input_window:Turn_record.model_input_window option ->
  response_observed_model_input:Turn_record.response_observed_model_input option ->
  refused_model_input:Turn_record.refused_model_input option ->
  raw_trace_run_ref:Turn_record.raw_trace_run_ref option ->
  request_observations:Request_observation.t list ->
  sampling:Turn_record.sampling ->
  usage:Turn_record.usage ->
  turn_output_tokens:int option ->
  execution_ids:Ids.Execution_id.t list ->
  blocks:Turn_record.prompt_block list ->
  input_components:Turn_record.input_component list option ->
  tool_surface_ref:string option ->
  unit ->
  unit
