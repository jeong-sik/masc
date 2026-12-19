(** The worker's four tools, with the schemas and annotations the 0.6.x
    Python worker declared, in its order: [lane_observe], [lane_act],
    [lane_host_requests] and [lane_host_result]. The observe description
    leaves out the lesson an installation could follow, which this worker
    does not. *)

val observe : Mcp_protocol.Mcp_types.tool
val act : Mcp_protocol.Mcp_types.tool
val host_requests : Mcp_protocol.Mcp_types.tool
val host_result : Mcp_protocol.Mcp_types.tool

val all : Mcp_protocol.Mcp_types.tool list
