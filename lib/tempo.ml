(** Keeper cadence published to operator surfaces. The execution loop and
    this projection read the same runtime.toml setting, [heartbeat.interval_sec]. *)
type tempo_state = { current_interval_s : float }

let get_tempo () : tempo_state =
  { current_interval_s =
      float_of_int (Env_config_keeper.KeeperKeepalive.interval_sec ()) }
