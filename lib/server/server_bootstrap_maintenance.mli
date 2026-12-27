val host_maintenance_loops : multi_account:bool -> [ `Keeper_build | `Volume_reclaim | `Sandbox_gc_report ] list
(** A3-2b: the loops that start under each account shape. [Keeper_build] is
    single-account only; the other two are workspace/process scoped. *)

val fork_logged_fiber :
  sw:Eio.Switch.t -> on_error:(exn -> unit) -> (unit -> unit) -> unit
val log_server_fiber_crash : string -> exn -> unit

val wake_enqueue_counts_of_dispatches :
  Schedule_runner.dispatch_result list -> Schedule_runner_status.wake_enqueue_counts
(** Derive keeper-wake delivery counts from typed production consumer receipts. *)

type schedule_runner_state
(** Immutable state owned by one production runner loop. Before the first
    successful startup recovery no normal tick or dispatch is admitted. Active
    state retains the last held set and exact pending settlement intents. *)

val initial_schedule_runner_state : schedule_runner_state

val run_schedule_runner_tick :
  clock:(unit -> float) ->
  Workspace.config ->
  state:schedule_runner_state ->
  schedule_runner_state
(** One cadence of the schedule runner loop. Retry failed startup recovery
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

val run_periodic_task_gc : Workspace.config -> days:int -> unit
(** One archive-first task-only GC pass (audit 2026-10-07 F-06 / D6-11),
    run by the maintenance loop: first due at startup, then every
    24h of uptime, independent of the JSONL-prune outcome. Terminal tasks
    older than [days] move to [tasks-archive.json]; non-terminal tasks are
    never archived, and old workspace messages are never touched. Failures are logged here and never propagate to the cleanup
    loop. *)

val prune_webhook_inbox : Workspace.config -> unit
(** One pass over the webhook inbox, run by the maintenance loop at startup and
    then every 24h of uptime. Removes the webhooks that
    {!Lane_webhook_ingress_store.prune_settled} may after
    [maintenance.webhook_retention_days], without the ones
    {!Patchbay_keeper_delivery.unread_webhooks} finds. Failures are logged
    here. *)

val recover_keeper_msg_requests_on_startup :
  base_path:string -> Keeper_msg_async.recovery_report
(** Tells the Keepers how the background runs of an earlier server process
    ended ({!Keeper_execute_background.recover}). Called synchronously before
    background server work starts. *)

val recover_keeper_config_journal_on_startup :
  base_path:string -> Keeper_config_journal.report
(** Converge an interrupted keeper manifest + runtime assignment composite
    write (#31180) to its pre-request state and clear the journal. Called
    synchronously before background server work starts. *)

(** What a boot gives a config root it has just made. *)
type fresh_config_root =
  | Seeded
      (** The whole seed of a single-user workspace, with no Keeper definition
          ({!Server_runtime_config_root_bootstrap.bootstrap_initial_config_root}). *)
  | Refilled
      (** What a root that was there gets: the scaffold, the missing prompts
          and the runtime.toml this build embeds, and no Keeper definition
          ({!Server_runtime_config_root_bootstrap.bootstrap_base_path_config_root}).
          The boot of a multi-account installation asks for this. The Keepers
          of such an installation are the ones its authorization log names,
          so its boot makes no definition of its own. [masc auth bootstrap]
          leaves a root that boots the same way: one with runtime.toml
          alone. *)

val with_initial_configuration :
  base_path:string
  -> fresh_root:fresh_config_root
  -> (runtime_config_path:string -> 'a)
  -> ('a, string) result
(** Hold the existing configuration lock from the first bootstrap read through
    publication of the initial owner inventory. Recheck journal admission under
    that lock: early recovery's [No_journal] is not a later read permit. The
    callback's own missing/invalid-model result is preserved as its value.

    A config root that is not there is made, and filled as [fresh_root]
    says. *)

val start_background_maintenance :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  net:Eio_context.eio_net ->
  env:Eio_unix.Stdenv.base ->
  Mcp_server.server_state -> string * string

module Otel_for_testing : sig
  val start_exporter_background : sw:Eio.Switch.t -> (unit -> unit) -> unit
  (** Fork [setup] under [sw] and return without waiting for it. *)
end
