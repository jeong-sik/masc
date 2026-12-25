(** Keeper_turn — keeper lifecycle and message-turn handlers.

    Provides MCP tool handlers for keeper agent management:
    start/stop and message dispatch.
    Internal helpers (planner/executor spawn,
    JSON serialization) are hidden.
*)

(** Tool handler return type: (success, message). *)
type tool_result = Keeper_types_profile.tool_result

(** What a turn left for the person who asked. *)
type answer =
  { text : string
      (** The Keeper's own words, as the model wrote them. [""] when it said
          nothing. *)
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; delivered_to : Keeper_surface_post.delivery_target option
      (** Where a tool already delivered a message. [Terminal_effect_settled]
          always has it. [Continuation_checkpoint] has it when the Keeper
          posted before it stopped, which does not finish the request. No
          other outcome has it. {!Keeper_turn_reply.of_run} pairs the two. *)
  ; reply_capture : Keeper_reply_capture.t option
      (** The record of the provider input that wrote [text]. *)
  }

type dispatch =
  | Turn_answered of answer
  | Turn_failed of
      { failure_class : Tool_result.tool_failure_class
      ; failure : Keeper_request_failure.t
      ; turn_ref : Ids.Turn_ref.t option
          (** [None] when the request ended before it became a turn. *)
      }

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

(** How a direct turn that resumed a Gate ends after its run. A failed
    official-client continuation cannot be suspended again, nor can an Agent
    Core run that left the decision of its request open, so it ends the
    operation with the cause the Gate layer names, or with the detail of the
    record the Gate layer could not read. Both endings carry the run's
    own error, so the turn failure is recorded whichever way it ends. A client
    that refused to go on before it read the decision did no work that could
    fail, so that request ends as {!Keeper_turn_outcome.Handed_to_next_turn}. *)
type gate_ending =
  | Gate_continues
      (** No Gate was resumed, the run succeeded, or the request of an Agent
          Core run received its decision or takes it along: the turn goes on to
          settle or suspend. *)
  | Gate_handed_over of string  (** Why the request does not go on itself. *)
  | Gate_ended of
      { run_error : Agent_core.Error.t
      ; ending : (Keeper_request_failure.cause, string) result
      }

module For_testing : sig
  val run_observed_dispatch :
    name:string ->
    continuation_committed:(unit -> bool) ->
    finish:(Keeper_transition_audit.completed_turn_outcome -> unit) ->
    (unit -> dispatch) -> dispatch
  (** Run the same trace and audit boundary used by an admitted direct turn. *)

  (** [failed_run_end] is {!Keeper_direct_gate_continuation.failed_run_end}
      applied to the run's error; a test passes its own to read a session
      record that cannot be loaded. *)
  val gate_ending :
    failed_run_end:(run_error:Agent_core.Error.t -> 'admission ->
                    (Keeper_direct_gate_continuation.request_end, string) result) ->
    gate_resume:'admission option ->
    run_result:('ok, Agent_core.Error.t) result ->
    gate_ending
  val resolve_direct_turn_runtime_id : meta:Keeper_meta_contract.keeper_meta ->
    resume_lane:Keeper_walk_order.deferred_runtime_lane option ->
    gate_resume:Keeper_direct_gate_continuation.admission option -> (string, string) result
  val direct_owner_conversation :
    config:Workspace.config ->
    meta:Keeper_meta_contract.keeper_meta ->
    direct_message:Keeper_invocation_contract.direct_message ->
    operation_start:Keeper_lane_walk.operation_start ->
    Keeper_world_observation_message_scope.recent_direct_line list
  (** The recent conversation an owner's direct turn shows, read once before
      its writers go on the session record. *)

  val surface_context_to_instructions : Yojson.Safe.t -> string option
  (** Format a dashboard co-view context object ({ label, route, scene, fields })
      into turn instructions when no explicit [turn_instructions] is supplied. *)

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
  dispatch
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
