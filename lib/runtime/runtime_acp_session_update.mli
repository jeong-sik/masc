(** Reads what a host reports: session updates, prompt usage, capabilities, modes, models and options. *)

type host_saved_key =
  | By_tool_call of string
  | By_path of string

val parse_session_update_with :
  driver:Runtime_acp_driver.driver -> ?managed_schema_root:string * string ->
  ?saved_results_root:string ->
  ?mcp_server_name:string -> ?merged_wire:Runtime_acp_tool_call.tool_call_wire ->
  Yojson.Safe.t -> Runtime_acp_protocol.stream_event option

val parse_session_update :
  driver:Runtime_acp_driver.driver -> Yojson.Safe.t ->
  Runtime_acp_protocol.stream_event option

val parse_prompt_usage_for :
  channel:Runtime_acp_driver.usage_channel -> span:Runtime_acp_driver.usage_count_span ->
  Yojson.Safe.t -> Runtime_acp_usage.usage

val parse_prompt_usage_of_profile :
  Runtime_acp_driver.driver_profile -> Yojson.Safe.t -> Runtime_acp_usage.usage

val parse_capabilities : Yojson.Safe.t -> Runtime_acp_protocol.agent_capabilities

val parse_initialize_result :
  Yojson.Safe.t -> (Runtime_acp_protocol.agent_capabilities, string) result

val session_fields : session_id:string -> Yojson.Safe.t -> Runtime_acp_protocol.session_info

val parse_session_info : Yojson.Safe.t -> (Runtime_acp_protocol.session_info, string) result
