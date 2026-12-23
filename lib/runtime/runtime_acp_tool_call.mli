(** Which tool a host's call names: merges its partial updates and tells MASC's MCP tools from the host's own. *)

val is_read_only_tool_kind : Runtime_acp_protocol.tool_kind option -> bool
(** True for read-only local ACP tool kinds ({!Tool_read}, {!Tool_search},
    {!Tool_think}). Network {!Tool_fetch}, {!Tool_switch_mode},
    {!Tool_unknown}, and [None] are excluded so [Native_read] cannot bypass
    egress/SSRF or mode-switch boundaries. *)

val merge_tool_kind : prior:Runtime_acp_protocol.tool_kind option -> incoming:Runtime_acp_protocol.tool_kind option -> Runtime_acp_protocol.tool_kind option

type tool_call_wire =
  { tool_call_id : string
  ; title : string option
  ; name : string option
  ; kind : Runtime_acp_protocol.tool_kind option
  ; meta_server_name : string option
  ; meta_tool_name : string option
  ; raw_input : Yojson.Safe.t option
  ; locations : string list
  }

val parse_tool_call_wire : Yojson.Safe.t -> tool_call_wire

val merge_tool_call_wire : prior:tool_call_wire -> incoming:tool_call_wire -> tool_call_wire

val classify_tool_call : driver:Runtime_acp_protocol.driver -> ?managed_schema_root:string * String.t -> ?mcp_server_name:string -> tool_call_wire -> Runtime_acp_protocol.tool_call_identity

val classify_tool_call_json : driver:Runtime_acp_protocol.driver -> ?managed_schema_root:string * String.t -> ?mcp_server_name:string -> Yojson.Safe.t -> Runtime_acp_protocol.tool_call_identity

val is_acp_image_generation_tool_name : string -> bool

val acp_tool_identity_emits_generated_media : Runtime_acp_protocol.tool_call_identity -> bool
