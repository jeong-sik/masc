(** The answer of a Keeper turn: the dispatch that produces it, and what of it a reader gets. *)

(** {1 Reply chunks} *)

val split_keeper_reply_chunks : string -> string list
(** Splits a reply the provider did not stream into the text deltas published
    in its place: after a sentence end followed by whitespace, after the first
    newline of a blank line, and at a space once a chunk passes the hard-wrap
    width. [String.concat "" (split_keeper_reply_chunks text) = text] for every
    [text]; no chunk is empty. *)

(** {1 The answer of a turn} *)

val keeper_tool_failure_log_details : tool_name:string -> agent_name:string -> duration_ms:int -> streaming:bool -> error_body:string -> failure_class:Tool_result.tool_failure_class -> [> `Assoc of (string * [> `Bool of bool | `Int of int | `String of string ]) list ]

val execute_keeper_stream_tool_streaming :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  on_event:(Agent_core.Types.sse_event -> unit) ->
  on_tool_stream_observation:(Keeper_hooks_agent_core.tool_stream_observation -> unit) ->
  on_tool_result_ready:
    (tool_call_id:string ->
     turn:int ->
     planned_index:int ->
     execution_id:Ids.Execution_id.t ->
     is_error:bool option ->
     unit) ->
  ?approval_gate:Keeper_tool_approval_gate.t ->
  operation_id:Keeper_chat_operation.Operation_id.t ->
  admission_token:Keeper_turn_dispatch_authority.token ->
  Mcp_server.server_state ->
  agent_name:string ->
  message:Keeper_invocation_contract.direct_message ->
  input_speaker:Keeper_input_speaker.t ->
  chat_writer:Keeper_chat_writer.t ->
  input_writers:Outside_text_writer.identity list ->
  input_marker:Keeper_input_marker.t ->
  continuation_channel:Keeper_continuation_channel.t ->
  Keeper_request_outcome.t
(** Runs the admitted turn, which reports to the three callbacks while it goes,
    and records the call in the audit log, telemetry and the tool registry. A
    crash and an operator's interrupt come back as [Turn_failed]; only the
    cancellation of this fiber is raised. There is no timeout here: the turn's
    own limits end it. *)

type public_reply = private
  { visible_reply : string
      (** The Keeper's words with secrets hidden. [""] when a tool delivered
          the message itself. *)
  ; turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; delivered_to : Keeper_surface_post.delivery_target option
  }
(** What readers and the chat rows get of an answer. *)

val public_reply :
  redact_text:(string -> string) -> Keeper_request_outcome.answer -> public_reply

val persisted_error_reply : string -> string

val projection_failure_issue : public_reply -> Connector_laws.issue
