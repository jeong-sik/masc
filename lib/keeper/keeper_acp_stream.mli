(** Turns the events of an ACP session into the Keeper's stream: text, thinking,
    pictures, tool calls, and the end of the turn.

    {!Keeper_acp_blocks} says what each event shows, and {!Keeper_acp_delivery}
    keeps one order for all of it, although the host's frames and the calls of
    the Keeper's tools arrive on different fibers. *)

val should_fence_tool_call_started :
  ?server_isolation:Runtime_acp_driver.mcp_server_isolation
  -> native_posture:Runtime_native_tools.posture
  -> mcp_server_name:string
  -> allowed_tool_names:string list
  -> Runtime_acp_protocol.tool_call_identity
  -> bool

type stream_projection =
  { on_acp_event : Runtime_acp_protocol.stream_event -> unit
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
        (** [false] when the turn is over or a call of that id is running.
            In an ACP tool fiber reporting receipts, [true] means the stream
            has seen the call and arguments before the tool may commit. *)
  ; on_tool_finished : call_id:string -> unit
  ; finish :
      stop_reason:Agent_core.Types.stop_reason
      -> usage:Agent_core.Types.api_usage option
      -> unit
        (** In a fiber, returns once everything shown has reached the
            listeners. *)
  ; observed_tool_calls : unit -> Yojson.Safe.t
  }

val make_stream_projection :
  driver:Runtime_acp_driver.driver
  -> mcp_server_name:string
  -> server_isolation:Runtime_acp_driver.mcp_server_isolation
  -> keeper_name:string
  -> raw_trace_run:Agent_core.Raw_trace.active_run option
  -> model:string
  -> session_id:string
  -> turn_count:int
  -> official_turn:int
  -> position:Keeper_usage_resolution.cumulative_position
  -> native_posture:Runtime_native_tools.posture
  -> allowed_tool_names:string list
  -> receipts:Keeper_official_client_tool_receipts.t option
  -> observe_own_call:(call_id:string -> unit)
  -> observe_session_work:(call_id:string -> unit)
  -> observe_activity:(unit -> unit)
  -> on_session_meta_updated:(Runtime_acp_protocol.stream_event -> unit)
  -> on_client_event:(Keeper_client_event.t -> unit) option
  -> on_usage_report:(Keeper_client_usage_report.t -> unit) option
  -> on_event:(Agent_core.Types.sse_event -> unit) option
  -> stream_projection
