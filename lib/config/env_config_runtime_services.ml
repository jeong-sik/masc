open Env_config_core

(** {1 Rate Limit Cleanup Configuration} *)

(* Read in the order Env_config_runtime.Rate_bucket reads: the variable, the
   workspace's runtime.toml, then the runtime.toml this build carries. The
   table bound and the age a full table drops at are file-owned rows: once the
   boot load declares them, the process environment is not read for them, and
   their names only key the boot override store. *)
module RateLimit = struct
  let cleanup_interval_env = "MASC_RATE_LIMIT_CLEANUP_INTERVAL_SEC"
  let cleanup_interval_toml_key = "transport.rate_limit_cleanup_interval_sec"
  let entry_max_age_env = "MASC_RATE_LIMIT_ENTRY_MAX_AGE_SEC"
  let entry_max_age_toml_key = "transport.rate_limit_entry_max_age_sec"
  let max_entries_env = "MASC_RATE_LIMIT_MAX_ENTRIES"
  let max_entries_toml_key = "transport.rate_limit_max_entries"
  let full_entry_max_age_env = "MASC_RATE_LIMIT_FULL_ENTRY_MAX_AGE_SEC"
  let full_entry_max_age_toml_key = "transport.rate_limit_full_entry_max_age_sec"

  let cleanup_interval_seconds () =
    get_float
      ~default:(Shipped_runtime_toml.float cleanup_interval_toml_key)
      cleanup_interval_env
  ;;

  let entry_max_age_seconds () =
    get_float ~default:(Shipped_runtime_toml.float entry_max_age_toml_key) entry_max_age_env
  ;;

  let max_entries () =
    get_int ~default:(Shipped_runtime_toml.int max_entries_toml_key) max_entries_env
  ;;

  let full_entry_max_age_seconds () =
    get_float
      ~default:(Shipped_runtime_toml.float full_entry_max_age_toml_key)
      full_entry_max_age_env
  ;;
end

(** {1 Agent Autonomy Configuration}
    Primary env vars: MASC_AUTONOMY_*. *)

(** {1 Timeouts & Buffer Sizes} *)

module Timeouts = struct
  let maintenance_pulse_interval_env = "MASC_MAINTENANCE_PULSE_INTERVAL_SEC"
  let maintenance_pulse_interval_toml_key = "maintenance.pulse_interval_sec"

  (** Maintenance Pulse interval (seconds).
      Controls the orphan-observation and channel-dedup consumers, and bounds
      rescheduling delay for unresolved completion-authority obligations.
      Clamped to >= 1.0 to prevent tight-loop when misconfigured.
      @category Runtime
      @ops_class operator *)
  let maintenance_pulse_interval_sec () =
    Float.max 1.0
      (get_float
         ~default:(Shipped_runtime_toml.float maintenance_pulse_interval_toml_key)
         maintenance_pulse_interval_env)

  let repo_sync_interval_env = "MASC_REPO_SYNC_INTERVAL_SEC"
  let repo_sync_interval_toml_key = "maintenance.repo_sync_interval_sec"

  (* A smaller value would turn the sync loop into a busy loop over the
     repository store. The registry row's range repeats it, so the load
     refuses a smaller value before this floor is ever reached. *)
  let repo_sync_interval_min_sec = 1.0

  let repo_sync_interval_sec () =
    Float.max
      repo_sync_interval_min_sec
      (get_float
         ~default:(Shipped_runtime_toml.float repo_sync_interval_toml_key)
         repo_sync_interval_env)
end

(** {1 Maintenance} *)

module Maintenance = struct
  let jsonl_retention_days_env = "MASC_JSONL_RETENTION_DAYS"
  let jsonl_retention_days_toml_key = "maintenance.jsonl_retention_days"

  (** Days of dated JSONL day files kept under [.masc]. The startup prune,
      the periodic prune, the orphan hygiene sweep and the tool metrics
      hydration all read this one reader, so no two of them can delete by
      different windows. *)
  let jsonl_retention_days () =
    get_int
      ~default:(Shipped_runtime_toml.int jsonl_retention_days_toml_key)
      jsonl_retention_days_env

  let runtime_manifest_retention_days_env = "MASC_RUNTIME_MANIFEST_RETENTION_DAYS"
  let runtime_manifest_retention_days_toml_key = "maintenance.runtime_manifest_retention_days"

  let runtime_manifest_retention_days () =
    let default =
      let days = Shipped_runtime_toml.int runtime_manifest_retention_days_toml_key in
      if days > 0 then Prune_after_days days else Retain_forever
    in
    get_retention_days ~default runtime_manifest_retention_days_env

  let terminal_schedule_retention_days_env = "MASC_TERMINAL_SCHEDULE_RETENTION_DAYS"
  let terminal_schedule_retention_days_toml_key = "maintenance.terminal_schedule_retention_days"

  let terminal_schedule_retention_days () =
    max 1
      (get_int
         ~default:(Shipped_runtime_toml.int terminal_schedule_retention_days_toml_key)
         terminal_schedule_retention_days_env)
end

(** {1 Telemetry} *)

module Telemetry = struct
  let max_bytes_env = "MASC_TELEMETRY_MAX_BYTES"
  let max_bytes_toml_key = "metrics.telemetry_max_bytes"

  let max_bytes () =
    get_int ~default:(Shipped_runtime_toml.int max_bytes_toml_key) max_bytes_env
end

(** {1 Schedule Runner Configuration} *)

module ScheduleRunner = struct
  let interval_env = "MASC_SCHEDULE_RUNNER_INTERVAL_SEC"
  let interval_toml_key = "maintenance.schedule_runner_interval_sec"

  (** Schedule runner poll cadence (seconds). The runner wakes on this
      interval to collect due occurrences; it is a poll granularity, not a
      wake authority — due-time evidence decides what fires. Clamped to
      >= 1.0 to prevent tight-loop when misconfigured.
      @category Runtime
      @ops_class operator *)
  let interval_floor_sec = 1.0

  (* Default poll cadence from the shipped runtime.toml when unset or
     non-finite. Single source of truth shared by [interval_sec_live] and the
     non-finite fallback below, so the two never drift. *)
  let default_interval_sec () = Shipped_runtime_toml.float interval_toml_key

  (* Exposed as a pure function so the floor contract is testable in-process:
     [interval_sec] is read once at module load, so a test cannot exercise the
     clamp by setting a sub-floor env var. *)
  let clamp_interval_sec value =
    (* [Float.max] passes nan through and treats +inf as the max, so a
       non-finite env value would reach [Eio.Time.sleep] and stall the
       schedule runner (fiber sleeps forever / on nan; no more occurrences
       fire until process restart). Reject non-finite at the boundary. *)
    if Float.is_finite value then Float.max interval_floor_sec value
    else default_interval_sec ()

  let interval_sec_live () =
    clamp_interval_sec (get_float ~default:(default_interval_sec ()) interval_env)

  let interval_sec = interval_sec_live ()
end

(** {1 Operator Snapshot Cache Configuration} *)

module Operator = struct
  let cache_ttl_env = "MASC_OPERATOR_CACHE_TTL"
  let cache_ttl_toml_key = "operator.cache_ttl_sec"

  (** Operator snapshot cache TTL (seconds). *)
  let cache_ttl_sec () =
    get_float ~default:(Shipped_runtime_toml.float cache_ttl_toml_key) cache_ttl_env

  let cache_stale_grace_factor_env = "MASC_OPERATOR_CACHE_STALE_GRACE_FACTOR"
  let cache_stale_grace_factor_toml_key = "operator.cache_stale_grace_factor"

  (** Stale-while-revalidate grace factor. After the TTL expires, the
      previous snapshot is still served for [ttl * factor] seconds while a
      background fiber recomputes. The shipped 3.0 serves at most 90 s of
      stale snapshot at the shipped TTL.
      @category Timeouts
      @ops_class operator *)
  let cache_stale_grace_factor () =
    Float.max 0.0
      (get_float
         ~default:(Shipped_runtime_toml.float cache_stale_grace_factor_toml_key)
         cache_stale_grace_factor_env)

  let cache_background_revalidate_env = "MASC_OPERATOR_CACHE_BACKGROUND_REVALIDATE"
  let cache_background_revalidate_toml_key = "operator.cache_background_revalidate"

  (** Enable background revalidation when serving stale snapshots.
      Default is in the shipped [config/runtime.toml] under [[operator]].
      Disabling makes stale entries behave like the old blocking TTL cache,
      which is useful for tests or strict-freshness mode. *)
  let cache_background_revalidate_live () =
    get_bool
      ~default:(Shipped_runtime_toml.bool cache_background_revalidate_toml_key)
      cache_background_revalidate_env

  let cache_background_revalidate = cache_background_revalidate_live ()

  let refresh_interval_env = "MASC_OPERATOR_REFRESH_INTERVAL_S"
  let refresh_interval_toml_key = "operator.refresh_interval_sec"
  let refresh_interval_min_sec = 10.0
  let refresh_interval_max_sec = 600.0

  let refresh_interval_sec () =
    get_float_clamped
      ~default:(Shipped_runtime_toml.float refresh_interval_toml_key)
      ~min_v:refresh_interval_min_sec
      ~max_v:refresh_interval_max_sec
      refresh_interval_env

  let keeper_list_cache_ttl_env = "MASC_KEEPER_LIST_CACHE_TTL_S"
  let keeper_list_cache_ttl_toml_key = "operator.keeper_list_cache_ttl_sec"

  let keeper_list_cache_ttl_sec () =
    get_float_nonneg
      ~default:(Shipped_runtime_toml.float keeper_list_cache_ttl_toml_key)
      keeper_list_cache_ttl_env
end

(** {1 Host pressure} *)

module Host_pressure = struct
  let fd_poll_interval_env = "MASC_HOST_FD_PRESSURE_POLL_INTERVAL_SEC"
  let fd_poll_interval_toml_key = "host_pressure.fd_poll_interval_sec"

  (* Not in Env_config_core with the other host pressure names: its default
     comes from Shipped_runtime_toml, which raises Env_config_core's
     Config_error and so sits above it. *)
  let fd_poll_interval_sec () =
    get_float
      ~default:(Shipped_runtime_toml.float fd_poll_interval_toml_key)
      fd_poll_interval_env
    |> Float.max 0.5
    |> Float.min 60.0
end
