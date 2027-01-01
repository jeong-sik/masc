(** The record that a Keeper turn leaves behind.

    A turn leaves one record, whichever way it ends. A turn that returns writes
    what it settled and measured ({!write}). A turn that an exception cuts (an
    operator's interrupt, a restart, any other cancellation or failure) writes
    what it had seen by then. Both name the start that a provider accepted,
    which the next turn reads after a restart or a change of runtime (RFC
    librarian-lifecycle §4.10 rule 2). *)

type t

val create :
  config:Workspace.config ->
  keeper_name:string ->
  turn_kind:Turn_record.turn_kind ->
  trace_id:string ->
  absolute_turn:int ->
  requested_runtime_id:string ->
  turn_budget:int ->
  temperature:float ->
  turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell ->
  trajectory:Trajectory.accumulator ->
  requests:Keeper_turn_requests.t ->
  raw_trace:Keeper_turn_raw_trace.t ->
  causal_origin:Causal_origin.t option ->
  t
(** [turn_budget] is the token ceiling that the turn's prompt was shaped to. It
    is the smallest over the lane's candidates, so it can be below the window
    of the model that answered. [temperature] is the Keeper fallback when
    the runtime does not say. The record includes sampling preferences only
    for an observed Agent Core request with the recorded runtime. An
    official client chooses its own settings. The preferences do not prove
    what a provider applied. *)

val leave_one : t -> (unit -> 'a) -> 'a
(** Runs the turn's dispatch and all that follows it. An exception that leaves
    before {!write} is done writes the record of a cut turn on its way out, and
    goes on unchanged. That record is written even when the turn was
    cancelled. *)

val write :
  t ->
  result:(Keeper_agent_result.run_result, Agent_core.Error.t) result ->
  answer:Keeper_run_facts.answer option ->
  unit
(** The record of a turn that returned, also put on the turn's span. A turn
    that returned an error has no window, latency or usage: they stay absent
    and are not made up. *)
