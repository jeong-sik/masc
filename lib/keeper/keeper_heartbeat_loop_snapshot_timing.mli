(** Heartbeat snapshot persistence. *)

val maybe_write_heartbeat_snapshot :
  ctx:'a Keeper_types_profile.context ->
  meta_current:Keeper_meta_contract.keeper_meta ->
  now_ts:float ->
  last_snapshot_ts:float ref ->
  snapshot_interval_sec:int ->
  stage_timing:Keeper_keepalive_signal.stage_timing ->
  unit
(** Write the heartbeat snapshot when the snapshot interval has elapsed. *)
