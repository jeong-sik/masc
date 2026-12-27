(** Telemetry helpers for keeper tool AGENT_CORE handler execution. *)

type origin = Validation | Execution | Raised

val failure_detail : string -> string
(** Mask and bound a diagnostic before repairing UTF-8. *)

val publish
  :  origin:origin
  -> config:Workspace.config
  -> keeper_name:string
  -> keeper_turn_id:int option
  -> output:string
  -> agent_core_invocation:Agent_core.Tool_contract.Invocation.t option
  -> ?already_observed_by:Tool_dispatch.observer_id
  -> Tool_result.result
  -> unit
(** Deliver the same final result to the usage counters, dispatch observers,
    live event and decision log. Only the integer telemetry sinks round its
    duration. A reporting failure cannot dispatch a second result. *)
