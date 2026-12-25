(** Which tool a host's call names: merges its partial updates and tells MASC's MCP tools from the host's own. *)

val is_read_only_tool_kind : Runtime_acp_protocol.tool_kind option -> bool
(** True for read-only local ACP tool kinds ({!Runtime_acp_protocol.Tool_read}, {!Runtime_acp_protocol.Tool_search},
    {!Runtime_acp_protocol.Tool_think}). Network {!Runtime_acp_protocol.Tool_fetch}, {!Runtime_acp_protocol.Tool_switch_mode},
    {!Runtime_acp_protocol.Tool_unknown}, and [None] are excluded so [Native_read] cannot bypass
    egress/SSRF or mode-switch boundaries. *)

val merge_tool_kind :
  prior:Runtime_acp_protocol.tool_kind option ->
  incoming:Runtime_acp_protocol.tool_kind option -> Runtime_acp_protocol.tool_kind option

type checkpoint =
  | Compaction_checkpoint
  | Other_checkpoint of string
[@@deriving eq]

type tool_call_wire =
  { tool_call_id : string
  ; title : string option
  ; name : string option
  ; kind : Runtime_acp_protocol.tool_kind option
  ; meta_server_name : string option
  ; meta_tool_name : string option
  ; checkpoint : checkpoint option
  ; raw_input : Yojson.Safe.t option
  ; locations : string list
  }

val parse_tool_call_wire : Yojson.Safe.t -> tool_call_wire

val merge_tool_call_wire : prior:tool_call_wire -> incoming:tool_call_wire -> tool_call_wire

val read_path_within : read_roots:string list -> string -> bool
(** Whether a host may read this path: absolute, resolvable, and inside one of
    [read_roots] once links and [..] are resolved. *)

val classify_tool_call :
  driver:Runtime_acp_driver.driver -> ?managed_schema_root:string * string ->
  ?saved_results_root:string -> ?mcp_server_name:string -> tool_call_wire -> Runtime_acp_protocol.tool_call_identity

val classify_tool_call_json :
  driver:Runtime_acp_driver.driver -> ?managed_schema_root:string * string ->
  ?saved_results_root:string -> ?mcp_server_name:string -> Yojson.Safe.t -> Runtime_acp_protocol.tool_call_identity

val is_acp_image_generation_tool_name : string -> bool

val acp_tool_identity_emits_generated_media : Runtime_acp_protocol.tool_call_identity -> bool
