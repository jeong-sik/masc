val keepalive_interval_sec : unit -> int

val write_heartbeat_snapshot :
  ctx:'a Keeper_types_profile.context ->
  meta_current:Keeper_meta_contract.keeper_meta ->
  now_ts:float ->
  stage_timing:Keeper_keepalive_signal.stage_timing ->
  unit
