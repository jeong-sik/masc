(** Host_fd_pressure_poller — bridges out-of-process host FD pressure
    signal into [Keeper_fd_pressure.engage_external].

    The companion [scripts/monitor-system-health.sh] daemon atomically
    writes [<base_path>/.masc/masc-host-pressure.state] (JSON one-line) on
    WARN/CRIT thresholds against [kern.maxfiles]; file absence means OK.

    This module starts a single Eio fiber that reads the state file
    every 1s. On parse success + advancing [ts] it invokes
    [Keeper_fd_pressure.engage_external] with the matching level.

    Concurrency: idempotent. [Keeper_fd_pressure.engage_external] absorbs exact
    duplicate [(level, ts)] reads, so an unchanged state file contributes one
    observation rather than one observation per poll tick.

    Failure modes: a missing file is normal absence. Malformed JSON, partial
    writes, and non-ENOENT read errors emit a throttled WARN log. *)

val state_file_path : base_path:string -> string
(** The state file the poller reads: [<base_path>/.masc/masc-host-pressure.state]. *)

module For_testing : sig
  val parse_state_timestamp : string -> float option
end

val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> base_path:string -> unit
(** [start ~sw ~clock ~base_path] forks the poller fiber under [sw]. Wired from
    [Server_bootstrap_loops.start_background_maintenance]. Cancelled
    when [sw] terminates. *)

val state_filename : string
(** The default state file below [<base>/.masc]. *)
