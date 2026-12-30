(** How a call to an ACP host fails, what the agent was last seen doing, and the text of both. *)

(** Most recent client, agent or tool activity. Only a completed request
    write counts as a sent frame. *)
type agent_activity =
  | Client_started
  | Request_write_started of string
  | Request_sent of string
      (** MASC sent this request (method name) and has heard nothing since. *)
  | Agent_message
  | Agent_media_output
  | Agent_thought
  | Agent_tool_call_started of
      { title : string
      ; status : Runtime_acp_protocol.tool_call_status
      }
      (** The agent reported a tool call of its own ([tool_call]). *)
  | Agent_tool_call_updated of
      { title : string option
      ; status : Runtime_acp_protocol.tool_call_status option
      }
  | Agent_usage
  | Agent_mode of string
  | Agent_config_options
  | Agent_session_update of string option
      (** A [session/update] MASC turns into no event, by its [sessionUpdate]. *)
  | Agent_permission_request of string option
  | Masc_tool_started
  | Masc_tool_finished

type activity_trace =
  { last : agent_activity
  ; age_s : float  (** Seconds between [last] and the moment the trace was read. *)
  ; masc_tools_in_flight : int
      (** MASC tool calls bracketed by {!Runtime_acp_connection.with_external_activity} still running. *)
  }

val tool_call_status_to_string : Runtime_acp_protocol.tool_call_status -> string

val agent_activity_to_string : agent_activity -> string

val activity_trace_to_string : activity_trace -> string

type error =
  | Invalid_config of string
  | Login_missing
      (** The login file the account names is not on this host: nobody logged in
          to the client, or somebody logged out. Nothing was started. *)
  | Spawn_refused of Process_eio.spawn_refusal
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Rpc_error of
      { method_name : string
      ; code : int
      ; message : string
      ; data : Yojson.Safe.t option
      ; refusal : Llm_provider.Retry.signal_refusal option
      ; answer_or_tool_began : bool
          (** The host had sent a part of its answer or started a tool call
              before this error. [false] outside {!prompt}. *)
      }
  | Timeout of Runtime_timeout_payload.t
  | Process_exited of
      { detail : string
      ; stderr_tail : string
      ; last_activity : activity_trace option
          (** Set when a request ended this way: what the agent last did and
              how long before the end. [detail] starts with the request's
              method name. [None] for a failure outside a request. *)
      }
  | Host_turn_failed of
      { code : string  (** The host's own error code. *)
      ; message : string
      ; refusal : Llm_provider.Retry.signal_refusal option
          (** The same reading of [message] an [Rpc_error] gets. *)
      ; answer_or_tool_began : bool  (** As in [Rpc_error]. *)
      }
      (** [session/prompt] answered with a stop reason, and the host's own
          session record says the prompt failed. [kimi acp] answers a prompt
          it could not run, such as one refused for the account's usage
          limit, with [end_turn] and no message; the cause is only in its
          record. Kimi Code 2.7.3 writes that record after the answer, so
          {!Runtime_acp_client.prompt} reads it again for up to 3 s until it holds the prompt's
          ending (#55292). If fewer starts than calls arrive before that
          deadline, an unassignable ending cannot establish a refusal. *)
  | Client_closed
  | Message_over_client_limit of Runtime_acp_driver.message_over_limit
      (** {!Runtime_acp_client.validate_prompt_blocks} refused the message before it was sent:
          the host would cut it ({!Runtime_acp_profile.check_message_bytes}). Nothing reached the
          host, and the account is not at fault. *)

val error_to_string : error -> string
(** The whole error, the host's message and data included. The client
    writes this text to the server log when an [Rpc_error] answer arrives
    and when {!Runtime_acp_client.prompt} reads a [Host_turn_failed] from the host's record.
    A Keeper row keeps only such an error's code and the message's length
    (#57370). *)

val rpc_error
  :  method_name:string
  -> code:int
  -> message:string
  -> data:Yojson.Safe.t option
  -> error
(** Decode provider refusal evidence at the RPC boundary. An HTTP status in
    [code] takes precedence over structured [data]. A string-valued [data]
    must be a complete JSON object or array. [message] is diagnostic text. *)

type jsonrpc_code =
  | Jsonrpc_parse_error
  | Jsonrpc_invalid_request
  | Jsonrpc_method_not_found
  | Jsonrpc_invalid_params
  | Jsonrpc_internal_error
  | Jsonrpc_server_error of int
  | Jsonrpc_http_status of int
  | Jsonrpc_other_code of int

val jsonrpc_code_of_int : int -> jsonrpc_code
(** Partition a JSON-RPC 2.0 error integer into its closed wire taxonomy so
    negative JSON-RPC protocol/server codes ([-32700..-32000]) are never
    conflated with HTTP refusal statuses ([400..599]). *)
