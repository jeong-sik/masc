(** Reads the lines Claude Code prints: frame kinds, assistant blocks, tool results and token usage. *)

val agent_retry_fields : string list

type frame_kind =
  | Frame_control_request
  | Frame_control_response
  | Frame_control_cancel_request
  | Frame_stream_event
  | Frame_assistant
  | Frame_rate_limit_event
  | Frame_result
  | Frame_user
  | Frame_system
  | Frame_tool_progress
  | Frame_command_lifecycle
  | Frame_other of string

val frame_kind_to_tag : frame_kind -> string

val parse_wire_line : string -> (Yojson.Safe.t, Runtime_claude_error.error) result

val wire_fields :
  Yojson.Safe.t ->
  (frame_kind * (string * Yojson.Safe.t) list, Runtime_claude_error.error) result

val initialize_request : string -> Yojson.Safe.t

val parse_control_response :
  expected_request_id:string -> (string * Yojson.Safe.t) list ->
  (unit, Runtime_claude_error.error) result

val image_block : Runtime_claude_turn.image_input -> Yojson.Safe.t

val user_message : content:Yojson.Safe.t list -> Yojson.Safe.t
(** The turn input as one line for the client, with an id of its own.
    [session_id] is the constant the SDK sends: the session is the one the
    client was started with. *)

val parse_rate_limit :
  expected_session_id:string -> (string * Yojson.Safe.t) list ->
  (Runtime_claude_turn.rate_limit, Runtime_claude_error.error) result

type assistant_block =
  | Assistant_text of string
  | Assistant_thinking of string
  | Assistant_native_tool of Runtime_native_tools.observation

type assistant_origin =
  | Model_response
  | Api_error_diagnostic of Runtime_claude_turn.api_error_cause option

type assistant_scope = Root_response | Child_response of string

val assistant_scope :
  stage:string -> (string * Yojson.Safe.t) list ->
  (assistant_scope, Runtime_claude_error.error) result

val non_blank : string option -> string option

val turn_usage_of_fields :
  (string * Yojson.Safe.t) list -> Runtime_claude_turn.turn_usage option

val new_assistant_usage : unit -> Runtime_claude_turn.assistant_usage

val observe_assistant_usage :
  Runtime_claude_turn.assistant_usage -> message_id:string option ->
  Runtime_claude_turn.request_input option -> unit

val parse_assistant :
  expected_session_id:string -> tools:Runtime_claude_turn.dynamic_tool list ->
  (string * Yojson.Safe.t) list ->
  (assistant_scope * assistant_origin * string * string * (int * assistant_block) list * string option * Runtime_claude_turn.request_input option, Runtime_claude_error.error) result

val native_tool_results :
  expected_session_id:string -> (string * Yojson.Safe.t) list ->
  ((string * Runtime_native_tools.completion) list, Runtime_claude_error.error) result
