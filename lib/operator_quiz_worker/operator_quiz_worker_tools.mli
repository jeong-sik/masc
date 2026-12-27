(** The host draws the compose form from [lane_act]'s input schema. *)

val observe : Mcp_protocol.Mcp_types.tool
val act : Mcp_protocol.Mcp_types.tool
val host_requests : Mcp_protocol.Mcp_types.tool
val host_result : Mcp_protocol.Mcp_types.tool

val all : Mcp_protocol.Mcp_types.tool list
