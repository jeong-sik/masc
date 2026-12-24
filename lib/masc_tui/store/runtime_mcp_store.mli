(** MCP: connected clients, the tool list, and the last call made by hand. *)

open Masc_tui_core
open Masc_tui_protocol

val apply_mcp_clients :
  observed_at:Clock.Mono.t ->
  Wire_mcp_clients.mcp_clients_snapshot ->
  Runtime_state.t ->
  Runtime_state.t

val filtered_mcp_clients : Runtime_state.t -> Wire_mcp_clients.mcp_client_row list

val mcp_client_read_failures : Runtime_state.t -> string list

val apply_mcp_tools_list :
  observed_at:Clock.Mono.t -> Wire_mcp_tools.mcp_tool_schema_entry list -> Runtime_state.t -> Runtime_state.t

val mcp_tool_schema_for :
  name:string -> Runtime_state.t -> Wire_mcp_tools.mcp_tool_schema_entry option

val apply_mcp_call_result :
  observed_at:Clock.Mono.t -> Wire_mcp_tools.mcp_tool_call_result -> Runtime_state.t -> Runtime_state.t

val next_mcp_rpc_id : Runtime_state.t -> Runtime_state.t * int
