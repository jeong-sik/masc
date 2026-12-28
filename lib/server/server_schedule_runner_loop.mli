(** The loop that dispatches the schedules that are due. The schedule tools and
    the approval route only write the ledger. *)

val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> config:Workspace.config -> unit
(** One {!run_tick} every {!Server_schedule_runner_policy.interval_sec_live}. *)

val wake_enqueue_counts_of_dispatches :
  Schedule_runner.dispatch_result list -> Schedule_runner_status.wake_enqueue_counts
(** Derive keeper-wake delivery counts from typed production consumer receipts. *)

type state
(** Immutable state owned by one loop. Before the first
    successful startup recovery no normal tick or dispatch is admitted. Active
    state retains the last held set and exact pending settlement intents. *)

val initial_state : state

val run_tick : clock:(unit -> float) -> Workspace.config -> state:state -> state
(** One cadence of the loop. Retry failed startup recovery
    before any normal tick; after its first success never recover active
    Running occurrences again, including after a normal tick error or crash.
    Record its start, run it with the production consumer, record its outcome
    (success, error or crash), then announce the schedules if it changed the
    holds the schedule list reports. The returned immutable state preserves the
    held set on failure and settlement progress from both success and error
    returns.
    Progress is captured before clock, telemetry, owner-resume and
    announcement effects: failures in those effects cannot discard new
    settlement intents. Pending intents
    retry only their original store verdict, never consumer delivery. Startup
    recovery failures use the same error/crash status.
    Cancellation propagates. *)
