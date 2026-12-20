(** Telemetry helpers for keeper tool AGENT_CORE handler execution. *)

(** Build the JSON payload for a keeper tool-call SSE event. Board tools retain
    occurrence/disposition metadata but omit error text and all I/O fields
    because the shared SSE bus has no reader authorization. [keeper_turn_id]
    is the keeper turn the tool-call ledger files the call under; [None] is
    written as null. *)
val keeper_tool_call_event_json
  :  keeper_name:string
  -> keeper_turn_id:int option
  -> tool_name:string
  -> duration_ms:int
  -> disposition:('completed, 'deferred, 'failed) Tool_result.disposition
  -> ?error_text:string
  -> ?extra_fields:(string * Yojson.Safe.t) list
  -> ts:float
  -> unit
  -> Yojson.Safe.t

(** Redacted, bounded live I/O fields for keeper tool-call SSE payloads.
    SSE carries structured [tool_args]/[tool_result] plus compatibility
    previews. Board tools omit I/O entirely and set [tool_io_redacted]. *)
val tool_io_preview_fields
  :  tool_name:string
  -> input:Yojson.Safe.t
  -> ?output:string
  -> unit
  -> (string * Yojson.Safe.t) list

(** Exact AGENT_CORE model-tool occurrence and schedule fields. Blank or repeated
    [tool_use_id] values are preserved because [turn] and [planned_index]
    provide the scope. The batch fields and execution mode come directly from
    the invocation rather than elapsed-time inference. *)
val agent_core_invocation_fields
  :  Agent_core.Tool_contract.Invocation.t option
  -> (string * Yojson.Safe.t) list

type origin = Validation | Execution | Raised

val failure_detail : string -> string
(** Bound a diagnostic before repairing UTF-8. Shared by the event,
    decision log and failure log. *)

val publish
  :  origin:origin
  -> config:Workspace.config
  -> keeper_name:string
  -> keeper_turn_id:int option
  -> input:Yojson.Safe.t
  -> output:string
  -> agent_core_invocation:Agent_core.Tool_contract.Invocation.t option
  -> ?already_observed_by:Tool_dispatch.observer_id
  -> Tool_result.result
  -> unit
(** Deliver the same final result to the usage counters, dispatch observers,
    live event and decision log. Only the integer telemetry sinks round its
    duration. A reporting failure cannot dispatch a second result. *)
