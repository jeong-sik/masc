(** Keeper supervisor runtime configuration. *)

open Env_config_core

let sweep_interval_env = "MASC_KEEPER_SUPERVISOR_SWEEP_SEC"
let sweep_interval_toml_key = "supervisor.sweep_sec"
let sweep_interval_min_sec = 10.0
let sweep_interval_max_sec = 120.0

(** Interval between supervisor sweep runs (seconds). The default is in the
    runtime.toml this build carries, under [[supervisor]].
    @category Timeouts @ops_class operator *)
let sweep_interval_sec () =
  let value =
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float sweep_interval_toml_key)
      sweep_interval_env
  in
  Float.max sweep_interval_min_sec (Float.min sweep_interval_max_sec value)
