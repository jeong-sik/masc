(** The branches of [Update_http.apply_http_reply] for what the Runtime screen
    reads: accounts, costs, metrics, internal job runs, tools, skills and MCP.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val runtime_accounts :
  now:Clock.Mono.t ->
  (Wire_account_usage.provider_usage_windows, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_costs :
  now:Clock.Mono.t ->
  (Wire_keeper_costs.keeper_costs_window, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val efficiency :
  now:Clock.Mono.t ->
  (Wire_keeper_efficiency.efficiency_month, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val models_metrics :
  now:Clock.Mono.t ->
  (Wire_model_metrics.models_metrics_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val runtime_metrics :
  now:Clock.Mono.t ->
  (Wire_runtime_metrics.runtime_metrics_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val runtime_resolved :
  now:Clock.Mono.t ->
  (Wire_runtime_resolved.runtime_resolved_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val reliability_scorecard :
  now:Clock.Mono.t ->
  (Wire_reliability_scorecard.scorecard, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val exact_lane_runs :
  now:Clock.Mono.t ->
  (Wire_lane_runs.exact_lane_run list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val patchbay_runs :
  now:Clock.Mono.t ->
  (Wire_patchbay_runs.snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val tool_series :
  now:Clock.Mono.t ->
  query:Tool_usage.request ->
  started_at:Clock.Mono.t ->
  (Wire_tool_series.summary, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val tools_dashboard :
  now:Clock.Mono.t ->
  keeper:string option ->
  started_at:Clock.Mono.t ->
  (Wire_tool_catalog.tools_dashboard_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val skills :
  now:Clock.Mono.t ->
  (Wire_skills.skills_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val mcp_clients :
  now:Clock.Mono.t ->
  (Wire_mcp_clients.mcp_clients_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val gate_tool_events :
  now:Clock.Mono.t ->
  (Wire_gate.gate_tool_events_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val tool_quality :
  now:Clock.Mono.t ->
  (Wire_tool_quality.tool_quality_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val mcp_tools_list :
  now:Clock.Mono.t ->
  (Wire_mcp_tools.mcp_tool_schema_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val mcp_tools_call :
  now:Clock.Mono.t ->
  rpc_id:int ->
  tool_name:string ->
  (Wire_mcp_tools.mcp_tool_call_result, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val exact_lane_run_detail :
  now:Clock.Mono.t ->
  run_id:string ->
  (Wire_lane_runs.exact_lane_run_detail, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
