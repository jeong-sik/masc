(** Server-owned policy constants for the schedule runner loop. *)

val interval_sec_live : unit -> float
(** Live production runner cadence in seconds (reflects [runtime.toml] boot
    overrides). *)

val stale_after_sec_live : unit -> float
(** Live liveness warning threshold in seconds. This only affects
    health/dashboard projection; it never changes scheduling behavior. *)

val status :
  now:float -> Schedule_runner_status.snapshot -> Schedule_contract_values.runner_status
(** The runner's status word with this module's threshold: the word the
    schedule list reports as [schedule_runner.status]. *)

val status_json : now:float -> Schedule_runner_status.snapshot -> Yojson.Safe.t
(** [/health]'s [schedule_runner] object, whose [status] is {!status}. The two
    are computed with one threshold, so for the same snapshot and [now] they
    say the same word. *)
