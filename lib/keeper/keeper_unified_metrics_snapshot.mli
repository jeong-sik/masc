(** Metrics snapshot append helper for unified keeper cycles. *)

val append_metrics_snapshot :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  observation:Keeper_world_observation.world_observation ->
  keeper_turn_id:int ->
  result:Keeper_agent_run.run_result ->
  latency_ms:int ->
  usage_resolution:Keeper_usage_resolution.t ->
  prompt_capture_id:Agent_core_sha256.t option ->
  ?cache_window:Keeper_prompt_cache_window.t ->
  turn_cost:float ->
  channel:Keeper_world_observation.keeper_cycle_channel ->
  checkpoint_bytes:int option ->
  message_count:int option ->
  unit ->
  unit
