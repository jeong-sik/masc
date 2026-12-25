(** Keeper_turn — keeper lifecycle and message-turn handlers.

    Provides MCP tool handlers for keeper agent management:
    start/stop and message dispatch.
    Internal helpers (planner/executor spawn,
    JSON serialization) are hidden.
*)

(** Tool handler return type: (success, message). *)
type tool_result = Keeper_types_profile.tool_result

(** Start or reconfigure a keeper agent. *)
val handle_keeper_up :
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  _ Keeper_types_profile.context ->
  Yojson.Safe.t ->
  tool_result

val preflight_keeper_msg_resolved :
  base_path:string ->
  meta:Keeper_meta_contract.keeper_meta ->
  Keeper_invocation_contract.direct_message ->
  (Keeper_invocation_contract.direct_message, string) result
(** Run synchronous validation for [handle_keeper_msg] before an async wrapper
    accepts the turn for later execution. Requires a current registry entry and
    takes the effective meta the resolution step already read, so no second
    store read happens here. A missing entry may mean autoboot has not registered
    the Keeper yet or that it is stopped; callers receive a retry-or-start
    message rather than a permanent-state claim. *)

val preflight_keeper_delegate :
  _ Keeper_types_profile.context ->
  Keeper_invocation_contract.request ->
  (Keeper_invocation_contract.request, string) result
(** Validate one typed delegated invocation before durable submission. *)

module For_testing : sig
  val run_observed_dispatch :
    name:string ->
    continuation_committed:(unit -> bool) ->
    finish:(Keeper_transition_audit.completed_turn_outcome -> unit) ->
    (unit -> Keeper_request_outcome.t) -> Keeper_request_outcome.t
  (** Run the same trace and audit boundary used by an admitted direct turn. *)
end

(** Format a dashboard co-view context object ({ label, route, scene, fields })
    into turn instructions. Accepts [fields] as both a [`List] of {k,v} objects
    (dashboard wire shape) and a plain [`Assoc] map. This is the single SSOT
    formatter shared by the HTTP copilot route
    ([Server_routes_http_keeper_stream]) and the masc_keeper_msg MCP tool path,
    so the two surfaces cannot drift. Returns [None] when there is nothing to
    render. *)
val surface_context_to_instructions : Yojson.Safe.t -> string option

val handle_keeper_msg_admitted :
  operation_id:Keeper_chat_operation.Operation_id.t ->
  admission_token:Keeper_turn_dispatch_authority.token ->
  input_speaker:Keeper_input_speaker.t ->
  input_writers:Outside_text_writer.identity list ->
  input_marker:Keeper_input_marker.t ->
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_tool_stream_observation:
    (Keeper_hooks_agent_core.tool_stream_observation -> unit) ->
  ?on_tool_result_ready:(tool_call_id:string -> turn:int -> planned_index:int -> execution_id:Ids.Execution_id.t -> is_error:bool option -> unit) ->
  ?approval_gate:Keeper_tool_approval_gate.t ->
  ?event_bus:Agent_core.Event_bus.t ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  chat_writer:Keeper_chat_writer.t ->
  _ Keeper_types_profile.context ->
  Keeper_invocation_contract.direct_message ->
  Keeper_request_outcome.t
(** Execute a direct message under an already-held chat admission token. Only
    the Owner operation child uses this path, after atomically claiming the
    latest durable operation body. [input_speaker] is who sent it, decided by
    the route from the typed request. [input_writers] is whose words its
    rendered input carries: the turn adds them to the session record once it
    has chosen a runtime, and ends before any runtime runs when it cannot
    (RFC a-turn-that-read-others-text-asks-before-acting-outward §3.5).
    [input_marker] is the mark the host lines of its rendered input open
    with; the turn names it in the Admitted Request Source. [chat_writer] is
    the chat writer the route judged when it built [input_speaker]; the turn
    owner and the principal read that same judgment. *)

(** Stop a running keeper agent. *)
val handle_keeper_down :
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  _ Keeper_types_profile.context ->
  Yojson.Safe.t ->
  tool_result
