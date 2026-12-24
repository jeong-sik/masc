(** The [POST /api/keeper/chat-stream] route: admits a chat request, then
    writes its operation's events to the open response until the run ends. *)

(** {1 Stream tunables} *)

(** SSE reconnect backoff (ms) primed on the dashboard keeper-chat streams.
    Shared with {!Server_routes_http_routes_dashboard} (reached via [open]) so the
    two dashboard priming sites cannot silently diverge; intentionally distinct
    from {!Server_mcp_transport_http_headers.sse_retry_ms} (the MCP transport). *)
val sse_dashboard_retry_backoff_ms : int

(** {1 SSE response headers} *)

val keeper_chat_stream_request_headers : Httpun.Request.t -> Httpun.Headers.t
(** Headers of a per-turn SSE response, with CORS headers only for an
    authority-admitted [Origin]. The connection closes with the writer: Httpun
    adds no Content-Length to a streaming body, so the writer close is the
    only end of the response. *)

val keeper_chat_idle :
  operation:(unit -> Keeper_chat_operation.t option) ->
  run_close:(Keeper_chat_operation.t -> Server_keeper_chat_operation_runner.run_close option) ->
  queue_run_end:(Server_keeper_chat_operation_runner.run_close -> unit) ->
  Server_sse_response.idle
(** What a quiet stream's response does: sends a keepalive while the
    operation is queued or running, queues the run's end and waits once it
    settled, and waits when its record cannot be read or is not there
    ([None]). *)

val read_operation :
  base_path:string ->
  keeper_name:string ->
  operation_id:string ->
  Keeper_owner.Chat_operation.Operation_id.t ->
  Keeper_chat_operation.t option
(** The operation record for the heartbeat, or [None] after a warning when it
    cannot be read. *)

val keeper_chat_max_queued_events : int
(** Events a Keeper chat stream's queue holds before the stream ends, 4,096. *)

val operation_run_state :
  Keeper_chat_operation.state -> Keeper_chat_wire.Keeper_chat_wire_t.operation_state
(** The acceptance state [RUN_STARTED] reports for an operation record. *)

val admit_to_unstarted_keeper :
  state:Mcp_server.server_state ->
  base_path:string ->
  keeper_name:string ->
  Keeper_owner.Chat_operation.Operation_id.t ->
  (unit, [> `Not_started | `Owner of Keeper_owner_registry.command_error ]) result
(** [`Not_started] for a new message to a Keeper only an operator starts: it
    is refused and writes nothing. An operation the store already holds is
    admitted, so a client that sends its id again reads it back. *)

val submit_refusal_frame :
  keeper_name:string ->
  operation_id:string ->
  [ `Input of string
  | `Owner of Keeper_owner_registry.command_error
  | `Caller of Runtime_account_access.refusal
  | `Not_started ] ->
  string
(** The [RUN_ERROR] frame a refused submit answers with: the public failure,
    with the detail logged under the same incident id. A caller the route
    could not admit answers [keeper_no_runtime], [turn_not_allowed] or
    [access_unreadable]: the route's gate lets only a person Keeper's owner
    through, so each names the owner's own case, and none was accepted. *)

(** {1 SSE handler} *)

val handle_keeper_chat_stream :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  principal:Authz_types.Principal.t ->
  pat_binding:Authz_types.Pat_binding.t ->
  Mcp_server.server_state ->
  Httpun.Request.t ->
  Http_reqd.t ->
  Server_keeper_chat_request.keeper_chat_stream_request ->
  unit
(** Drives the [POST /api/keeper/chat-stream] SSE response.
    One fiber forked on [sw] submits the operation while
    the retry frame waits for the socket, then writes the stream's events:
    the head ([RUN_STARTED]) and the reconnect replay, then the live events
    of the operation through {!Server_sse_pump}. The Keeper turn only puts
    its events in that stream's queue. While the stream is quiet the response
    itself writes the keepalive, or queues the run's end once the operation
    settled ({!keeper_chat_idle}). The stream ends after the
    run's end, which the operation record and its journal build
    ({!operation_run_close}), when the client is gone, when a frame
    has waited 90 seconds for the socket, or when 4,096 events wait in the
    queue. The client then reconnects with [since_seq] and gets the
    journaled events back; a queued event whose journal append failed is
    not in the journal and does not come back. A failure of the stream is
    logged and does not fail [sw].

    [principal] is the one the route's gate verified, and [pat_binding]
    the PAT it came with. The operation names the principal as
    [submitted_by]; a person who wrote the message is named as
    {!dashboard_person} decides. *)

module For_testing : sig
  val connector_turn_payload :
    base_path:string ->
    clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
    keeper_name:string ->
    operation_id:Keeper_chat_operation.Operation_id.t ->
    received_at:float ->
    source:Yojson.Safe.t ->
    input:Yojson.Safe.t ->
    (Server_keeper_chat_request.keeper_chat_stream_request * Keeper_chat_store.user_row_origin,
     Keeper_chat_operation.failure_kind * string) result
  (** The request and append decision, or the same failure classification
      the durable executor records. *)

  (** The prompt a connector operation runs with, the passive quote its user
      row records, the writers its turn records and the mark its host lines
      open with, built as the executor builds them. *)
  val connector_turn_input :
    base_path:string ->
    clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
    keeper_name:string ->
    operation_id:Keeper_chat_operation.Operation_id.t ->
    received_at:float ->
    source:Yojson.Safe.t ->
    input:Yojson.Safe.t ->
    ( string
      * Keeper_chat_store.passive_quote option
      * Outside_text_writer.identity list
      * Keeper_input_marker.t
    , string )
    result
  val operation_execution_of_outcome :
    failure_issue:Keeper_chat_notice.t option ->
    operation_state:(unit -> (Keeper_chat_operation.state, string) result) ->
    pending_continuation:(unit -> (Keeper_direct_gate_continuation.pending option, string) result) ->
    outcome:Server_keeper_chat_turn.queued_turn_outcome option -> delivery:(unit, string) result ->
    Keeper_operation_runner.operation_execution
  val parse_request :
    ?base_path:string ->
    media_store:Agent_core.History.media_store ->
    string -> (Server_keeper_chat_request.keeper_chat_stream_request, string) result

  (** Reconnect dedup: [false] only for a position the replay already wrote. *)
  val live_event_is_new :
    replayed:(Chat_frame_position.t, unit) Hashtbl.t -> Chat_frame_position.t option -> bool

  (** The frames a reconnect replays for [since_seq], or [] when the journal
      is missing, unreadable, corrupt, or holds an event the projection
      refuses; never raises (except cancellation). *)
  val journal_replay_frames :
    base_path:string ->
    keeper_name:string ->
    operation_id:string ->
    resume:Server_keeper_chat_replay.resume ->
    (Chat_frame_position.t * Ag_ui.event) list
  val operation_run_end :
    keeper_name:string -> Keeper_chat_operation.t -> Ag_ui.event option
  (** The end of the run an operation is, from its record and with no
      position: [RUN_FINISHED] with outcome [success] or [cancelled], or
      [RUN_ERROR] with the record's public failure code and message, stamped
      with the completion time. [None] while it is queued or running. *)

  (** What a Keeper chat stream's sending fiber takes from its queue. *)
  type chat_stream_item =
    | Live of Chat_frame_position.t option * Ag_ui.event
        (** From the live sink, with its position. *)
    | Run_end of Server_keeper_chat_operation_runner.run_close
        (** The run's end, queued after the replay or by the heartbeat. Its
            frames go out in one write, the last of the stream. *)

  val keeper_chat_step :
    replayed:(Chat_frame_position.t, unit) Hashtbl.t -> chat_stream_item -> Server_sse_pump.step
  (** The frame the stream writes for an item: nothing for a position the replay
      already wrote, and the last frame for a run's end. *)

  val serve_accepted_chat :
    send:(string -> Server_sse_response.outcome) ->
    closed:(unit -> unit) ->
    queue:chat_stream_item Server_sse_pump.Queue.t ->
    head_frame:string ->
    replay:(unit -> (Chat_frame_position.t * Ag_ui.event) list) ->
    run_end:(unit -> Server_keeper_chat_operation_runner.run_close option) ->
    Server_sse_pump.ending option
  (** The handler after an accepted submit: writes the head and the replay,
      queues the run's end the record held at acceptance behind the live
      events that arrived meanwhile, then runs the pump. [None] when the
      client was gone before the live part. *)

  val send_retry_beside_submit :
    send:(string -> Server_sse_response.outcome) ->
    retry_frame:string ->
    (unit -> 'submitted) ->
    Server_sse_response.outcome * 'submitted
  (** The handler before the acceptance: hands [retry_frame] to [send] and
      runs the submit while that frame waits for the socket. Returns once
      both are done. *)
  val has_connector_context : Server_keeper_chat_request.keeper_chat_stream_request -> bool
  val has_external_speaker : Server_keeper_chat_request.keeper_chat_stream_request -> bool
  val message_for_request : Server_keeper_chat_request.keeper_chat_stream_request -> string
  val chat_surface_of_request : Server_keeper_chat_request.keeper_chat_stream_request -> Surface_ref.t
  val chat_speaker_of_request :
    chat_writer:Keeper_chat_writer.t ->
    Server_keeper_chat_request.keeper_chat_stream_request ->
    Keeper_chat_store.speaker
  (** The speaker the chat row records: the person of
      {!input_speaker_of_request}. A guest is written as the account that wrote,
      with authority [External]. *)
  val approval_gate_for_speaker :
    Keeper_chat_store.speaker -> create:(unit -> 'gate) -> 'gate option
  (** The tool approval gate a turn gets from who started it: [create ()]
      for the operator, for a person on a connector and for an agent session,
      [None] for a request a Keeper sent. *)
  val input_speaker_of_request :
    chat_writer:Keeper_chat_writer.t ->
    Server_keeper_chat_request.keeper_chat_stream_request ->
    Keeper_input_speaker.t
  (** The speaker the turn stamps on its input
      ({!Keeper_request_speaker.person_of_parts}). *)
  val turn_instructions_for_request : Server_keeper_chat_request.keeper_chat_stream_request -> string option
  val direct_message_of_request :
    Server_keeper_chat_request.keeper_chat_stream_request -> Keeper_invocation_contract.direct_message
  val canonical_reply_payload_of_body :
    redact_text:(string -> string) ->
    string ->
    (Server_keeper_chat_reply.canonical_reply_payload, Server_keeper_chat_reply.canonical_reply_payload_error) result
  val projection_failure_issue : Server_keeper_chat_reply.canonical_reply_payload -> Keeper_chat_notice.t
  val publish_turn_failure :
    Keeper_chat_events.t -> issue:Keeper_chat_notice.t -> message:string ->
    Server_keeper_chat_turn.queued_turn_outcome option -> Server_keeper_chat_turn.queued_turn_outcome option * Keeper_chat_notice.t option
  val direct_reply_terminal_error :
    ?has_visible_blocks:bool ->
    Yojson.Safe.t option ->
    string ->
    Keeper_request_failure.cause option
  val persisted_reply_blocks :
    reply:string ->
    turn_outcome:Keeper_turn_outcome.t ->
    Keeper_chat_blocks.chat_block list option ->
    Keeper_chat_blocks.chat_block list option
  val queued_delivery_outcome_of_turn_ref :
    Ids.Turn_ref.t option -> Server_keeper_chat_turn.queued_turn_outcome
  val committed_delivery_outcome :
    turn_ref:Ids.Turn_ref.t option ->
    (unit, string) result ->
    (Server_keeper_chat_turn.queued_turn_outcome, string) result
  val empty_reply_delivery_plan :
    has_visible_blocks:bool ->
    has_tool_calls:bool ->
    [ `Visible_blocks | `Tool_calls_only | `Failure ]

  val control_turn_delivery :
    turn_outcome:Keeper_turn_outcome.t ->
    spoken:string option ->
    [ `Assistant_row of string | `Tool_calls_only ]
  (** What a control-boundary or external-effect turn writes. [spoken] is the
      turn's trimmed words. Words are kept on every outcome; only a wordless
      [External_effect_completed] writes no assistant row. *)

  val surface_context_to_instructions : Yojson.Safe.t -> string option
  val keeper_tool_failure_log_details :
    tool_name:string ->
    agent_name:string ->
    duration_ms:int ->
    streaming:bool ->
    error_body:string ->
    failure_class:Tool_result.tool_failure_class ->
    Yojson.Safe.t

  type operation_wire_projection_mode = Server_keeper_chat_operation_runner.operation_wire_projection_mode =
    | Adapter_projects
    | Recorder_projects
    | No_observer_projection
  val operation_wire_projection_mode_of_channel :
    Keeper_continuation_channel.t -> Server_keeper_chat_operation_runner.operation_wire_projection_mode
  val create_operation_event_bus :
    sw:Eio.Switch.t ->
    base_path:string ->
    keeper_name:string ->
    continuation_channel:Keeper_continuation_channel.t ->
    first_seq:int ->
    ?now:(unit -> float) ->
    journals:(Keeper_chat_operation.Operation_id.t * Keeper_chat_event_log.journal) list ->
    unit ->
    Keeper_chat_events.t
  val on_operation_execution_settled :
    base_path:string ->
    keeper_name:string ->
    claimed_operation_id:Keeper_owner.Chat_operation.Operation_id.t option ->
    operations:Keeper_chat_operation.t list ->
    execution:Keeper_operation_runner.operation_execution ->
    unit
  val on_queued_operation_cancelled :
    base_path:string ->
    keeper_name:string ->
    operations:Keeper_chat_operation.t list ->
    unit

  val publish_operation_live_event :
    base_path:string ->
    keeper_name:string ->
    operation_id:string ->
    position:Chat_frame_position.t option ->
    Ag_ui.event ->
    unit
  (** Hands [event] to every live sink registered for the operation, as a
      running turn does. *)

  val publish_stream_events :
    redact_text:(string -> string) ->
    base_dir:string ->
    publish:(Keeper_chat_events.keeper_chat_event -> unit) ->
    Server_keeper_chat_turn.keeper_stream_bridge_state ->
    (int * Agent_core.Types.sse_event) list ->
    Server_keeper_chat_turn.keeper_stream_bridge_state
  (** What a chat request does with the events its
      {!Keeper_stream_text_redaction.Scoped} redactor released: translate each
      under its stream scope and publish the chat events in order. *)

  val canonical_user_attachment_ids : Server_keeper_chat_request.keeper_chat_stream_request -> string list
  val tool_result_attachment_ids :
    dated_store_root:Dated_jsonl.Store.root ->
    keeper_name:string ->
    execution_id:Ids.Execution_id.t ->
    string list
end
