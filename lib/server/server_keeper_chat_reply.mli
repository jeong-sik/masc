(** The answer of a Keeper turn: the dispatch that produces it, the reply contract it must meet, and how a stream ends. *)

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

val keeper_tool_failure_log_details : tool_name:string -> agent_name:string -> duration_ms:int -> streaming:bool -> error_body:string -> failure_class:Tool_result.tool_failure_class -> [> `Assoc of (string * [> `Bool of bool | `Int of int | `String of string ]) list ]

(** Execute keeper dispatch with real-time streaming.
    Calls the private direct-delivery stream which forwards MODEL text deltas to [on_text_delta].
    Projects the typed keeper result into the local HTTP stream response pair.
    No external timeout — keeper internal limits control duration
    (aligned with MCP path, see mcp_server_eio_call_tool.ml:139-143). *)
type stream_dispatch =
  { body : string
  ; disposition : (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition
  ; terminal_failure : (Keeper_request_failure.t * Ids.Turn_ref.t option) option
  ; reply_capture : Keeper_reply_capture.t option
  }

val execute_keeper_stream_tool_streaming : sw:Eio.Switch.t -> clock:[> float Eio.Time.clock_ty ] Eio.Time.clock -> ?on_event:(Agent_core.Types.sse_event -> unit) -> ?on_tool_stream_observation:(Masc.Keeper_hooks_agent_core.tool_stream_observation -> unit) -> ?on_tool_result_ready:(tool_call_id:string -> turn:int -> planned_index:int -> execution_id:Ids.Execution_id.t -> is_error:bool option -> unit) -> ?approval_gate:Masc.Keeper_tool_approval_gate.t -> operation_id:Keeper_chat_operation.Operation_id.t -> admission_token:Masc.Keeper_turn_dispatch_authority.token -> Masc.Mcp_server.server_state -> agent_name:string -> message:Masc.Keeper_invocation_contract.direct_message -> input_speaker:Masc.Keeper_input_speaker.t -> chat_writer:Masc.Keeper_chat_writer.t -> input_writers:Masc.Outside_text_writer.identity list -> input_marker:Masc.Keeper_input_marker.t -> continuation_channel:Keeper_continuation_channel.t -> on_text_delta:(string -> unit) -> stream_dispatch

val canonical_reply_payload_of_body : redact_text:(string -> string) -> string -> (canonical_reply_payload, canonical_reply_payload_error) result

val reply_contract_field_of_payload_error : canonical_reply_payload_error -> Keeper_request_failure.reply_contract_field

val persisted_error_reply : string -> string

val turn_ref_of_body_opt : string -> Ids.Turn_ref.t option

val direct_reply_terminal_error : ?has_visible_blocks:bool -> Yojson.Safe.t option -> string -> Keeper_request_failure.cause option

val persisted_reply_blocks : reply:string -> turn_outcome:Masc.Keeper_turn_outcome.t -> Masc.Keeper_chat_blocks.chat_block list option -> Masc.Keeper_chat_blocks.chat_block list option

val projection_failure_issue : canonical_reply_payload -> Connector_laws.issue

type keeper_stream_terminal_status =
  | Stream_done of canonical_reply_payload
  | Stream_error of Keeper_chat_notice.t
  | Stream_rejected of Keeper_chat_notice.t

type keeper_request_terminal_status =
  | Request_stream of keeper_stream_terminal_status

val keeper_request_terminal_status_to_string : keeper_request_terminal_status -> string

val keeper_request_terminal_status_is_routine : keeper_request_terminal_status -> bool
