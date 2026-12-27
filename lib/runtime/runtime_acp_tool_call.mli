(** Which tool a host's call names: tells MASC's MCP tools from the host's own. *)

val read_path_within : read_roots:string list -> string -> bool
(** Whether a host may read this path: absolute, resolvable, and inside one of
    [read_roots] once links and [..] are resolved. *)

val classify_tool_call :
  driver:Runtime_acp_driver.driver -> ?managed_schema_root:string * string ->
  ?saved_results_root:string -> ?mcp_server_name:string -> Runtime_acp_tool_frame.t -> Runtime_acp_protocol.tool_call_identity

val classify_tool_call_json :
  driver:Runtime_acp_driver.driver -> ?managed_schema_root:string * string ->
  ?saved_results_root:string -> ?mcp_server_name:string -> Yojson.Safe.t -> Runtime_acp_protocol.tool_call_identity

val is_acp_image_generation_tool_name : string -> bool

val acp_tool_identity_emits_generated_media : Runtime_acp_protocol.tool_call_identity -> bool
