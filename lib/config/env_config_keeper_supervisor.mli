(** Keeper supervisor runtime configuration. *)

val sweep_interval_env : string
val sweep_interval_toml_key : string
val sweep_interval_min_sec : float
val sweep_interval_max_sec : float
val sweep_interval_sec : unit -> float
(** Finite interval within the same bounds as TOML and Runtime_params. The
    default is in the runtime.toml this build carries
    ({!Shipped_runtime_toml}). *)
