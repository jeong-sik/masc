(* The heartbeat's chores clock (RFC
   a-keeper-takes-every-waiting-message-in-one-turn 4.1-3). The chores used
   to run at the head of each heartbeat cycle, so a cycle that waited for its
   autonomous turn also held back presence, the snapshot and Gate
   reconciliation for as long as the slot was busy. They now run on their own
   fiber and interval. *)

open Keeper_meta_contract
open Keeper_types_profile

let record_presence_failure_reason
      (registry_entry : Keeper_registry.registry_entry)
      consecutive_failures
  =
  Keeper_registry.update_entry_exact registry_entry (fun latest ->
    { latest with
      last_failure_reason =
        Some (Keeper_registry.Heartbeat_consecutive_failures consecutive_failures)
    ; last_failure_at = Some (Time_compat.now ())
    })
  |> Keeper_registry.exact_update_succeeded registry_entry ~site:"heartbeat_failure_reason"
  |> (ignore : bool -> unit)
;;

(* Gate reconciliation ran only in a cycle that lifecycle admission let
   through, before that cycle asked for its turn; a paused Keeper keeps its
   continuations as they are. *)
let reconcile_gates ~(ctx : _ context) ~(meta : keeper_meta) =
  match
    Keeper_lifecycle_admission.admit_autonomous
      (Keeper_lifecycle_admission.state
         ~paused:meta.paused
         ~latched_reason:meta.latched_reason)
  with
  | Keeper_lifecycle_admission.Autonomous_denied _ -> ()
  | Keeper_lifecycle_admission.Autonomous_admitted ->
    (match Keeper_direct_gate_continuation.reconcile ~config:ctx.config ~meta with
     | Ok () -> ()
     | Error detail -> Log.Keeper.warn "Gate continuation reconciliation: %s" detail)
;;

let tick
      ~(ctx : _ context)
      ~(registry_entry : Keeper_registry.registry_entry)
      ~(meta : unit -> keeper_meta)
      ~(consecutive_failures : int ref)
      ~(last_snapshot_ts : float ref)
      ~(stage_timing : Keeper_keepalive_signal.stage_timing)
  =
  let presence_started = Time_compat.now () in
  let meta_current =
    Keeper_heartbeat_loop_presence.sync_keeper_presence
      ~ctx
      ~registry_entry
      ~meta_current:(meta ())
      ~consecutive_failures
  in
  if !consecutive_failures > 0
  then record_presence_failure_reason registry_entry !consecutive_failures;
  let presence_finished = Time_compat.now () in
  Keeper_heartbeat_loop_snapshot_timing.maybe_write_heartbeat_snapshot
    ~ctx
    ~meta_current
    ~now_ts:presence_finished
    ~last_snapshot_ts
    ~snapshot_interval_sec:(Runtime_params.get Runtime_settings.keeper_snapshot_sec)
    ~stage_timing;
  let snapshot_finished = Time_compat.now () in
  Keeper_keepalive_signal.(
    record_stage stage_timing.presence ~started:presence_started ~finished:presence_finished;
    record_stage stage_timing.snapshot ~started:presence_finished ~finished:snapshot_finished);
  reconcile_gates ~ctx ~meta:meta_current
;;

let alongside ~clock ~interval_sec ~stop ~chores requester =
  let rec chores_clock () =
    if Atomic.get stop
    then
      (* The requester sees [stop] at its next cycle and returns, which
         cancels this fiber; no round starts after the lane was told to
         stop. *)
      Eio.Fiber.await_cancel ()
    else (
      chores ();
      Eio.Time.sleep clock (interval_sec ());
      chores_clock ())
  in
  Eio.Switch.run ~name:"keeper heartbeat" (fun sw ->
    Eio.Fiber.fork_daemon ~sw chores_clock;
    requester ())
;;
