(** Mcp_tool_runtime_comm — communication tool handlers.

    Handles: masc_broadcast, masc_messages.

    Handlers now accept [~tool_name ~start_time]
    and return structured [Tool_result.result] instead of [(bool * string)].

    @since 0.1.0 *)

type context = Mcp_tool_runtime_types.context

(** {1 Handlers} *)

val handle_broadcast : tool_name:string -> start_time:Tool_timing.started ->
  sender_origin:Masc_domain.broadcast_sender_origin -> context -> Tool_result.result option
val handle_messages : tool_name:string -> start_time:Tool_timing.started -> context -> Tool_result.result option
