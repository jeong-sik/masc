(** Keeper_keepalive — keeper heartbeat fiber and board-reactive wakeup.

    Per-keeper lifecycle (start, stop, wakeup) is managed through
    [Keeper_registry] (SSOT).  This module provides the heartbeat loop
    body and board-reactive wakeup filtering.

    [MASC_KEEPER_*] env vars read here (compatibility counters) can also be set in
    [<resolved config root>/runtime.toml].
    See {!Keeper_runtime_config} and [docs/ENV-CONTRACT.md].

    Structure (facade decomposition):
    - [Keeper_keepalive_signal] — FSM guard identity
                                   helpers, interruptible sleep, wakeup
                                   dispatch, board-reactive wakeup,
                                   stage_timing type, event dispatch
    - [Keeper_heartbeat_snapshot] — heartbeat snapshot write, event
                                     dispatch, stage timing metrics
    - [Keeper_heartbeat_loop]  — [run_keepalive_unified_turn], smart
                                   heartbeat, [run_heartbeat_loop]
    This facade [include]s all three and adds: event bus delegation,
    identity repair, directive processing, and keeper lifecycle
    start/stop. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile
open Keeper_memory_recall
include Keeper_keepalive_signal
include Keeper_heartbeat_snapshot
include Keeper_heartbeat_loop

module StringMap = Set_util.StringMap

(* AGENT_CORE Event_bus — delegated to Event_bus_slots to avoid dependency cycles. *)
let set_bus bus = Event_bus_slots.set_keeper bus
(* ── Directive processing ── *)

let with_keeper_entry_by_identity ~base_path ~identity ~on_missing f =
  match Keeper_registry.get ~base_path identity with
  | Some entry -> f entry
  | None -> on_missing ()
;;

let apply_owner_meta (entry : Keeper_registry.registry_entry) command =
  match
    Keeper_owner_registry.apply_meta_for_base_path
      ~base_path:(Keeper_registry.Registry_base_path.of_entry entry)
      ~keeper_name:entry.name
      command
  with
  | Ok (Some meta) -> Ok meta
  | Ok None -> Error "Keeper metadata disappeared during directive commit"
  | Error error -> Error (Keeper_owner_registry.command_error_to_string error)
;;

(* Unknown-keeper directives can repeat while boot/crash truth is still
   elsewhere. Keep WARN output low-cardinality; the caller-side
   [DirectiveFailures] counter still records every miss. *)
let not_in_registry_warn_cooldown_s = Masc_time_constants.minute
let not_in_registry_warn_max_entries = 256

type not_in_registry_warn_decision =
  | Warn_unknown_keeper
  | Debug_throttled_unknown_keeper

let not_in_registry_warn_due ?(cooldown_s = not_in_registry_warn_cooldown_s) ~previous ~now () =
  match previous with
  | None -> true
  | Some prev -> now < prev || now -. prev >= cooldown_s
;;

let not_in_registry_warn_prune ?(max_entries = not_in_registry_warn_max_entries)
      ~now last_warns =
  let cutoff = now -. not_in_registry_warn_cooldown_s in
  let recent =
    StringMap.filter (fun _ warned_at -> warned_at >= cutoff || warned_at > now) last_warns
  in
  if StringMap.cardinal recent <= max_entries
  then recent
  else
    let rec take n = function
      | _ when n <= 0 -> []
      | [] -> []
      | x :: xs -> x :: take (n - 1) xs
    in
    let newest =
      recent
      |> StringMap.bindings
      |> List.sort (fun (name_a, ts_a) (name_b, ts_b) ->
      let ts_cmp = Float.compare ts_b ts_a in
      if ts_cmp <> 0 then ts_cmp else String.compare name_a name_b)
      |> take max_entries
    in
    List.fold_left
      (fun acc (name, warned_at) -> StringMap.add name warned_at acc)
      StringMap.empty newest
;;

let not_in_registry_warn_state_step ?max_entries ~agent_name ~now last_warns =
  let last_warns = not_in_registry_warn_prune ?max_entries ~now last_warns in
  let previous = StringMap.find_opt agent_name last_warns in
  let decision, updated =
  if not_in_registry_warn_due ~previous ~now ()
    then Warn_unknown_keeper, StringMap.add agent_name now last_warns
    else Debug_throttled_unknown_keeper, last_warns
  in
  decision, not_in_registry_warn_prune ?max_entries ~now updated
;;

let not_in_registry_last_warn : float StringMap.t Atomic.t =
  Atomic.make StringMap.empty
;;

let not_in_registry_warn_decision ~agent_name ~now =
  let rec loop () =
    let current = Atomic.get not_in_registry_last_warn in
    let decision, updated = not_in_registry_warn_state_step ~agent_name ~now current in
    if updated == current || Atomic.compare_and_set not_in_registry_last_warn current updated
    then decision
    else loop ()
  in
  loop ()
;;

let log_directive_agent_not_in_registry ~agent_name ~action =
  let known_keeper () =
    Option.is_some
      (Keeper_tool_shared_runtime.find_registry_meta
         ~keeper_name:agent_name
         ~source_layer:"directive")
  in
  if known_keeper ()
  then
    Log.Keeper.emit
      Log.Debug
      ~category:Log.Directive
      ~details:
        (`Assoc
          [ "agent_name", `String agent_name
          ; "action", `String action
          ; "reason", `String "not_yet_registered"
          ])
      (Printf.sprintf "directive %s: agent %s not yet registered" action agent_name)
  else (
    match not_in_registry_warn_decision ~agent_name ~now:(Time_compat.now ()) with
    | Warn_unknown_keeper ->
      Log.Keeper.emit
        Log.Warn
        ~category:Log.Directive
        ~details:(`Assoc [ "agent_name", `String agent_name; "action", `String action ])
        (Printf.sprintf "directive %s: agent %s not in registry" action agent_name)
    | Debug_throttled_unknown_keeper ->
      Log.Keeper.emit
        Log.Debug
        ~category:Log.Directive
        ~details:
          (`Assoc
            [ "agent_name", `String agent_name
            ; "action", `String action
            ; "reason", `String "not_in_registry_throttled"
            ])
        (Printf.sprintf "directive %s: agent %s not in registry (throttled)" action agent_name)
  )
;;

(* What a committed pause or resume does to a Keeper's lane. *)
let show_paused_state (entry : Keeper_registry.registry_entry) ~paused =
  Keeper_registry.dispatch_event_exact_unit entry
    (if paused
     then Keeper_state_machine.Operator_pause
     else Keeper_state_machine.Operator_resume);
  if not paused
  then (
    Keeper_wake_flag.set entry.fiber_wakeup true;
    (* Cycle 43: [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v]
       [Hb_wakeup_signal] post-condition routed through
       [Keeper_fsm_guard_runtime.wrap_unit ~stage:"guard"]. *)
    post_wakeup_signal ~wakeup:entry.fiber_wakeup;
    Keeper_board_attention_worker_wake.request_after_resume_for_base_path
      ~base_path:(Keeper_registry.Registry_base_path.of_entry entry)
      ~keeper_name:entry.name)
;;

let set_keeper_paused_state ~base_path ~agent_name paused =
  with_keeper_entry_by_identity ~base_path
    ~identity:agent_name
    ~on_missing:(fun () ->
      let action = if paused then "pause" else "resume" in
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string DirectiveFailures)
        ~labels:[ "keeper", agent_name; "site", "pause_resume_not_in_registry" ]
        ();
      log_directive_agent_not_in_registry ~agent_name ~action)
    (fun entry ->
       (* The reducer's [Pause] overwrites [latched_reason] unconditionally, and
          the only reason available here is a synthesized [Operator_paused].
          Applying it to a lane that already carries a classified latch would
          relabel a terminal failure as an operator pause, and the real reason
          would be lost. Skip the durable owner command, but still reconcile a
          stale registry phase with the existing pause bit (#28397).

          A paused lane with no latched reason is left alone by this guard: the
          contract calls that a fail-closed unclassified state, and deciding what
          it should become is a separate question from not clobbering a reason
          that exists. *)
       if paused && entry.meta.paused && Option.is_some entry.meta.latched_reason
       then (
         Log.Keeper.debug
           "directive pause: %s already latched, leaving its reason intact"
           entry.name;
         if
           Keeper_state_machine.can_transition
             ~from_phase:entry.phase
             ~to_phase:Keeper_state_machine.Paused
         then
           Keeper_registry.dispatch_event_exact_unit entry
             Keeper_state_machine.Operator_pause)
       else (
         let previous_failure_reason = entry.last_failure_reason in
         let command =
           if paused
           then
             Keeper_owner_reducer.Pause
               { reason =
                   Keeper_latched_reason.Operator_paused
                     { operator_actor =
                         Keeper_latched_reason.operator_actor_directive
                     }
               ; updated_at = now_iso ()
               }
           else Keeper_owner_reducer.Resume { updated_at = now_iso () }
         in
         match apply_owner_meta entry command with
         | Error err ->
           ignore
             (Keeper_registry.set_failure_reason_exact entry
                ~site:"directive_pause_resume_persist" previous_failure_reason : bool);
           Otel_metric_store.inc_counter
             Keeper_metrics.(to_string DirectiveFailures)
             ~labels:
               [ "keeper", entry.name; "site", "pause_resume_persist" ]
             ();
           Log.Keeper.error
             "directive %s: meta persist failed for %s: %s"
             (if paused then "pause" else "resume")
             entry.name
             err
         | Ok _committed_meta -> show_paused_state entry ~paused))
;;

let wakeup_keeper_by_agent_name ~base_path ~agent_name =
  with_keeper_entry_by_identity ~base_path
    ~identity:agent_name
    ~on_missing:(fun () ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string DirectiveFailures)
        ~labels:[ "keeper", agent_name; "site", "wakeup_not_in_registry" ]
        ();
      log_directive_agent_not_in_registry ~agent_name ~action:"wakeup")
    (fun entry -> wake_registered_keeper entry)
;;

(** Apply one typed runtime directive. Parsing belongs to the transport
    boundary; this domain path cannot receive an unknown command. *)
let process_directive ~base_path ~agent_name directive =
  match directive with
  | Keeper_directive.Pause ->
    Log.Keeper.emit
      Log.Info
      ~category:Log.Directive
      ~details:(`Assoc [ "agent_name", `String agent_name; "action", `String "pause" ])
      (Printf.sprintf "directive: pausing keeper %s" agent_name);
    set_keeper_paused_state ~base_path ~agent_name true
  | Keeper_directive.Wakeup ->
    (* Wakeup is only a scheduling signal. It must never clear an operator
       pause: paused-work disposition belongs to the receipt-first
       [Resume_owner] transaction. Lifecycle admission keeps a paused lane
       parked until that transaction commits. *)
    Log.Keeper.emit
      Log.Debug
      ~category:Log.Directive
      ~details:(`Assoc [ "agent_name", `String agent_name; "action", `String "wakeup" ])
      (Printf.sprintf "directive: waking up %s" agent_name);
    wakeup_keeper_by_agent_name ~base_path ~agent_name
;;

(* Ambient Board judgment is a sibling worker on the Keeper lifecycle switch:
   it drains durable candidates as singleton exact flows, and cancellation
   joins it with the lane. It belongs to the lane, not to one launch path --
   forking it from a single place is what keeps that true. A lane started by
   [start_keepalive] recovery used to get no worker at all, so its Board
   candidates were recorded and never judged, with no failure anywhere to
   read.

   Tool, persistence and resource failures are
   observations and never produce an implicit lifecycle transition. A worker
   fatal therefore stops the worker and is recorded; the lane continues. *)
let fork_board_attention_worker
      ~(sw : Eio.Switch.t)
      ~(ctx : _ context)
      ~(keeper_name : string)
      ~(stop : unit Eio.Promise.t)
  : unit
  =
  Eio.Fiber.fork ~sw (fun () ->
    (* Both arms are real endings, and the worker's is the one that says why.
       A worker that failed as the lane stopped is still a worker that failed:
       [Eio.Fiber.first] kept whichever wake-up was queued first, so a fatal
       that landed in the same scheduler pass as the stop went unlogged and
       the lane's only record of it was gone.
       The worker switch lives inside [Watched_work.run] so cancelling on [stop]
       also cancels all sleeping rearm timers instead of stranding them on [sw]. *)
    match
      Watched_work.run
        (fun () ->
           Eio.Switch.run ~name:("keeper " ^ keeper_name ^ " board-attention")
           @@ fun worker_sw ->
           `Worker
             (Keeper_board_attention_worker.run
                ~sw:worker_sw
                ~clock:ctx.clock
                ~net:ctx.net
                ~base_path:ctx.config.base_path
                ~keeper_name))
        ~watcher:(fun () ->
           Eio.Promise.await stop;
           `Stopped)
    with
    | `Stopped | `Worker (Ok ()) -> ()
    | `Worker (Error fatal) ->
      Log.Keeper.error
        "board attention worker stopped keeper=%s: %s (lane continues)"
        keeper_name
        (Keeper_board_attention_worker.fatal_error_to_string fatal))
;;

(* One egress proxy per keeper in the policy lane, forked beside the Board
   attention worker and for the same reason: it belongs to the lane, so it
   is forked from one place rather than from whichever launch path happened
   to start the keeper.

   The guest reaches this listener and nothing else, so the listener is that
   keeper's whole reach and the port it bound is the keeper's identity to the
   proxy -- no header or source address has to be trusted for that.

   A keeper not in the policy lane gets no listener. A keeper in it whose
   allowlist cannot be resolved gets none either, and the reason is logged:
   the lane is closed without one, which is the safe direction, and a
   listener serving an allowlist nobody could read would be worse. *)
let fork_egress_proxy
      ~(sw : Eio.Switch.t)
      ~(ctx : _ context)
      ~(reg : Keeper_registry_types.registry_entry)
      ~(keeper_name : string)
      ~(network_mode : Keeper_types_profile_sandbox.network_mode)
      ~(stop : unit Eio.Promise.t)
  : unit
  =
  match network_mode with
  | Keeper_types_profile_sandbox.Network_none | Keeper_types_profile_sandbox.Network_inherit
    -> ()
  | Keeper_types_profile_sandbox.Network_policy ->
    (* Settled once, so a later read cannot answer from a different file. *)
    (match
       Result.bind
         (Keeper_egress_lane.resolve_config_path
            ~base_path:ctx.config.base_path
            ~keeper_name)
         (fun config_path ->
            Keeper_egress_lane.read_allowlist ~config_path ~keeper_name
            |> Result.map (fun rules -> config_path, rules))
     , ctx.net
     with
     | Error detail, _ ->
       Log.Keeper.error
         "egress proxy not started keeper=%s: %s (the lane stays closed)"
         keeper_name
         detail
     | Ok _, None ->
       (* No network capability in this context means no listener can be
          bound, and a policy guest with no proxy reaches nothing. Said
          rather than passed over: the lane being closed is the safe
          outcome, but it should not be a silent one. *)
       Log.Keeper.error
         "egress proxy not started keeper=%s: this lane has no network \
          capability (the lane stays closed)"
         keeper_name
     | Ok (config_path, initial_rules), Some net ->
       (* Re-read per request, so an operator's edit reaches the next
          connection instead of waiting for a lane restart -- the sibling SSH
          lane already re-reads its registry on every dispatch, and one file
          behaving two ways is worse than the cost of a parse.

          A read that fails keeps the last rules that parsed. That is
          fail-closed-to-previous, not fail-open: the keeper keeps the reach
          an operator last successfully granted, and a typo does not widen
          it. The first read is different -- there is no previous, and the
          lane is refused above rather than served an empty allowlist that
          would look like a policy decision.

          The file itself is not re-chosen. Only its contents are read, so a
          save that briefly unlinks it is a read failure held as stale rather
          than a silent switch to whichever other runtime.toml exists. *)
       let last_good = Atomic.make initial_rules in
       let rules () =
         match Keeper_egress_lane.read_allowlist ~config_path ~keeper_name with
         | Ok rules ->
           Atomic.set last_good rules;
           { Egress_proxy_net.rules; freshness = Egress_proxy_net.Fresh }
         | Error detail ->
           Log.Keeper.warn
             ~keeper_name
             "egress allowlist unreadable, serving the last rules that parsed: %s"
             detail;
           (* The freshness travels with the rules, so every event this
              request produces says the file could not be read. The warning
              alone did not: a stale set hashes to an ordinary generation,
              and a keeper with no traffic writes no warning at all. *)
           { Egress_proxy_net.rules = Atomic.get last_good
           ; freshness = Egress_proxy_net.Serving_last_good
           }
       in
       Eio.Fiber.fork ~sw (fun () ->
         try
           Eio.Switch.run (fun proxy_sw ->
             let socket =
               Eio.Net.listen
                 net
                 ~sw:proxy_sw
                 ~reuse_addr:true
                 ~backlog:Keeper_egress_lane.listen_backlog
                 Keeper_egress_lane.listen_address
             in
             let port =
               match Eio.Net.listening_addr socket with
               | `Tcp (_, port) -> Some port
               (* A unix socket cannot be an address a guest dials, and a 0
                  here would be recorded as a port and handed to a guest. The
                  lane stays closed instead. *)
               | `Unix _ -> None
             in
             match port with
             | None ->
               Log.Keeper.error
                 "egress proxy not started keeper=%s: the listener bound no TCP \
                  port (the lane stays closed)"
                 keeper_name
             | Some port ->
             (* The turn boot reads this to build the guest's proxy
                environment. Recorded before serving so a guest that boots
                while the first request is in flight still finds it, and
                cleared when this listener goes away: the port is ephemeral,
                so a stale one sends the next guest to a port nothing is
                listening on -- no refusal, no event, a keeper that looks
                idle rather than cut off. *)
             let proxy_auth = Keeper_egress_lane.generate_proxy_auth () in
             let { Keeper_registry_types.egress_proxy_auth; _ } = Keeper_registry.turns_here reg in
             Atomic.set egress_proxy_auth (Some proxy_auth);
             Atomic.set reg.egress_proxy_port (Some port);
             Fun.protect
               ~finally:(fun () ->
                 Atomic.set reg.egress_proxy_port None;
                 Atomic.set egress_proxy_auth None)
               (fun () ->
                  Log.Keeper.info
                    "egress proxy listening keeper=%s port=%d rules=%d"
                    keeper_name
                    port
                    (List.length initial_rules);
                  Eio.Fiber.first
                    (fun () ->
                       (* Its own switch, not [proxy_sw]. [serve] forks each
                          connection onto the switch it is given, so handing
                          it the outer one left open tunnels alive after
                          [stop] cancelled the accept loop -- and the outer
                          [Switch.run] then joined on them, so a keeper's
                          shutdown waited on a connection to somewhere else.
                          Cancelling this branch cancels this switch, which
                          cancels the handlers with it. *)
                       Eio.Switch.run (fun serve_sw ->
                       Egress_proxy_net.serve
                         ~proxy_auth:(Some proxy_auth)
                         ~sw:serve_sw
                         ~net
                         ~clock:ctx.clock
                         ~keeper_name
                         ~rules
                         ~on_event:(fun event ->
                           Log.Keeper.info
                             "egress keeper=%s rules=%s %s"
                             event.Egress_proxy_net.keeper_name
                             (* Which allowlist judged it. An operator can
                                edit between two requests, so without this the
                                line says a destination was allowed and not
                                what allowed it. [-] where nothing was
                                judged. *)
                             (match event.Egress_proxy_net.rules_in_force with
                              | None -> "-"
                              | Some in_force ->
                                Egress_proxy_net.rules_in_force_to_string in_force)
                             (Egress_proxy_net.outcome_to_string event.Egress_proxy_net.outcome))
                         ~socket
                         ~read_timeout_s:Keeper_egress_lane.request_line_read_timeout_s))
                    (fun () -> Eio.Promise.await stop)))
         with
         | Eio.Cancel.Cancelled _ -> ()
         | exn ->
           Log.Keeper.error
             "egress proxy stopped keeper=%s: %s (the lane stays closed)"
             keeper_name
             (Printexc.to_string exn)))
;;

(* ── Lifecycle bootstrap / publish helpers ── *)

let bootstrap_live_keeper_meta ~(ctx : _ context) (m : keeper_meta)
  : keeper_meta
  =
  try
    if not (Workspace_utils.is_initialized ctx.config)
    then (
      let (_init_msg : string) = Workspace.init ctx.config ~agent_name:None in
      ());
    let synced = m in
    (* Reset stale timestamp from previous server lifecycle.

       Use [Time_compat.now ()] (not [0.0]). This preserves a sane
       bootstrap timestamp for runtime health surfaces without encoding
       a stale value from a previous server lifecycle. Real turns continue to
       overwrite this with the actual turn time as before.

       Production evidence (2026-04-27): 7 of 11 keepers had
       [last_turn_ts = 0.0] for 50-65 min after server restart with no
       watchdog stall fired despite obvious silence. *)
    let bootstrap_ts = Time_compat.now () in
    let synced =
      { synced with
        runtime =
          { synced.runtime with
            usage = { synced.runtime.usage with last_turn_ts = bootstrap_ts }
          }
      }
    in
    (* Bootstrap freshness is process presence, not a durable semantic change.
       The registry lane receives [synced]; only typed owner commands replace
       the metadata snapshot. *)
    synced
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string WriteMetaFailures)
      ~labels:[ "keeper", m.name; "phase", "bootstrap-catch" ]
      ();
    Log.Keeper.emit
      Log.Error
      ~category:Log.Heartbeat
      ~details:(`Assoc [ "keeper", `String m.name; "error", `String (Printexc.to_string exn) ])
      (Printf.sprintf "workspace presence bootstrap failed: %s" (Printexc.to_string exn));
    m
;;

(* #8856: hook takes the unified
   [Keeper_lifecycle_events.lifecycle_event] variant. *)
(* Route through the supervisor publisher: bus-only publish left keepalive
   events out of the per-keeper audit ring the dashboard reads. *)
let publish_keeper_lifecycle
      ~(event : Keeper_lifecycle_events.lifecycle_event)
      ~keeper_name
      ~detail
      ()
  : unit
  =
  Keeper_supervisor_publish_lifecycle.publish_lifecycle ~event keeper_name detail ()
;;

(** Phase-event helper: the wire event name IS the phase name. *)
let publish_keeper_phase_lifecycle ~phase ~keeper_name ~detail () : unit =
  publish_keeper_lifecycle
    ~event:(Keeper_lifecycle_events.Phase_event phase)
    ~keeper_name
    ~detail
    ()
;;

let publish_keeper_started ~(live_meta : keeper_meta) : unit =
  publish_keeper_lifecycle
    ~event:
      (Keeper_lifecycle_events.Custom_event
         { verb = Keeper_lifecycle_events.Started
         ; phase = Some Keeper_state_machine.Running
         })
    ~keeper_name:live_meta.name
    ~detail:"keepalive"
    ()
;;

(** Launch gate: dispatch [Fiber_started] before forking the keepalive
    fiber. Returns [Error _] when the registry FSM rejects the launch —
    the caller must not fork and must not announce [Started]/[Running]. *)
let dispatch_fiber_started ?lifecycle_token ?entry ~base_path keeper_name =
  let transition =
    match lifecycle_token, entry with
    | Some token, Some entry ->
      Keeper_registry.prepare_fiber_launch_for_lifecycle token entry
    | None, None -> Keeper_registry.prepare_fiber_launch ~base_path keeper_name
    | Some _, None | None, Some _ ->
      invalid_arg "dispatch_fiber_started lifecycle token and entry must be paired"
  in
  match transition with
  | Ok _ -> Ok ()
  | Error err ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string DispatchEventFailures)
      ~labels:[ "keeper", keeper_name; "site", "fiber_started_rejected" ]
      ();
    Log.Keeper.emit
      Log.Warn
      ~category:Log.Fsm
      ~details:
        (`Assoc
          [ "keeper", `String keeper_name
          ; "error", `String (Keeper_state_machine.transition_error_to_string err)
          ])
      (Printf.sprintf
         "keeper %s: Fiber_started rejected during launch — launch aborted: %s"
         keeper_name
         (Keeper_state_machine.transition_error_to_string err));
    Error err
;;

(* ── Registry lifecycle helpers ── *)

let resolve_registry_done
      (entry : Keeper_registry.registry_entry)
      ~source
      (value : [ `Stopped | `Crashed of string ])
  : bool
  =
  match Keeper_registry.resolve_done entry ~source value with
  | Keeper_registry.Done_resolved _ -> true
  | Keeper_registry.Done_already_resolved _ -> false
;;

let dispatch_event_exact_unit
      ?lifecycle_token
      (entry : Keeper_registry.registry_entry)
      event
  =
  let result =
    match lifecycle_token with
    | None -> Keeper_registry.dispatch_event_exact entry event
    | Some token ->
      Keeper_registry.dispatch_event_exact_for_lifecycle token entry event
  in
  match result with
  | Ok _ -> true
  | Error error ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string DispatchEventFailures)
      ~labels:[ "keeper", entry.name; "site", "exact_lane_terminal" ]
      ();
    Log.Keeper.warn
      "%s: exact-lane terminal dispatch failed event=%s error=%s"
      entry.name
      (Keeper_state_machine.event_to_string event)
      (Keeper_state_machine.transition_error_to_string error);
    false
;;

let record_keeper_stopped
      ?lifecycle_token
      (entry : Keeper_registry.registry_entry)
      ~base_path:_
      ~keeper_name
      ~detail
  : bool
  =
  if resolve_registry_done entry ~source:"keepalive_record_stopped" `Stopped
  then (
    let stopped =
      match
        dispatch_event_exact_unit
          ?lifecycle_token
          entry
          Keeper_state_machine.Stop_requested
      with
      | false -> false
      | true ->
        dispatch_event_exact_unit
          ?lifecycle_token
          entry
          Keeper_state_machine.Drain_complete
    in
    (* A rejected dispatch leaves the FSM short of Stopped; the dispatch
       already warned, so publish only what the FSM actually holds. *)
    if stopped then
      publish_keeper_phase_lifecycle
        ~phase:Keeper_state_machine.Stopped
        ~keeper_name
        ~detail
        ();
    true)
  else false
;;

let record_keeper_crashed
      ?lifecycle_token
      (entry : Keeper_registry.registry_entry)
      ~base_path:_
      ~keeper_name
      ~failure_reason
  : unit
  =
  let reason = Keeper_registry.failure_reason_to_string failure_reason in
  if resolve_registry_done entry ~source:"keepalive_record_crashed" (`Crashed reason)
  then (
    let outcome = reason in
    let update_exact f =
      match lifecycle_token with
      | None -> Keeper_registry.update_entry_exact entry f
      | Some token -> Keeper_registry.update_entry_exact_for_lifecycle token entry f
    in
    ignore
      (update_exact (fun current ->
         Keeper_registry_error_tracking.with_failure_reason current (Some failure_reason))
       |> Keeper_registry.exact_update_succeeded
            entry
            ~site:"record_keeper_crashed.failure_reason");
    let terminated =
      dispatch_event_exact_unit
        ?lifecycle_token
        entry
        (Keeper_state_machine.Fiber_terminated
           { outcome })
    in
    ignore
      (update_exact (fun current ->
         Keeper_registry_error_tracking.record_crash_entry
           current
           (Time_compat.now ())
           reason)
       |> Keeper_registry.exact_update_succeeded
            entry
            ~site:"record_keeper_crashed.crash_log");
    (match lifecycle_token with
     | None -> Keeper_registry_error_recording.record_exact entry reason
     | Some token ->
       Keeper_registry_error_recording.record_exact_for_lifecycle token entry reason);
    (* A rejected dispatch leaves the FSM short of Crashed; the dispatch
       already warned, so publish only what the FSM actually holds. *)
    if terminated then
      publish_keeper_phase_lifecycle
        ~phase:Keeper_state_machine.Crashed
        ~keeper_name
        ~detail:reason
        ())
;;

(* ── Keeper lifecycle start/stop ── *)

type start_keepalive_outcome =
  | Keepalive_started of Keeper_registry.registry_entry
  | Keepalive_already_registered of Keeper_registry.registry_entry
  | Keepalive_lifecycle_denied of Keeper_lifecycle_admission.autonomous_denial
  | Keepalive_registration_rejected of Keeper_registry.registration_error
  | Keepalive_fiber_start_rejected of Keeper_state_machine.transition_error
  | Keepalive_launch_callback_failed of string
  | Keepalive_lane_ownership_lost
  | Keepalive_fork_rejected of Keeper_lane.start_error
  | Keepalive_account_refused of string

let start_keepalive_outcome_to_string = function
  | Keepalive_started entry ->
    Printf.sprintf "started lane=%s" (Keeper_lane.Id.to_string (Keeper_lane.id entry.lane))
  | Keepalive_already_registered entry ->
    Printf.sprintf
      "already registered phase=%s lane=%s"
      (Keeper_state_machine.phase_to_string entry.phase)
      (Keeper_lane.Id.to_string (Keeper_lane.id entry.lane))
  | Keepalive_lifecycle_denied denial ->
    Keeper_lifecycle_admission.autonomous_denial_to_wire denial
  | Keepalive_registration_rejected
      (Keeper_registry.Registration_shutdown_reserved operation_id) ->
    Printf.sprintf
      "shutdown operation %s owns keeper admission"
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
  | Keepalive_registration_rejected
      Keeper_registry.Registration_intake_token_not_live ->
    "registry registration rejected an inactive durable-intake token"
  | Keepalive_registration_rejected
      (Keeper_registry.Registration_lifecycle_reserved owner) ->
    Printf.sprintf
      "keeper lifecycle reservation conflict: %s"
      (Keeper_lifecycle_reservation.snapshot_to_string owner)
  | Keepalive_registration_rejected
      (Keeper_registry.Registration_invalid validation_error) ->
    Keeper_registry.registry_entry_validation_error_to_string validation_error
  | Keepalive_registration_rejected
      (Keeper_registry.Registration_event_queue_unavailable { keeper_name; detail }) ->
    Printf.sprintf "event queue unavailable for %s: %s" keeper_name detail
  | Keepalive_registration_rejected
      (Keeper_registry.Registration_turn_failure_streak_unavailable
         { keeper_name; detail }) ->
    Printf.sprintf "turn failure streak unavailable for %s: %s" keeper_name detail
  | Keepalive_fiber_start_rejected error ->
    Printf.sprintf
      "Fiber_started rejected: %s"
      (Keeper_state_machine.transition_error_to_string error)
  | Keepalive_launch_callback_failed detail -> detail
  | Keepalive_lane_ownership_lost -> "lane ownership lost before fiber fork"
  | Keepalive_fork_rejected error -> Keeper_lane.start_error_to_string error
  | Keepalive_account_refused reason -> reason

let wake_queued_owner_operations ~base_path keeper_name =
  match Keeper_owner_registry.wake_operation_drain ~base_path ~keeper_name with
  | Ok () -> ()
  | Error error ->
    Log.Keeper.warn
      "start_keepalive: owner operation drain wake rejected keeper=%s error=%s"
      keeper_name
      (Keeper_owner_registry.command_error_to_string error)
;;

let record_lifecycle_start_denial
      (meta : keeper_meta)
      (denial : Keeper_lifecycle_admission.autonomous_denial)
  =
  let reason = Keeper_lifecycle_admission.autonomous_denial_to_wire denial in
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string LifecycleDispatchRejections)
    ~labels:
      [ "keeper", meta.name
      ; "event", "autonomous_keepalive_start"
      ; "reason", reason
      ]
    ();
  publish_keeper_lifecycle
    ~event:
      (Keeper_lifecycle_events.Custom_event
         { verb = Keeper_lifecycle_events.Admission_denied
         ; phase = Some Keeper_state_machine.Offline
         })
    ~keeper_name:meta.name
    ~detail:reason
    ();
  Log.Keeper.emit
    Log.Info
    ~category:Log.Heartbeat
    ~details:
      (`Assoc
        [ "keeper", `String meta.name
        ; "reason", `String reason
        ; "lifecycle_state"
        , `String
            (Keeper_lifecycle_admission.state_to_wire
               (Keeper_lifecycle_admission.state
                  ~paused:meta.paused
                  ~latched_reason:meta.latched_reason))
        ])
    (Printf.sprintf
       "start_keepalive denied for %s by lifecycle admission: %s"
       meta.name
       reason)
;;

(* {1 A Keeper that runs in a process of its own} *)

(* What the process says of itself is this server's view of the Keeper: the
   phase and conditions of its registry entry, and the queue the entry shows. *)
let show_observed (entry : Keeper_registry.registry_entry) ~base_path ~stop
      ({ phase; conditions; _ } : Keeper_own_process.observation)
  =
  (* A stop that was asked here is ahead of what the process still says. *)
  if not (Atomic.get stop)
  then
    ignore
      (Keeper_registry.update_entry_exact entry (fun current -> { current with phase; conditions })
       |> Keeper_registry.exact_update_succeeded entry ~site:"own_process.observed");
  Keeper_registry_event_queue.show_stored ~base_path entry.name
;;

let show_committed_meta (entry : Keeper_registry.registry_entry) config =
  match Keeper_meta_store.read_effective_meta config entry.name with
  | Ok (Some meta) ->
    ignore
      (Keeper_registry.update_entry_exact entry (fun current -> { current with meta })
       |> Keeper_registry.exact_update_succeeded entry ~site:"own_process.meta")
  | Ok None -> ()
  | Error detail ->
    Log.Keeper.error ~keeper_name:entry.name "the meta its process wrote is not readable: %s"
      detail
;;

let interrupt_current_turn (process : Keeper_own_process.t)
  : Keeper_registry.exact_turn_interrupt_result
  =
  let failed detail = Keeper_registry.Exact_turn_cancel_failed { turn_id = None; detail } in
  match process.command Interrupt_current_turn with
  | Ok result -> result
  | Error Ended_without_it -> Exact_no_turn_in_flight
  | Error (Not_taken detail) -> failed detail
  | Error (Rejected error) -> failed (Keeper_owner_error.error_to_string error)
;;

(* [ready] is asked now and after each wake of the Keeper. *)
let await_wake keeper_name ready =
  let raised = Eio.Condition.create () in
  let unsubscribe =
    Keeper_wake_flag.subscribe (fun ~base_path:_ ~keeper ->
      if String.equal keeper keeper_name then Eio.Condition.broadcast raised)
  in
  Fun.protect ~finally:unsubscribe (fun () -> Eio.Condition.loop_no_mutex raised ready)
;;

(* The lane of such a Keeper: its process runs for as long as the lane does. A
   server that ends leaves the process running; a lane that ends for any other
   reason ends the process and takes the Keeper back. *)
let run_own_process (host : Keeper_own_process.host) ~(ctx : _ context)
      ~(entry : Keeper_registry.registry_entry) ~stop ~wakeup
  =
  let base_path = ctx.config.base_path and keeper_name = entry.name in
  let process =
    host.prepare ~sw:ctx.sw ~config:ctx.config ~keeper_name
      ~observed:(show_observed entry ~base_path ~stop)
      ~meta_committed:(fun () -> show_committed_meta entry ctx.config)
  in
  (match Keeper_owner_registry.hand_over ~base_path ~keeper_name process with
   | Ok () -> ()
   | Error error ->
     failwith ("not handed to its process: " ^ Keeper_owner_registry.lookup_error_to_string error));
  let turns_here = Atomic.get entry.turns in
  Atomic.set entry.turns
    (Run_in_its_own_process
       { interrupt_current_turn = (fun () -> interrupt_current_turn process) });
  process.start ();
  let take_back () =
    Atomic.set entry.turns turns_here;
    Result.iter_error
      (Log.Keeper.error ~keeper_name "not taken back from its process: %s")
      (Keeper_owner_registry.take_back ~base_path ~keeper_name process)
  in
  Eio.Switch.run ~name:("keeper " ^ keeper_name) @@ fun lane ->
  (* The worker that judges Board candidates is in the process, and those who
     record a candidate wake the one that is registered here. *)
  (match Keeper_board_attention_worker_wake.register ~sw:lane ~base_path ~keeper_name with
   | Error detail -> Log.Keeper.error ~keeper_name "its Board work is not woken: %s" detail
   | Ok registration ->
     let rec pass () =
       match Keeper_board_attention_worker_wake.await registration with
       | Wake ->
         process.wake ();
         pass ()
       | Registration_closed -> `Stop_daemon
     in
     Eio.Fiber.fork_daemon ~sw:lane pass);
  let rec pass_wakes () =
    await_wake keeper_name (fun () -> if Keeper_wake_flag.take wakeup then Some () else None);
    if Atomic.get stop then process.end_ () else process.wake ();
    pass_wakes ()
  in
  match Eio.Fiber.first process.await pass_wakes with
  | ending ->
    take_back ();
    ending
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    if not (Shutdown.is_shutting_down_global ())
    then
      Eio.Cancel.protect (fun () ->
        process.end_ ();
        ignore (process.await () : Keeper_own_process.ending);
        take_back ());
    Printexc.raise_with_backtrace exn backtrace
;;

(* Where the Keeper runs is asked again when its process ended because the
   answer changed. *)
let rec run_where_it_belongs ~ctx ~(entry : Keeper_registry.registry_entry) ~stop ~wakeup ~here =
  match Keeper_own_process.host_for ~keeper_name:entry.name with
  | None -> here ()
  | Some host ->
    (match run_own_process host ~ctx ~entry ~stop ~wakeup with
     | Ended -> ()
     | Place_changed -> run_where_it_belongs ~ctx ~entry ~stop ~wakeup ~here
     | Rests_until overs ->
       Eio.Fiber.first
         (fun () -> List.iter Eio.Promise.await overs)
         (fun () -> await_wake entry.name (fun () -> if Atomic.get stop then Some () else None));
       if not (Atomic.get stop) then run_where_it_belongs ~ctx ~entry ~stop ~wakeup ~here)
;;

let rec start_keepalive
      ?(first_self_wake = Keeper_keepalive_signal.At_launch)
      ?lifecycle_token
      ?intake_token
      (ctx : _ context)
  (m : keeper_meta)
  : start_keepalive_outcome
  =
  if not (Eio_context.root_switch_on_current_domain ())
     && Option.is_some (Eio_context.get_root_switch_opt ())
  then
    Eio_context.run_on_owner_domain (fun () ->
      start_keepalive ~first_self_wake ?lifecycle_token ?intake_token ctx m)
  else
  let account_admission =
    match Runtime_account_access.engine_keeper_admission m.name with
    | Runtime_account_access.Registered_operator_keeper
    | Runtime_account_access.Active_person_keeper _ -> Ok ()
    | Runtime_account_access.Owner_disabled _ ->
      Error "keepalive refused: person keeper owner is disabled in authz.jsonl"
    | Runtime_account_access.Unregistered_keeper ->
      Error "keepalive refused: keeper is not registered in authz.jsonl"
    | Runtime_account_access.Authz_uncertain ->
      Error "keepalive refused: multi-account authorization zone is uncertain"
  in
  match account_admission with
  | Error reason -> Keepalive_account_refused reason
  | Ok () ->
  let lifecycle_state =
    Keeper_lifecycle_admission.state
      ~paused:m.paused
      ~latched_reason:m.latched_reason
  in
  match Keeper_lifecycle_admission.admit_autonomous lifecycle_state with
  | Keeper_lifecycle_admission.Autonomous_denied denial ->
    record_lifecycle_start_denial m denial;
    Keepalive_lifecycle_denied denial
  | Keeper_lifecycle_admission.Autonomous_admitted ->
    let existing_entry =
      Keeper_registry.get ~base_path:ctx.config.base_path m.name
    in
    let reclaimable_stale_entry (entry : Keeper_registry.registry_entry) =
      let finished =
        Option.is_some (Eio.Promise.peek entry.done_p)
        && Keeper_registry.lane_has_exited entry
      in
      (* Turn and heartbeat failures are observations beside the phase, so a
         failing Keeper stays Running. Such an entry is reclaimable once its
         lane has finished. *)
      match entry.phase with
      | Keeper_state_machine.Stopped -> finished
      | Keeper_state_machine.Draining
      | Keeper_state_machine.Crashed -> finished
      | Keeper_state_machine.Running ->
        (match Keeper_registry.failure_observation entry with
         | Keeper_registry.Failure_observed _ -> finished
         | Keeper_registry.No_failure_observed -> false)
      | Keeper_state_machine.Paused
      | Keeper_state_machine.Restarting
      | Keeper_state_machine.Offline -> false
    in
    (match existing_entry with
     | Some entry when reclaimable_stale_entry entry ->
       Log.Keeper.emit
         Log.Info
         ~category:Log.Heartbeat
         ~details:
           (`Assoc
             [ "keeper", `String m.name
             ; "phase", `String (Keeper_state_machine.phase_to_string entry.phase)
             ])
         (Printf.sprintf
            "start_keepalive: reclaiming stale registered entry %s phase=%s"
            m.name
            (Keeper_state_machine.phase_to_string entry.phase));
       (match
          match lifecycle_token with
          | None -> Keeper_registry.unregister_exact entry
          | Some token -> Keeper_registry.unregister_exact_for_lifecycle token entry
        with
        | Keeper_registry.Exact_unregistered
        | Keeper_registry.Exact_entry_missing -> ()
        | Keeper_registry.Exact_entry_replaced ->
          Log.Keeper.info
            "start_keepalive: stale entry for %s was already replaced; keeping the newer lane"
            m.name
        | Keeper_registry.Exact_unregister_lifecycle_reserved owner ->
          Log.Keeper.warn
            "start_keepalive: stale entry reclaim rejected by lifecycle reservation for %s: %s"
            m.name
            (Keeper_lifecycle_reservation.snapshot_to_string owner))
     | _ -> ());
    match Keeper_registry.get ~base_path:ctx.config.base_path m.name with
    | Some registered ->
      wake_queued_owner_operations
        ~base_path:ctx.config.base_path
        m.name;
      Log.Keeper.emit
        Log.Info
        ~category:Log.Heartbeat
        ~details:(`Assoc [ "keeper", `String m.name ])
        (Printf.sprintf "start_keepalive: skipped %s (already registered)" m.name);
      Keepalive_already_registered registered
    | None ->
      let rec run_transaction () =
        match
         Keeper_keepalive_launch_transaction.run
           ?lifecycle_token
           ?intake_token
           ~base_path:ctx.config.base_path
           ~keeper_name:m.name
           ~register:(fun token intake_token ->
             match Keeper_registry.get ~base_path:ctx.config.base_path m.name with
             | Some current -> Error (`Already_registered current)
             | None ->
               Keeper_registry.register_offline_if_admitted_for_lifecycle
                 ~intake_token
                 token
                 ~base_path:ctx.config.base_path
                 m.name
                 m
               |> Result.map_error (fun error -> `Registration error))
           ~rollback:Keeper_keepalive_launch_transaction.Remove_registered
           launch_registered
       with
       | Error Keeper_keepalive_launch_transaction.Intake_token_not_live ->
         Log.Keeper.error
           "start_keepalive: inactive durable-intake token rejected %s"
           m.name;
         Keepalive_registration_rejected
           Keeper_registry.Registration_intake_token_not_live
       | Error
           (Keeper_keepalive_launch_transaction.Reservation_unavailable owner) ->
         Log.Keeper.warn
           "start_keepalive: lifecycle reservation rejected %s: %s"
           m.name
           (Keeper_lifecycle_reservation.snapshot_to_string owner);
         Keepalive_registration_rejected
           (Keeper_registry.Registration_lifecycle_reserved owner)
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Already_registered current)) ->
         wake_queued_owner_operations ~base_path:ctx.config.base_path m.name;
         Keepalive_already_registered current
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Registration
                 (Keeper_registry.Registration_shutdown_reserved operation_id))) ->
         Log.Keeper.warn
           "start_keepalive: skipped %s because shutdown operation %s owns admission"
           m.name
           (Keeper_shutdown_types.Operation_id.to_string operation_id);
         Keepalive_registration_rejected
           (Keeper_registry.Registration_shutdown_reserved operation_id)
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Registration Keeper_registry.Registration_intake_token_not_live)) ->
         Log.Keeper.error
           "start_keepalive: inactive durable-intake token rejected during registration %s"
           m.name;
         Keepalive_registration_rejected
           Keeper_registry.Registration_intake_token_not_live
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Registration
                 (Keeper_registry.Registration_lifecycle_reserved owner))) ->
         Log.Keeper.warn
           "start_keepalive: lifecycle reservation rejected %s: %s"
           m.name
           (Keeper_lifecycle_reservation.snapshot_to_string owner);
         Keepalive_registration_rejected
           (Keeper_registry.Registration_lifecycle_reserved owner)
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Registration (Keeper_registry.Registration_invalid validation_error))) ->
         Log.Keeper.error
           "start_keepalive: registry validation rejected %s: %s"
           m.name
           (Keeper_registry.registry_entry_validation_error_to_string validation_error);
         Keepalive_registration_rejected
           (Keeper_registry.Registration_invalid validation_error)
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Registration
                 (Keeper_registry.Registration_event_queue_unavailable
                    { keeper_name; detail }))) ->
         Log.Keeper.error
           "start_keepalive: registry event queue unavailable keeper=%s: %s"
           keeper_name
           detail;
         Keepalive_registration_rejected
           (Keeper_registry.Registration_event_queue_unavailable
              { keeper_name; detail })
       | Error
           (Keeper_keepalive_launch_transaction.Registration_failed
              (`Registration
                 (Keeper_registry.Registration_turn_failure_streak_unavailable
                    { keeper_name; detail }))) ->
         Log.Keeper.error
           "start_keepalive: registry turn failure streak unavailable keeper=%s: %s"
           keeper_name
           detail;
         Keepalive_registration_rejected
           (Keeper_registry.Registration_turn_failure_streak_unavailable
              { keeper_name; detail })
       | Error
           (Keeper_keepalive_launch_transaction.Launch_failed
              { exception_detail; rollback_error }) ->
         let cleanup_detail label = function
           | None -> ""
           | Some detail -> "; " ^ label ^ " failed: " ^ detail
         in
         let detail =
           "keepalive launch callback failed: " ^ exception_detail
           ^ cleanup_detail "registry rollback" rollback_error
         in
         Log.Keeper.error ~keeper_name:m.name "%s" detail;
         Keepalive_launch_callback_failed detail
       | Ok outcome -> outcome
      and launch_registered _intake_token launch_token reg =
      (* Restore persisted tool usage stats from previous session *)
      Keeper_registry_tool_usage_persistence.restore_for_lifecycle launch_token reg;
      (* Launch gate FIRST: every launch side effect (sidecar fibers,
         live-meta bootstrap/update) must come after the registry FSM accepts
         [Fiber_started]. A side effect started before the gate would be left
         behind by a rejected launch. *)
      match
        dispatch_fiber_started
          ~lifecycle_token:launch_token
          ~entry:reg
          ~base_path:ctx.config.base_path
          m.name
      with
      | Error err ->
        (* Fail closed: the registry FSM refused [Fiber_started], so no
           keepalive fiber may fork and [Started]/[Running] must not be
           announced. Resolve the fresh entry through the crash path so the
           supervisor sweep observes a typed outcome and re-queues with the
           usual lane-local backoff instead of leaving a never-resolved entry. *)
        let reason =
          Printf.sprintf
            "fiber_start_rejected: %s"
            (Keeper_state_machine.transition_error_to_string err)
        in
        ignore
          (Keeper_registry.update_entry_exact_for_lifecycle
             launch_token
             reg
             (fun current ->
                Keeper_registry_error_tracking.with_failure_reason current (Some (Keeper_registry.Exception reason)))
           |> Keeper_registry.exact_update_succeeded
                reg
                ~site:"keepalive_launch_rejected.failure_reason");
        ignore
          (Keeper_registry.update_entry_exact_for_lifecycle
             launch_token
             reg
             (fun current ->
                Keeper_registry_error_tracking.record_crash_entry
                  current
                  (Time_compat.now ())
                  reason)
           |> Keeper_registry.exact_update_succeeded
                reg
                ~site:"keepalive_launch_rejected.crash_log");
        Keeper_registry_error_recording.record_exact_for_lifecycle
          launch_token
          reg
          reason;
        if resolve_registry_done reg ~source:"keepalive_launch_rejected" (`Crashed reason)
        then
          publish_keeper_phase_lifecycle
            ~phase:Keeper_state_machine.Crashed
            ~keeper_name:m.name
            ~detail:reason
            ();
        (match Keeper_lane.reject_before_start reg.lane ~reason:(Failure reason) with
         | Ok () -> ()
         | Error lane_error ->
           Log.Keeper.error
             "%s: rejected launch could not close lane join contract: %s"
             m.name
             (Keeper_lane.start_error_to_string lane_error));
        Keepalive_fiber_start_rejected err
      | Ok () ->
        let stop = reg.fiber_stop in
        let wakeup = reg.fiber_wakeup in
        let live_meta =
          bootstrap_live_keeper_meta ~ctx m
        in
        let live_meta_installed =
          match Keeper_registry.get ~base_path:ctx.config.base_path reg.name with
          | Some current ->
            Keeper_lane.Id.equal
              (Keeper_lane.id current.lane)
              (Keeper_lane.id reg.lane)
          | None -> false
        in
        if not live_meta_installed
        then (
          let failure_reason = Keeper_registry.Exception "lane_ownership_lost_before_fork" in
          record_keeper_crashed
            ~lifecycle_token:launch_token
            reg
            ~base_path:ctx.config.base_path
            ~keeper_name:live_meta.name
            ~failure_reason;
          (match
            Keeper_lane.reject_before_start
              reg.lane
              ~reason:(Failure "lane ownership lost before fork")
          with
          | Ok () -> ()
          | Error error ->
            Log.Keeper.warn
              "%s: failed to close rejected stale lane: %s"
              live_meta.name
              (Keeper_lane.start_error_to_string error));
          Keepalive_lane_ownership_lost)
        else (
        wake_queued_owner_operations
          ~base_path:ctx.config.base_path
          live_meta.name;
        let current_failure_reason () =
          match Keeper_registry.get ~base_path:ctx.config.base_path live_meta.name with
          | Some current
            when Keeper_lane.Id.equal
                   (Keeper_lane.id current.lane)
                   (Keeper_lane.id reg.lane) ->
            current.last_failure_reason
          | Some _ | None -> None
        in
        let record_crash failure_reason =
          record_keeper_crashed
            ~lifecycle_token:launch_token
            reg
            ~base_path:ctx.config.base_path
            ~keeper_name:live_meta.name
            ~failure_reason
        in
        let record_stopped detail =
          ignore
            (record_keeper_stopped
               ~lifecycle_token:launch_token
               reg
               ~base_path:ctx.config.base_path
               ~keeper_name:live_meta.name
               ~detail)
        in
        let record_completed_lane () =
          record_stopped (if Atomic.get stop then "manual stop" else "normal exit")
        in
        let record_lane_exception ?backtrace exn =
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string HeartbeatFailures)
            ~labels:[ "keeper", live_meta.name; "phase", "lane_crash" ]
            ();
          Log.Keeper.emit
            Log.Error
            ~category:Log.Heartbeat
            ~details:
              (`Assoc
                (("keeper", `String live_meta.name)
                 :: ("error", `String (Printexc.to_string exn))
                 :: (match backtrace with
                     | None -> []
                     | Some backtrace ->
                       [ ( "backtrace"
                         , `String (Printexc.raw_backtrace_to_string backtrace) ) ])))
            (Printf.sprintf
               "keeper lane for %s crashed: %s"
               live_meta.name
               (Printexc.to_string exn));
          record_crash (Keeper_registry.Exception (Printexc.to_string exn))
        in
        let terminalize_lane = function
          | Keeper_lane.Completed -> record_completed_lane ()
          | Keeper_lane.Shutdown_before_start ->
            record_stopped "shutdown requested before lane start"
          | Keeper_lane.Shutdown_requested -> record_stopped "shutdown requested"
          | Keeper_lane.Shutdown_cancel_failed failure ->
            record_lane_exception
              ~backtrace:failure.backtrace
              failure.cause
          | Keeper_lane.Cancelled_by_parent _ ->
            if Atomic.get stop || Shutdown.is_shutting_down_global ()
            then record_stopped "cancelled during shutdown"
            else
              record_crash
                (Keeper_registry.Fiber_unresolved Keeper_registry.Cancelled_by_parent)
          | Keeper_lane.Failed Keeper_registry.Keeper_fiber_crash ->
            (match current_failure_reason () with
             | Some reason -> record_crash reason
             | None when Atomic.get stop -> record_stopped "manual stop"
             | None -> record_crash (Keeper_registry.Exception "fiber_crash"))
          | Keeper_lane.Failed exn ->
            if Atomic.get stop
            then record_stopped "manual stop"
            else record_lane_exception exn
        in
        (* Lane cleanup is declared outside [run] because
           [Keeper_lane.fork_server_owned] invokes it only after the child-owning switch and all children
           finish. *)
        let cleanup_tracking outcome =
          let lifecycle_result =
            Keeper_keepalive_launch_transaction.finish_lifecycle
              ~terminalize:(fun () ->
                terminalize_lane outcome;
                Ok ())
          in
          let tracking_result =
          try
            (match
               Keeper_registry.cleanup_tracking_exact_for_lifecycle
                 launch_token
                 reg
             with
             | Keeper_registry.Exact_updated
             | Keeper_registry.Exact_update_missing -> Ok ()
             | Keeper_registry.Exact_update_replaced ->
               Log.Keeper.info
                 "%s: lane cleanup retained newer same-name registry entry"
                 live_meta.name;
               Ok ()
             | Keeper_registry.Exact_update_invalid validation_error ->
               Error
                 (Keeper_registry.registry_entry_validation_error_to_string
                    validation_error))
          with
          | Eio.Cancel.Cancelled _ as exn -> Error (Printexc.to_string exn)
          | e ->
            let detail = Printexc.to_string e in
            Otel_metric_store.inc_counter
              Keeper_metrics.(to_string CleanupTrackingFailures)
              ~labels:[ "keeper", live_meta.name; "site", "heartbeat_finally" ]
              ();
            Log.Keeper.emit
              Log.Warn
              ~category:Log.Heartbeat
              ~details:
                (`Assoc
                  [ "keeper", `String live_meta.name
                  ; "error", `String detail
                  ])
              (Printf.sprintf
                 "%s: cleanup_tracking in heartbeat finally raised: %s"
                 live_meta.name
                 detail);
            Error detail
          in
          let errors =
            [ "lifecycle cleanup", lifecycle_result
            ; "tracking cleanup", tracking_result
            ]
            |> List.filter_map (fun (label, result) ->
              match result with
              | Ok () -> None
              | Error detail -> Some (label ^ " failed: " ^ detail))
          in
          match errors with
          | [] -> Ok ()
          | errors -> Error (String.concat "; " errors)
        in
        (match
           Keeper_lane.fork_server_owned
             reg.lane
             ~run:(fun lane_sw ->
        (* Started is published by the forked lane itself: publishing before
           the fork announced lanes the fork then rejected, contradicting the
           launch gate that suppresses Started for never-forked lanes. *)
        publish_keeper_started ~live_meta;
        run_where_it_belongs ~ctx ~entry:reg ~stop ~wakeup ~here:(fun () ->
        Eio.Switch.run ~name:("keeper " ^ live_meta.name) @@ fun _ ->
        let ctx = { ctx with sw = lane_sw } in
        (* The sidecars are part of this Keeper lane. They cannot outlive the
           lane's structured-concurrency scope, and a lane reached through
           recovery carries the same set as a supervised one. *)
        let board_stop, resolve_board_stop = Eio.Promise.create () in
        fork_board_attention_worker
          ~sw:lane_sw
          ~ctx
          ~keeper_name:live_meta.name
          ~stop:board_stop;
        fork_egress_proxy
          ~sw:lane_sw
          ~ctx
          ~reg
          ~keeper_name:live_meta.name
          ~network_mode:live_meta.network_mode
          ~stop:board_stop;
        Eio_guard.protect
          (fun () ->
             run_heartbeat_loop
               ~first_self_wake
               ~registry_entry:reg
               ctx
               live_meta
               stop
               ~wakeup
               ~cadence_sleeping:(Keeper_registry.turns_here reg).cadence_sleeping)
          ~finally:(fun () ->
            (* fire-and-forget: the bool says whether this call was the one that
               resolved it. Either way the worker is told to stop, so there is
               nothing for the caller to decide. Mirrors the supervisor's
               [stop_board_worker]. *)
            ignore (Eio.Promise.try_resolve resolve_board_stop () : bool))))
             ~cleanup:cleanup_tracking
         with
         | Ok () -> Keepalive_started reg
         | Error error ->
           let detail = Keeper_lane.start_error_to_string error in
           record_keeper_crashed
             ~lifecycle_token:launch_token
             reg
             ~base_path:ctx.config.base_path
             ~keeper_name:live_meta.name
             ~failure_reason:(Keeper_registry.Exception detail);
           Keepalive_fork_rejected error))
      in
      run_transaction ()
;;

type joined_stop =
  { lane_exit : Keeper_lane.exit
  ; terminal : Keeper_registry.done_resolution
  }

type joined_stop_result =
  | Keeper_not_registered
  | Keeper_joined of joined_stop

let request_entry_stop (entry : Keeper_registry.registry_entry) =
       Atomic.set entry.fiber_stop true;
       Keeper_wake_flag.set entry.fiber_wakeup true;
       (* Cycle 43: [proofs/keeper_heartbeat/KeeperHeartbeatLaws.v]
          [Hb_wakeup_signal] post-condition fires even on stop_keepalive — the
          wakeup atomic must be observable as TRUE before the heartbeat fiber
          consumes its termination signal. *)
       post_wakeup_signal ~wakeup:entry.fiber_wakeup
;;

let stop_keepalive ?base_path name =
  Keeper_registry.all ?base_path ()
  |> List.filter (fun (entry : Keeper_registry.registry_entry) ->
    String.equal entry.name name)
  |> List.iter request_entry_stop
;;

let stop_keepalive_and_await ~base_path name =
  match Keeper_registry.get ~base_path name with
  | None -> Keeper_not_registered
  | Some entry ->
    request_entry_stop entry;
    let lane_exit = Keeper_lane.await_exit entry.lane in
    let terminal = Eio.Promise.await entry.done_p in
    Keeper_joined { lane_exit; terminal }
;;
