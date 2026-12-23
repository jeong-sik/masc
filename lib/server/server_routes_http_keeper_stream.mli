(** Server_routes_http_keeper_stream — keeper chat
    streaming HTTP route + payload parser.

    [Server_routes_http.ml] does
    [include Server_routes_http_keeper_stream] (as part
    of the route facade), and
    [server_routes_http_routes_dashboard] does
    [open Server_routes_http_keeper_stream] to reach
    {!parse_keeper_chat_stream_request} +
    {!handle_keeper_chat_stream} +
    {!keeper_chat_stream_error_json} unqualified.  The
    [module Keeper_stream = ...] aliases in 4 sister
    routing modules are leftover from an earlier
    refactor and currently have no call sites — they
    keep working through the type-passthrough but do not
    add to the surface here.

    External surface (4 entries + 1 record):
    - {b stream tunable} ({!sse_dashboard_retry_backoff_ms}) — SSE
      reconnect backoff shared with the dashboard route.
    - {b request record} ({!keeper_chat_stream_request})
      returned by the parser, consumed by the handler;
      the dashboard route reaches the [.name] field via
      record-pattern access.
    - {b parser} ({!parse_keeper_chat_stream_request})
      reached unqualified by the dashboard route + via
      dotted call from
      [test/test_gate_keeper_backend].
    - {b error envelope}
      ({!keeper_chat_stream_error_json}) reached
      unqualified by the dashboard route when surfacing
      parse / authorization failures.
    - {b SSE handler} ({!handle_keeper_chat_stream})
      drives the per-request SSE stream.

    Internal helpers stay private at this boundary
    (~10 internal lets — [get_origin] / [cors_headers] adapter helpers,
    [keeper_chat_stream_*] sub-renderers + per-event
    framing and connector-context helpers). *)

(** {1 Stream tunables} *)

(** SSE reconnect backoff (ms) primed on the dashboard keeper-chat streams.
    Shared with {!Server_routes_http_routes_dashboard} (reached via [open]) so the
    two dashboard priming sites cannot silently diverge; intentionally distinct
    from {!Server_mcp_transport_http_headers.sse_retry_ms} (the MCP transport). *)
val sse_dashboard_retry_backoff_ms : int

(** {1 Request record} *)

type user_media_block = Keeper_multimodal_input.user_media_block = {
  attachment_id : string;
  name : string;
  mime_type : string;
  size : int option;
}
(** Media user input block carried by the dashboard stream request.
    [attachment_id] points at an entry in [attachments]; raw media stays
    in the attachment payload for the current dashboard contract and is
    not mixed into the text [message]. *)

type user_image_reference = Keeper_multimodal_input.user_image_reference = {
  value : string;
  mime_type : string option;
}

type user_image_source = Keeper_multimodal_input.user_image_source =
  | Attached of user_media_block
  | Url_ref of user_image_reference
  | File_id_ref of user_image_reference

type user_input_block = Keeper_multimodal_input.user_input_block =
  | User_text of string
  | User_image of user_image_source
  | User_document of user_media_block
  | User_audio of user_media_block
  | User_attachment of user_media_block
(** Semantic user-input blocks accepted from the dashboard.  This is a
    MASC request-boundary type, intentionally distinct from the rich chat
    blocks the server produces ([Keeper_chat_blocks.chat_block]) and from
    AGENT_CORE provider blocks. *)

type admission_intent = Queue_only | Interactive of {
  control_token : string; target : Keeper_owner_registry.interactive_target option }

(** Who sent a request besides the route's own speaker. Only a durable
    operation source names one; the HTTP body cannot: the parser always yields
    [Route_speaker]. *)
type request_sender =
  | Route_speaker
      (** The route speaks for itself: the operator, or the connector person
          in [channel_user_id]. *)
  | Sender_keeper of Keeper_identity.Keeper_id.t
      (** A Keeper's own turn sent it ([Keeper_dispatch_ref.Turn_caller]). A
          caller over MCP or HTTP never does, whatever name it gives. *)
  | Agent_session of string
      (** A tool call on the agent channel that is not a Keeper's own turn:
          an MCP client or an HTTP tool route, carrying the name it gave or
          its route resolved. Nothing verified that name. *)

type keeper_chat_stream_request = {
  admission_intent : admission_intent;
  request_id : Keeper_owner.Chat_operation.Operation_id.t;
  name : string;
  message : string;
  user_blocks : user_input_block list;
  turn_instructions : string option;
  surface_context : Yojson.Safe.t option;
  channel : string;
  channel_user_id : string;
  channel_user_name : string;
  channel_workspace_id : string;
  sender : request_sender;
      (** Carried from the durable operation source by
          {!request_sender_of_source}. *)
  attachments : Keeper_chat_store.attachment list;
  direct_message : Keeper_invocation_contract.direct_message;
  since_seq : Server_keeper_chat_replay.resume;
      (** Where a re-POST of the same [request_id] asks the replay to start:
          at the journal seq of the last frame the client received, that
          event included, or the whole turn — which is also what an absent
          field, a first submit, says. When the owner already holds the
          operation the handler replays the journal from there before the
          live sink attaches.
          Decoded by {!Server_keeper_chat_replay.resume_of_wire}: absent
          or an integer [>= 0]; anything else fails the parse. *)
}

val request_sender_of_source :
  Keeper_chat_operation_payload.decoded_source -> request_sender
(** Who sent a durable operation, read from its typed source. A sender Keeper
    wins. The Agent surface without one was written by a tool caller that is
    not a Keeper's own turn ([Keeper_tool_surface_ops.Named_caller]), named by
    [submitted_by]. Every other surface is the route's own speaker. *)
(** Parsed payload of a keeper chat-stream HTTP request.
    [message] retains the nonblank request text verbatim, or uses a text fallback
    when it is blank; [user_blocks] preserves semantic text/media input for the
    block-aware runtime path. [turn_instructions] and [surface_context]
    are optional copilot context fields; when
    [turn_instructions] is absent but [surface_context]
    is present, the surface context is formatted and
    injected as turn instructions. [direct_message] is the validated,
    turn-owned projection carried after this boundary. [channel] and
    [channel_workspace_id] are required together when any
    connector context is supplied; [channel_user_id] and
    [channel_user_name] are optional. *)

(** {1 Reply chunks} *)

val split_keeper_reply_chunks : string -> string list
(** Splits a reply the provider did not stream into the text deltas published
    in its place: after a sentence end followed by whitespace, after the first
    newline of a blank line, and at a space once a chunk passes the hard-wrap
    width. [String.concat "" (split_keeper_reply_chunks text) = text] for every
    [text]; no chunk is empty. *)

(** {1 Parsing} *)

val parse_keeper_chat_stream_request :
  ?base_path:string ->
  media_store:Agent_core.History.media_store ->
  string -> (keeper_chat_stream_request, string) result
(** Parses the HTTP body string into a
    {!keeper_chat_stream_request}.  Returns
    [Error reason] on JSON shape mismatches, missing
    [name] / content, unknown or duplicate fields, wrong field types,
    malformed [user_blocks] / [attachments], or partial connector context. *)

(** {1 Error envelope} *)

val keeper_chat_stream_error_json : string -> Yojson.Safe.t
(** [{ "error": { "message": "…" } }] envelope for
    parse / handler errors. *)

(** {1 SSE response headers} *)

val keeper_chat_stream_request_headers : Httpun.Request.t -> Httpun.Headers.t
(** Headers of a per-turn SSE response, with CORS headers only for an
    authority-admitted [Origin]. The connection closes with the writer: Httpun
    adds no Content-Length to a streaming body, so the writer close is the
    only end of the response. *)

(** {1 Operation runs shared with the RunAgentInput route} *)

(** The frames that end an operation's run: the ends of the items its
    journal left open, then {!For_testing.operation_run_end}. *)
type run_close = { item_ends : Ag_ui.event list; run_end : Ag_ui.event }

val operation_run_close :
  base_path:string -> keeper_name:string -> Keeper_chat_operation.t -> run_close option
(** What every path that ends a run sends -- the settle and queue-cancel
    hooks to live and observer streams, the heartbeat, the end after a
    replay -- so they agree (RFC-agui-1-0-conformance D2 「끊긴 item」). A
    turn whose process stopped wrote no end; a restart requeues it when its
    native call was active, and a cancel can settle it in the queue with
    its items open. Their ends come first, stamped with the completion
    time, with no position. A journal that cannot be read closes nothing,
    after a warning. [None] while the operation is queued or running. *)

val keeper_chat_idle :
  operation:(unit -> Keeper_chat_operation.t option) ->
  run_close:(Keeper_chat_operation.t -> run_close option) ->
  queue_run_end:(run_close -> unit) ->
  Server_sse_response.idle
(** What a quiet stream's response does: sends a keepalive while the
    operation is queued or running, queues the run's end and waits once it
    settled, and waits when its record cannot be read or is not there
    ([None]). *)

val register_operation_live_sink :
  base_path:string ->
  keeper_name:string ->
  operation_id:string ->
  (position:Chat_frame_position.t option -> Ag_ui.event -> unit) ->
  unit ->
  unit
(** Puts every event published for the operation from now on in the sink,
    with its journal position. The returned function removes the sink. *)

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

(** Who a dashboard message is from, for the Keeper it goes to. *)
type dashboard_person =
  | Person_keeper_caller of Keeper_chat_operation_payload.person_caller
      (** A person Keeper's owner, admitted as its caller with the scope of
          the PAT they came with. The turn works for them. *)
  | Writer of Authz_types.User_id.t
      (** The person the gate verified, writing to an Operator Keeper (RFC
          a-turn-that-read-others-text-asks-before-acting-outward §3.1). *)
  | No_person  (** A service credential, or a sender Keeper's message. *)

val dashboard_person :
  keeper_name:string ->
  principal:Authz_types.Principal.t ->
  pat_binding:Authz_types.Pat_binding.t ->
  request_sender ->
  (dashboard_person, Runtime_account_access.refusal) result
(** A person writing to a person Keeper is admitted as its caller by
    {!Runtime_account_access.admit_by_engine_name} before anything is queued,
    so someone who is not its owner, or an owner who may not run it now, is
    refused at submit. A person writing to any other Keeper is its
    [Writer]; a Keeper the zone does not name is refused when the turn
    opens. *)

val source_encoder_of_person :
  dashboard_person ->
  submitted_by:string ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  surface:Surface_ref.t ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  channel_workspace_id:string ->
  conversation_id:string option ->
  external_message_id:string option ->
  workspace_id:string option ->
  extra_mentions:Keeper_identity.Keeper_id.t list ->
  sender_keeper:Keeper_identity.Keeper_id.t option ->
  user_row_origin:Keeper_chat_store.user_row_origin ->
  (Yojson.Safe.t, string) result
(** The source encoder for that person: the person Keeper's caller as
    [person_caller], an Operator Keeper's writer as [dashboard_sender]
    ({!Keeper_chat_operation_payload.source_to_json_with_person_caller},
    {!Keeper_chat_operation_payload.source_to_json_with_dashboard_sender}). *)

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
  keeper_chat_stream_request ->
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

(** {1 Owner operation turn execution} *)

type queued_turn_failure_kind =
  | Turn_failed
  | Turn_cancelled
  | No_visible_reply
  | Missing_turn_ref
  | Transcript_persist_failed
  | Stream_projection_failed

type queued_turn_outcome =
  | Delivered of { outcome_ref : string }
  | Failed of
      { kind : queued_turn_failure_kind
      ; detail : string
      }

type turn_submission =
  | Owner_operation of
      { operation_id : Keeper_owner.Chat_operation.Operation_id.t
      ; admission_token : Keeper_turn_dispatch_authority.token
      ; execution_sw : Eio.Switch.t
      ; surface : Surface_ref.t
      ; speaker : Keeper_chat_store.speaker
      ; conversation_id : string option
      ; external_message_id : string option
      ; workspace_id : string option
      ; extra_mentions : Keeper_identity.Keeper_id.t list
      ; passive_quote : Keeper_chat_store.passive_quote option
          (** What the turn quoted from its conversation's passive rows; its
              user row records it. *)
      ; dashboard_sender : Authz_types.User_id.t option
          (** The person the route admitted as the message's writer
              ({!Keeper_chat_operation_payload.dashboard_writer}); its user
              row records it. *)
      ; input_writers : Outside_text_writer.identity list
          (** Whose words the turn's rendered input carries
              ({!Keeper_input_entry.writers}). The turn adds them to its
              session record before it runs. *)
      ; input_marker : Keeper_input_marker.t
          (** The mark the rendered input's host lines open with
              ({!Keeper_input_entry.render}). The turn names it in the
              Admitted Request Source. *)
      ; chat_writer : Keeper_chat_writer.t
          (** Who wrote the message, read once when the turn was prepared.
              The input speaker, the turn owner and the principal all read
              this judgment. *)
      }

val process_single_turn :
  batch_binding:(Keeper_chat_operation.Operation_id.t * Keeper_chat_operation.Operation_id.t) option ->
  user_row_origin:Keeper_chat_store.user_row_origin ->
  submission:turn_submission ->
  state:Mcp_server.server_state ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  thread_id:string ->
  continuation_channel:Keeper_continuation_channel.t ->
  closed:bool ref ->
  client_disconnects:(Eio.Switch.t * unit Eio.Stream.t) option ->
  payload:keeper_chat_stream_request ->
  run_id:string ->
  message_id:string ->
  agent_name:string ->
  events:Keeper_chat_events.t ->
  queued_turn_outcome option
(** Execute one already-claimed Owner operation and publish its live turn
    events. The operation owns transcript provenance, admission, cancellation,
    and terminal settlement; this function never creates another durable
    request identity. [closed] and [client_disconnects] affect only a live SSE
    projection, never the accepted operation. [user_row_origin] decides whether
    the operation appends the user row or observes an upstream append.

    With no visible blocks, the operation records a typed terminal failure
    rather than inventing assistant prose. *)

val operation_runner :
  state:Mcp_server.server_state ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  turn_reactions:Server_slack_turn_reactions.t ->
  Keeper_operation_runner.operation_runner
(** Production runner installed into every Keeper Owner. It leaves the FIFO
    head Queued until the Keeper registry entry exists and is healthy, then
    claims exactly once, streams events by runtime base, Keeper and operation id,
    and joins terminal
    connector delivery before returning. *)

(** {1 Testing helpers} *)

type canonical_reply_payload_error =
  | Malformed_reply_json of { parser_detail : string }
  | Reply_payload_not_object
  | Missing_payload_field of string
  | Duplicate_payload_field of string
  | Invalid_payload_field_type of string
  | Unknown_turn_outcome
  | Invalid_turn_ref
  | Invalid_external_effect_target of string

type canonical_reply_payload =
  { payload_json : Yojson.Safe.t
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; external_effect_target : Keeper_surface_post.delivery_target option
      (** Completed surface-post evidence. Required for [Terminal_effect_settled]
          and optional for [Continuation_checkpoint], where completed delivery
          does not settle the unfinished operation. Rejected on other outcomes. *)
  ; visible_reply : string
  ; poll_body : string
  }

val canonical_reply_payload_error_to_string :
  canonical_reply_payload_error -> string

type keeper_stream_bridge_state = Keeper_chat_agent_core_stream_bridge.state
(** Per-stream AGENT_CORE event bridge state. Abstract outside tests so callers cannot
    construct synthetic stream correlation state. *)

type translated_keeper_stream_event =
  Keeper_chat_agent_core_stream_bridge.translated_event = {
  bridge_state : keeper_stream_bridge_state;
  chat_events : Keeper_chat_events.keeper_chat_event list;
}
(** Result of translating one typed AGENT_CORE stream event into keeper chat events. *)

module For_testing : sig
  val connector_turn_payload :
    base_path:string ->
    clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
    keeper_name:string ->
    operation_id:Keeper_chat_operation.Operation_id.t ->
    received_at:float ->
    source:Yojson.Safe.t ->
    input:Yojson.Safe.t ->
    (keeper_chat_stream_request * Keeper_chat_store.user_row_origin,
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
    outcome:queued_turn_outcome option -> delivery:(unit, string) result ->
    Keeper_operation_runner.operation_execution
  val parse_request :
    ?base_path:string ->
    media_store:Agent_core.History.media_store ->
    string -> (keeper_chat_stream_request, string) result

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
    | Run_end of run_close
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
    run_end:(unit -> run_close option) ->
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
  val has_connector_context : keeper_chat_stream_request -> bool
  val has_external_speaker : keeper_chat_stream_request -> bool
  val message_for_request : keeper_chat_stream_request -> string
  val chat_surface_of_request : keeper_chat_stream_request -> Surface_ref.t
  val chat_speaker_of_request : keeper_chat_stream_request -> Keeper_chat_store.speaker
  val approval_gate_for_speaker :
    Keeper_chat_store.speaker -> create:(unit -> 'gate) -> 'gate option
  (** The tool approval gate a turn gets from who started it: [create ()]
      for the operator, for a person on a connector and for an agent session,
      [None] for a request a Keeper sent. *)
  val input_speaker_of_request :
    chat_writer:Keeper_chat_writer.t ->
    keeper_chat_stream_request ->
    Keeper_input_speaker.t
  (** The speaker the turn stamps on its input: a guest when [chat_writer]
      names one, else the four cases of {!chat_speaker_of_request}. *)
  val turn_instructions_for_request : keeper_chat_stream_request -> string option
  val direct_message_of_request :
    keeper_chat_stream_request -> Keeper_invocation_contract.direct_message
  val canonical_reply_payload_of_body :
    redact_text:(string -> string) ->
    string ->
    (canonical_reply_payload, canonical_reply_payload_error) result
  val projection_failure_issue : canonical_reply_payload -> Keeper_chat_notice.t
  val publish_turn_failure :
    Keeper_chat_events.t -> issue:Keeper_chat_notice.t -> message:string ->
    queued_turn_outcome option -> queued_turn_outcome option * Keeper_chat_notice.t option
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
    Ids.Turn_ref.t option -> queued_turn_outcome
  val committed_delivery_outcome :
    turn_ref:Ids.Turn_ref.t option ->
    (unit, string) result ->
    (queued_turn_outcome, string) result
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

  type operation_wire_projection_mode =
    | Adapter_projects
    | Recorder_projects
    | No_observer_projection
  val operation_wire_projection_mode_of_channel :
    Keeper_continuation_channel.t -> operation_wire_projection_mode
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
    keeper_stream_bridge_state ->
    (int * Agent_core.Types.sse_event) list ->
    keeper_stream_bridge_state
  (** What a chat request does with the events its
      {!Keeper_stream_text_redaction.Scoped} redactor released: translate each
      under its stream scope and publish the chat events in order. *)

  val canonical_user_attachment_ids : keeper_chat_stream_request -> string list
  val tool_result_attachment_ids :
    dated_store_root:Dated_jsonl.Store.root ->
    keeper_name:string ->
    execution_id:Ids.Execution_id.t ->
    string list
end
