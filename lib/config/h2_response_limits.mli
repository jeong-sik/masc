(** Restart-scoped listener resource settings. The server reads them from
    runtime.toml once at boot. A key the workspace's runtime.toml does not hold
    is read from the runtime.toml of this masc build
    ({!Shipped_runtime_toml}); a build whose file lacks it raises
    {!Env_config_core.Config_error}. *)

val max_concurrent_streams_toml_key : string
val max_pending_bytes_toml_key : string
val initial_window_size_toml_key : string
(** The [transport] keys the three settings are read from. *)

val max_settings_value : int
(** The largest value a stream limit or window setting carries. *)

val max_concurrent_streams : unit -> int
val max_pending_bytes : unit -> int

val initial_window_size : unit -> int
(** The flow-control window each H2 stream starts with, in octets. *)
