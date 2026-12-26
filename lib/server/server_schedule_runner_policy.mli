(** Server-owned policy constants for the schedule runner loop. *)

val interval_sec_live : unit -> float
(** Live production runner cadence in seconds (reflects [runtime.toml] boot
    overrides). *)

val status_json : now:float -> Schedule_runner_status.snapshot -> Yojson.Safe.t
(** [/health]'s [schedule_runner] object. *)
