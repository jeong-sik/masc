(** Turns the events of an ACP session into the Keeper's stream: text, thinking, tool calls, and the end of the turn. *)

val should_fence_tool_call_started : ?server_isolation:Runtime_acp_driver.mcp_server_isolation -> native_posture:Runtime_native_tools.posture -> mcp_server_name:string -> allowed_tool_names:string list -> Runtime_acp_protocol.tool_call_identity -> bool

type stream_projection =
  { on_acp_event : Runtime_acp_protocol.stream_event -> unit
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  ; finish :
      stop_reason:Agent_core.Types.stop_reason
      -> usage:Agent_core.Types.api_usage option
      -> unit
  ; observed_tool_calls : unit -> Yojson.Safe.t
  }

val make_stream_projection : driver:Runtime_acp_driver.driver -> mcp_server_name:string -> server_isolation:Runtime_acp_driver.mcp_server_isolation -> keeper_name:string -> raw_trace_run:Agent_core.Raw_trace.active_run option -> model:string -> session_id:string -> turn_count:int -> official_turn:int -> position:Keeper_usage_resolution.cumulative_position -> native_posture:Runtime_native_tools.posture -> allowed_tool_names:string list -> receipts:Keeper_official_client_tool_receipts.t option -> observe_own_call:(call_id:string -> 'a) -> observe_session_work:(call_id:string -> 'a) -> observe_activity:(unit -> 'a) -> on_session_meta_updated:(Runtime_acp_protocol.stream_event -> unit) -> on_native_action:(official_turn:int -> identity:Runtime_native_tools.action_identity -> tool_name:string -> unit) option -> on_native_tool_completion:(block_index:int -> tool_call_id:string option -> Runtime_native_tools.completion -> unit) option -> on_usage_report:(Keeper_client_usage_report.t -> unit) option -> on_event:(Agent_core.Types.sse_event -> unit) option -> stream_projection
