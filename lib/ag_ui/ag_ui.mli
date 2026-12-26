(** AG-UI Protocol — Agent-User Interface Event Bridge.

    Translates MASC internal events to the AG-UI protocol format
    (CopilotKit standard). AG-UI sits at Layer 1 (Agent↔User),
    complementing MCP (Layer 2) and A2A (Layer 3).

    @see <https://docs.ag-ui.com/concepts/events>
    @since 2.60.0 *)

(** {1 Event Types} *)

type response_identity = { response_generation : int; response_scope : int }

type text_response =
  | Server_text  (** Text the server writes itself: no provider response. *)
  | Observed_response of response_identity

type role = Keeper_chat_wire.Keeper_chat_wire_t.role =
  | Developer
  | System
  | Assistant
  | User

type custom_name = Keeper_chat_wire.Keeper_chat_wire_t.custom_name
(** What a [CUSTOM] frame's value holds. *)

(** {1 Event} *)

type event = private Keeper_chat_wire.Keeper_chat_wire_t.frame
(** One AG-UI frame. Its type and JSON come from
    lib/keeper_chat_wire/keeper_chat_wire.atd. Only the constructors below
    build one; read it with [(event :> Keeper_chat_wire_t.frame)]. *)

(** {1 Constructors}

    One constructor per frame kind. Each takes only the fields that kind
    carries on the wire (lib/keeper_chat_wire/keeper_chat_wire.atd), so a
    frame without a required field cannot be built. [thread_id] and
    [run_id] are top-level fields of [RUN_STARTED] and [RUN_FINISHED] only;
    the other kinds carry them, and masc's stream fields, in
    [metadata.masc]. [timestamp] is seconds
    since the Unix epoch on the server clock and defaults to
    [Time_compat.now ()] at call time; the frame carries it as whole
    milliseconds ({!timestamp_ms}). *)

val timestamp_ms : float -> int
(** Seconds since the Unix epoch as the whole milliseconds a frame carries,
    rounded to the nearest millisecond. *)

type tool_stream_occurrence =
  { stream_scope : int
  ; provider_message_id : string option
  ; block_index : int
  }
(** Where a streamed tool call sits in its provider response. *)

type tool_call =
  { run_id : string
  ; turn : int
  ; occurrence : tool_stream_occurrence
  ; provider_tool_call_id : string option
  }
(** The streamed tool call a [TOOL_CALL_*] frame names. [turn] is the
    journal seq of the turn's [Run_started]. [provider_tool_call_id] is the
    provider's id for the call, which it may leave out or reuse; the frame
    carries it in [metadata.masc.providerToolCallId]. *)

val tool_call_id : tool_call -> string
(** [keeper-tool-<run_id>-<turn>-<stream_scope>-<block_index>], the
    [toolCallId] of the call's frames (RFC-agui-1-0-conformance D2). The run
    id is one per thread, the turn one per run, the stream scope fresh on
    every runtime attempt and the block index one per scope, so no two calls
    of a thread share it. The three integers end the id, so it reads one way
    even when the run id holds a [-]. *)

type message_author =
  | Provider_scope of int
      (** The provider response at this stream scope of the turn. *)
  | Server_written
      (** Text the server writes itself, which has no provider response. *)

type text_message =
  { message_run_id : string
  ; message_turn : int
  ; author : message_author
  }
(** The text message one author writes in a turn. [message_turn] is the
    journal seq of the turn's [Run_started], as in {!tool_call}. *)

val text_message_id : text_message -> string
(** [keeper-message-<run_id>-<turn>-<stream_scope>], or
    [keeper-message-<run_id>-<turn>-server] for {!Server_written}: the
    [messageId] of the message's frames (RFC-agui-1-0-conformance D2). One
    provider response is one message; the stream scope is fresh on every
    runtime attempt, so no two responses of a run share it. *)

type reasoning =
  { reasoning_run_id : string
  ; reasoning_turn : int
  ; response : response_identity
  ; block_index : int
  }
(** One provider thinking block: the response it is in and its index there.
    The frames carry [response] and [block_index] in [metadata.masc]. *)

val reasoning_id : reasoning -> string
(** [keeper-reasoning-<run_id>-<turn>-<stream_scope>-<block_index>], the
    [messageId] of the block's [REASONING_*] frames. Its own prefix keeps it
    apart from the text message of the same response, and the block index
    from the response's other thinking blocks. *)

type run_outcome = Keeper_chat_wire.Keeper_chat_wire_t.run_outcome_kind =
  | Run_succeeded
  | Run_cancelled

val run_started :
  ?timestamp:float ->
  thread_id:string ->
  run_id:string ->
  acceptance:Keeper_chat_wire.Keeper_chat_wire_t.masc_run_started ->
  unit ->
  event
(** The head of a Keeper chat response: [protocolVersion] is
    {!protocol_version}, and [metadata.masc] is [acceptance]. *)

val events_run_started : ?timestamp:float -> thread_id:string -> run_id:string -> unit -> event
(** A run head with no operation, so no metadata: the first frame of
    [/ag-ui/events], and of a [RunAgentInput] response that starts no turn. *)

val run_finished :
  ?timestamp:float ->
  thread_id:string ->
  run_id:string ->
  outcome:run_outcome ->
  unit ->
  event
(** The end of a run that did not fail. *)

val run_error : ?timestamp:float -> message:string -> ?code:string -> unit -> event
(** A [RUN_ERROR] names no thread or run: it ends the run its stream has
    open (AG-UI 1.0 [RunErrorEvent]).
    @raise Invalid_argument when [message] is blank. *)

val with_run_id : run_id:string -> event -> event
(** [event] naming run [run_id]: a [RUN_STARTED] or [RUN_FINISHED] with that
    top-level [runId], any other frame unchanged. A [RunAgentInput] response
    names the client's runId in its run frames (RFC-agui-1-0-conformance D3
    「입력 해석」). *)

val text_message_start :
  ?timestamp:float ->
  thread_id:string ->
  ?run_id:string ->
  message_id:string ->
  role:role ->
  unit ->
  event

val text_message_content :
  ?timestamp:float ->
  thread_id:string ->
  ?run_id:string ->
  message_id:string ->
  text_response:text_response ->
  delta:string ->
  unit ->
  event

val text_message_end :
  ?timestamp:float ->
  thread_id:string ->
  ?run_id:string ->
  message_id:string ->
  unit ->
  event

val reasoning_start : ?timestamp:float -> thread_id:string -> reasoning -> event
val reasoning_message_start : ?timestamp:float -> thread_id:string -> reasoning -> event

val reasoning_message_content :
  ?timestamp:float -> thread_id:string -> delta:string -> reasoning -> event

val reasoning_message_end : ?timestamp:float -> thread_id:string -> reasoning -> event
val reasoning_end : ?timestamp:float -> thread_id:string -> reasoning -> event

val tool_call_start :
  ?timestamp:float -> thread_id:string -> tool_call_name:string -> tool_call -> event

val tool_call_args :
  ?timestamp:float -> thread_id:string -> tool_call -> delta:string -> event
(** [delta] is appended to the call's arguments text (AG-UI 1.0 has no
    snapshot). *)

val tool_call_end : ?timestamp:float -> thread_id:string -> tool_call -> event

val custom :
  ?timestamp:float ->
  thread_id:string ->
  ?run_id:string ->
  name:custom_name ->
  Yojson.Safe.t ->
  event
(** A [CUSTOM] frame. [name] says what the value holds. *)

(** One message of a {!messages_snapshot}, in a shape the AG-UI 1.0 [Message]
    schema accepts. Every id is one masc chose (RFC-agui-1-0-conformance D3
    「snapshot 메시지」). *)
type snapshot_message =
  | User_message of {
      id : string;
      content : string;
    }
  | Assistant_message of {
      id : string;
      content : string;
    }
  | Assistant_tool_call of {
      id : string;
      tool_call_id : string;
      name : string;
      arguments : string;  (** The call's arguments text, as the provider wrote it. *)
    }  (** An assistant message holding one tool call and no text. *)
  | System_message of {
      id : string;
      content : string;
    }
(* No reasoning: masc stores no thinking text to give back, and the path that
   sends snapshots sends no live reasoning either (RFC-agui-1-0-conformance
   D3 「reasoning」). *)

val messages_snapshot : ?timestamp:float -> snapshot_message list -> event
(** [MESSAGES_SNAPSHOT]: the whole conversation, in order. A 1.0 client
    replaces its messages with it and drops the ones it lacks;
    [@ag-ui/client] 1.0.5 keeps its reasoning messages, which a snapshot
    never carries (RFC-agui-1-0-conformance D3 「reasoning」). *)

val tool_call_args_replaced :
  ?timestamp:float -> thread_id:string -> tool_call -> snapshot:string -> event
(** [masc.KEEPER_TOOL_CALL_ARGS_REPLACED]: a provider snapshot that rewrites
    the arguments text the call's [TOOL_CALL_ARGS] built. AG-UI 1.0 only
    appends, so a 1.0 client keeps its text (RFC-agui-1-0-conformance Q5). *)

val input_part_skipped :
  ?timestamp:float ->
  thread_id:string ->
  run_id:string ->
  message_id:string ->
  Keeper_chat_wire.Keeper_chat_wire_t.skipped_input_part
  * Keeper_chat_wire.Keeper_chat_wire_t.skipped_input_part list ->
  event
(** [masc.KEEPER_INPUT_PART_SKIPPED]: the parts of the client's user message
    [message_id] that the run did not read, at least one
    (RFC-agui-1-0-conformance D3 「입력 해석」). *)

val restore_failed :
  ?timestamp:float ->
  thread_id:string ->
  run_id:string ->
  Keeper_chat_wire.Keeper_chat_wire_t.restore_failed ->
  event
(** [masc.KEEPER_RESTORE_FAILED]: the response could not read the rows its
    [MESSAGES_SNAPSHOT] needs and sends no snapshot, so the client keeps the
    messages it has (RFC-agui-1-0-conformance D3 「이벤트 순서」). *)

(** {1 Serialization} *)

val event_to_json : event -> Yojson.Safe.t

val event_of_json : Yojson.Safe.t -> (event, string) result
(** Reads what {!event_to_json} wrote in another process of this server. *)
(** The frame's JSON, as the generated writer writes it. *)

val event_to_sse : ?id:int -> event -> string
(** Format an event as a single SSE [data:] line followed by [\n\n]. The
    [/ag-ui/events] stream's [id] is its delivery id. *)

val chat_event_to_sse : ?position:Chat_frame_position.t -> event -> string
(** {!event_to_sse} for a Keeper chat stream frame: the [id] field carries
    the frame's position ({!Sse_wire.format_chat_frame}). *)

(** {1 MASC → AG-UI Mapping} *)

val default_thread_id : string
(** Thread ID used by the single-namespace MASC bridge (["default"]). *)

val of_custom : ?timestamp:float -> name:custom_name -> Yojson.Safe.t -> event
(** {!custom} on {!default_thread_id} without a run. *)

(** {1 Protocol Metadata} *)

val protocol_version : string
(** The AG-UI version RUN_STARTED declares, ["1.0"]. *)

val keeper_thread_id : string -> string
(** [keeper_thread_id name] is the threadId of a Keeper's one conversation,
    ["keeper:" ^ name]. Every run masc streams for that Keeper carries it, and
    a [RunAgentInput] must name it. *)
