(** Env_config_runtime_services — env-var-backed runtime service config
    (inference, rate limit, autonomy, agent selection, timeouts,
    dashboard, model defaults, anti-rationalization).

    Values other than the rate limit cleanup settings are cached at
    module-init from env vars; the cache means a runtime env-var change
    does not propagate without process restart. *)

(** {1 Rate limit cleanup} *)

(** Read when used: the variable, then the workspace's runtime.toml, then the
    runtime.toml of this masc build ({!Shipped_runtime_toml}). [max_entries]
    and [full_entry_max_age_seconds] are file-owned: after the boot load the
    variable is not read for them. *)
module RateLimit : sig
  val cleanup_interval_env : string
  val cleanup_interval_toml_key : string
  val cleanup_interval_seconds : unit -> float
  (** Seconds between the passes that drop stale rate limit buckets. *)

  val entry_max_age_env : string
  val entry_max_age_toml_key : string
  val entry_max_age_seconds : unit -> float
  (** Seconds a bucket may sit unused before a pass drops it. *)

  val max_entries_env : string
  val max_entries_toml_key : string
  val max_entries : unit -> int
  (** Buckets one limiter holds at most. A new key that finds the table full
      first drops the buckets unused for {!full_entry_max_age_seconds}, then
      the bucket unused longest. *)

  val full_entry_max_age_env : string
  val full_entry_max_age_toml_key : string
  val full_entry_max_age_seconds : unit -> float
  (** Seconds a bucket may sit unused before a full table drops it. *)
end

(** {1 Timeouts} *)

module Timeouts : sig
  val maintenance_pulse_interval_env : string
  val maintenance_pulse_interval_toml_key : string

  val maintenance_pulse_interval_sec : unit -> float
  (** [maintenance.pulse_interval_sec], at least [1.0]. Controls the
      orphan-observation and channel-dedup consumers, and bounds
      completion-authority retry delay. *)

  val repo_sync_interval_env : string
  val repo_sync_interval_toml_key : string
  val repo_sync_interval_min_sec : float

  val repo_sync_interval_sec : unit -> float
  (** [maintenance.repo_sync_interval_sec], at least
      [repo_sync_interval_min_sec]: seconds the server waits between two
      passes over the repositories with [auto_sync] on. A pass syncs only the
      repositories whose own [sync_interval] has passed. *)

end

(** {1 Schedule runner} *)

module ScheduleRunner : sig
  val interval_env : string
  val interval_toml_key : string

  val interval_sec_live : unit -> float
  (** [maintenance.schedule_runner_interval_sec] (env:
      [MASC_SCHEDULE_RUNNER_INTERVAL_SEC]). Floor [1.0]. Re-readable so
      boot-time [runtime.toml] overrides reach callers. *)

  val interval_sec : float
  (** Module-init snapshot of {!interval_sec_live}. Poll cadence of the schedule
      runner; a poll granularity, not a wake authority. *)

  val clamp_interval_sec : float -> float
  (** Applies the [1.0] floor to a candidate interval. Exposed for
      in-process floor-contract tests; [interval_sec] is the applied value. *)

end

(** {1 Maintenance} *)

module Maintenance : sig
  val jsonl_retention_days_env : string
  val jsonl_retention_days_toml_key : string

  val jsonl_retention_days : unit -> int
  (** [maintenance.jsonl_retention_days]: days of dated JSONL day files kept
      under [.masc], 1 or more. One window for every prune. *)

  val runtime_manifest_retention_days_env : string
  val runtime_manifest_retention_days_toml_key : string

  val runtime_manifest_retention_days : unit -> Env_config_core.retention
  (** [maintenance.runtime_manifest_retention_days]: days of Keeper runtime
      manifest JSONL trace files kept; [0] retains everything forever. *)

  val terminal_schedule_retention_days_env : string
  val terminal_schedule_retention_days_toml_key : string

  val terminal_schedule_retention_days : unit -> int
  (** [maintenance.terminal_schedule_retention_days]: days a finished schedule
      stays in the ledger after the wake that ended it, floored at 1. *)
end

(** {1 Telemetry} *)

module Telemetry : sig
  val max_bytes_env : string
  val max_bytes_toml_key : string

  val max_bytes : unit -> int
  (** [metrics.telemetry_max_bytes]: byte cap for the date-sharded telemetry
      JSONL store; [<= 0] disables byte-cap pruning. *)
end

(** {1 Operator snapshot cache} *)

module Operator : sig
  val cache_ttl_env : string
  val cache_ttl_toml_key : string

  val cache_ttl_sec : unit -> float
  (** [operator.cache_ttl_sec]: operator snapshot cache TTL. *)

  val cache_stale_grace_factor_env : string
  val cache_stale_grace_factor_toml_key : string

  val cache_stale_grace_factor : unit -> float
  (** [operator.cache_stale_grace_factor], at least 0. Multiplier applied
      to [cache_ttl_sec] to determine how long a stale snapshot is served
      while recomputing in the background. *)

  val cache_background_revalidate_env : string
  val cache_background_revalidate_toml_key : string

  val cache_background_revalidate_live : unit -> bool
  (** [operator.cache_background_revalidate] (env:
      [MASC_OPERATOR_CACHE_BACKGROUND_REVALIDATE]). When [false], stale entries
      block on recompute like the original TTL cache. *)

  val cache_background_revalidate : bool
  (** Module-init snapshot of {!cache_background_revalidate_live}. *)

  val refresh_interval_env : string
  val refresh_interval_toml_key : string
  val refresh_interval_min_sec : float
  val refresh_interval_max_sec : float

  val refresh_interval_sec : unit -> float
  (** [operator.refresh_interval_sec]: failure-only retry cadence for operator
      snapshot and digest loops, clamped to
      [[refresh_interval_min_sec, refresh_interval_max_sec]]. *)

  val keeper_list_cache_ttl_env : string
  val keeper_list_cache_ttl_toml_key : string

  val keeper_list_cache_ttl_sec : unit -> float
  (** [operator.keeper_list_cache_ttl_sec]: TTL in seconds for the Keeper list
      cache, non-negative. *)
end

(** {1 Host pressure} *)

module Host_pressure : sig
  val fd_poll_interval_env : string
  val fd_poll_interval_toml_key : string

  val fd_poll_interval_sec : unit -> float
  (** [host_pressure.fd_poll_interval_sec]: seconds between host fd pressure
      polls, clamped to [0.5, 60]. *)
end
