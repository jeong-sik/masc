(** The answer of a Keeper turn: the dispatch that produces it and the reply contract it must meet. *)

(** {1 Reply chunks} *)

val split_keeper_reply_chunks : string -> string list
(** Splits a reply the provider did not stream into the text deltas published
    in its place: after a sentence end followed by whitespace, after the first
    newline of a blank line, and at a space once a chunk passes the hard-wrap
    width. [String.concat "" (split_keeper_reply_chunks text) = text] for every
    [text]; no chunk is empty. *)

(** {1 The answer of a turn} *)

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
  { turn_outcome : Keeper_turn_outcome.t
  ; turn_ref : Ids.Turn_ref.t
  ; external_effect_target : Keeper_surface_post.delivery_target option
      (** Completed surface-post evidence. Required for [Terminal_effect_settled]
          and optional for [Continuation_checkpoint], where completed delivery
          does not settle the unfinished operation. Rejected on other outcomes. *)
  ; visible_reply : string
      (** The words a reader gets, with secrets hidden. [""] when a tool already
          delivered the reply. *)
  }

val canonical_reply_payload_error_to_string :
  canonical_reply_payload_error -> string

val keeper_tool_failure_log_details : tool_name:string -> agent_name:string -> duration_ms:int -> streaming:bool -> error_body:string -> failure_class:Tool_result.tool_failure_class -> [> `Assoc of (string * [> `Bool of bool | `Int of int | `String of string ]) list ]

(** What a Keeper's turn answered. *)
type dispatched =
  | Settled of
      { body : string  (** The reply payload ({!canonical_reply_payload_of_body}). *)
      ; reply_capture : Keeper_reply_capture.t option
      }
  | Refused of
      { failure_class : Tool_result.tool_failure_class
      ; message : string
      ; failure : (Keeper_request_failure.t * Ids.Turn_ref.t option) option
          (** Why, and which turn it was. [None] when the turn gave only
              [message]. *)
      }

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
  dispatched
(** Runs the admitted turn, which reports to the three callbacks while it goes,
    and records the call in the audit log, telemetry and the tool registry. A
    crash and an operator's interrupt come back as [Refused]; only the
    cancellation of this fiber is raised. There is no timeout here: the turn's
    own limits end it. *)

val canonical_reply_payload_of_body : redact_text:(string -> string) -> string -> (canonical_reply_payload, canonical_reply_payload_error) result

val reply_contract_field_of_payload_error : canonical_reply_payload_error -> Keeper_request_failure.reply_contract_field

val persisted_error_reply : string -> string

val turn_ref_of_body_opt : string -> Ids.Turn_ref.t option

val projection_failure_issue : canonical_reply_payload -> Connector_laws.issue
