open Lane_addon_types
module Host_progress = Lane_host_progress_laws
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

(* A release must name the same persisted authority and observed resource.
   Absence of authority and resource is the only never-created proof. *)
let check_release ~instance_id ~authority ~resource release =
  let refused () = Error (Lifecycle.Cleanup_unconfirmed "release does not match retained execution authority/resource") in
  match release with
  | Lifecycle.Never_created ->
      if Option.is_none authority && Option.is_none resource then Ok release else refused ()
  | Lifecycle.Released {engine;container_id} ->
      (match authority with
       | Some (Lifecycle.Container_authority owned) when Lifecycle.engine_equal engine owned.engine ->
           (match resource with
            | None -> Ok release
            | Some (Lifecycle.Container_resource id) when container_id=Some id -> Ok release
            | Some (Lifecycle.Container_resource _ | Lifecycle.Native_resource _) -> refused ())
       | None | Some (Lifecycle.Container_authority _ | Lifecycle.Native_admission _) -> refused ())
  | Lifecycle.Native_released {installation_id;instance_id=released}
  | Lifecycle.Native_retained {installation_id;instance_id=released} ->
      (match authority with
       | Some (Lifecycle.Native_admission owned) when installation_id=owned.installation_id
           && released=instance_id ->
           (match resource with None | Some (Lifecycle.Native_resource _) -> Ok release
            | Some (Lifecycle.Container_resource _) -> refused ())
       | None | Some (Lifecycle.Container_authority _ | Lifecycle.Native_admission _) -> refused ())

(* Live cleanup and recovery of an earlier server's binding answer the same
   question. A failure can contain engine paths and worker input. *)
let log_cleanup ~configuration ~package_id ~run_id ~instance_id result =
  let level, event, outcome, message = match result with
    | Ok (Lifecycle.Native_retained _) ->
        Log.Warn, "retain", "retained", "the operator kept the remaining resources"
    | Ok (Lifecycle.Never_created | Native_released _ | Released _) ->
        Log.Info, "detach", "detached", "detached"
    | Error failure ->
        let kind = Lifecycle.failure_kind failure in
        Log.Warn, "cleanup", kind, "release was not confirmed: " ^ kind
  in
  Log.LaneAddon.emit level
    ~details:(Lane_addon_instance.log_details ~configuration ~instance_id ~package_id
                ~run_id ~event ~outcome)
    (Printf.sprintf "%s instance %s: %s" package_id instance_id message)

(* Bound how long a package publication can be delayed by a silent worker.
   The clock runs once, in the existing cleanup fiber. Neither another
   reconciliation nor a wake starts the grace period again. *)
let package_refresh_grace_s = 30.

let await_dispatched_calls (e : Lane_addon_instance.entry) =
  let rec wait () =
    match e.export_activity with
    | Finishing_calls _ -> Eio.Condition.await_no_mutex e.changed; wait ()
    | Taking_calls _ | Calls_closed -> Ok ()
  in
  match e.export_activity, Eio_context.get_clock_opt () with
  | Finishing_calls _, Some clock ->
      (match Eio.Time.with_timeout clock package_refresh_grace_s wait with
       | Ok () -> ()
       | Error `Timeout ->
           e.export_activity <- Calls_closed;
           Lane_addon_instance.log_event e Log.Warn ~event:"detach" ~outcome:"timeout"
             "package refresh stopped waiting for dispatched tool calls")
  | Finishing_calls _, None -> e.export_activity <- Calls_closed
  | (Taking_calls _ | Calls_closed), (None | Some _) -> ()

let rec stop_entry ~sw ~backend m e =
  if not e.Lane_addon_instance.cleanup_running then
    let cleanup = match e.Lane_addon_instance.connection, e.Lane_addon_instance.authority with
      | Some c, _ -> Some (Some c.Lane_addon_instance.worker.Lane_addon_instance.resource, c.Lane_addon_instance.worker.Lane_addon_instance.stop)
      | None, None when not e.Lane_addon_instance.running -> Some (None, fun () -> Ok Lifecycle.Never_created)
      | None, Some authority when not e.Lane_addon_instance.running -> Some (None, fun () ->
          let* state_owner = Lane_addon_instance.state_owner_for_entry m e
            |> Result.map_error (fun message -> Lifecycle.Cleanup_unconfirmed message) in
          backend.Lane_addon_instance.recover_stop ~state_owner ~instance_id:e.Lane_addon_instance.instance_id ~authority ~resource:None)
      | None, (None | Some _) -> None (* startup still owns the unresolved create operation *) in
    match cleanup with
    | None -> ()
    | Some (resource, stop) ->
        Eio.Switch.check sw;
        e.Lane_addon_instance.cleanup_running <- true;
        Lane_addon_instance_record.fork_isolated ~sw (fun () ->
          (match Fun.protect
            ~finally:(fun () ->
              (* Every way out of the cleanup passes here, a raised log call or
                 a cancellation included, because Detach waits on this flag.
                 The finally only sets the flag and wakes the waiters. It does
                 not yield and cannot raise, so it cannot replace the exception
                 it follows. *)
              e.Lane_addon_instance.cleanup_running <- false;
              Eio.Condition.broadcast e.Lane_addon_instance.changed)
            (fun () ->
              await_dispatched_calls e;
              let result = try stop () with
                | Eio.Cancel.Cancelled _ as exn -> raise exn
                | exn -> Error (Lifecycle.Cleanup_unconfirmed (Printexc.to_string exn)) in
              let result =
                let* release = result in
                check_release ~instance_id:e.Lane_addon_instance.instance_id
                  ~authority:e.Lane_addon_instance.authority ~resource release
              in
              let report () =
                log_cleanup ~configuration:e.Lane_addon_instance.configuration
                  ~package_id:e.Lane_addon_instance.package.id ~run_id:e.Lane_addon_instance.run_id
                  ~instance_id:e.Lane_addon_instance.instance_id result
              in
              (match result with
               | Ok release ->
                   let already_detached = Lane_addon_instance.is_detached e.Lane_addon_instance.state in
                   e.Lane_addon_instance.state <- Lifecycle.Detached release; Lane_addon_instance.wake e;
                   Option.iter (fun cancel -> cancel ()) e.Lane_addon_instance.cancel_worker;
                   (* A hung start can run stop twice. Announce the transition once. *)
                   if not already_detached then (
                     report ();
                     Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Release_confirmed e
                       resource None)
               | Error failure ->
                   e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e failure;
                   report ();
                   Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Release_incomplete e
                     resource (Some (Lifecycle.failure_detail failure)));
              (match Lane_addon_instance_record.persist m e with Ok () -> () | Error message ->
                e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e (Lifecycle.Persistence_failed ("cleanup state persistence: " ^ message));
                Lane_addon_instance.log_event e Log.Error ~event:"cleanup" ~outcome:"persistence_failed"
                  "the cleanup result could not be saved");
              Lane_addon_instance_inputs.wake_dependents m e)
           with
           | () -> ()
           | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
           | exception exn ->
               Lane_addon_instance.log_event e Log.Error ~event:"cleanup" ~outcome:"publication_failed"
                 ("publishing the cleanup result raised " ^ Printexc.exn_slot_name exn));
          Lane_addon_instance_record.release_detached m e;
          (* A cleanup that is not cancelled writes Detached or Failed before
             it can yield or raise, and only detach_entry writes Detaching. So
             Detaching here means a Detach came after the verdict, while the
             log, the event or the binding write yielded, saw the flag still
             set and started nothing. Its Detaching state is answered by the
             cleanup it asked for, or its wait for a settled state never ends.
             A Detach that came while [release_detached] waited found the flag
             cleared and started its own cleanup; [stop_entry] then starts
             nothing here. *)
          match e.Lane_addon_instance.state with
          | Lifecycle.Detaching _ -> stop_entry ~sw ~backend m e
          | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Failed _ | Lifecycle.Detached _ -> ())

let observing m e =
  let recovering = match e.Lane_addon_instance.state with Lifecycle.Failed _ -> true
    | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ -> false in
  e.Lane_addon_instance.state <- Lifecycle.Observing;
  if recovering then Lane_addon_instance.notify_exports m e

(* An incarnation is live in this process while it has an entry or a cleanup
   in progress. A container of any other incarnation of the same installation
   was left by a process that died, which is the only server on this base path. *)
let is_live_instance m id = Hashtbl.mem m.Lane_addon_instance.entries id || Hashtbl.mem m.Lane_addon_instance.recovering id

let run ~sw ~has_record_grants ~read_browser_document backend m e =
  Lane_addon_instance_record.fork_isolated ~sw (fun () ->
    let work () = try
      Eio.Switch.run (fun worker_sw ->
        e.Lane_addon_instance.cancel_worker <- Some (fun () -> Eio.Switch.fail worker_sw Lane_addon_instance.Worker_detached);
        let installation_id = Lane_addon_instance.installation_name e in
        let export_owner =
          Lane_addon_tool_export.with_tool_callers
            (Lane_addon_tool_export.naming_reads
              (Lane_addon_tool_export.create_owner ~installation_id ~package_id:e.Lane_addon_instance.package.id
                ~instance_id:e.Lane_addon_instance.instance_id)
              ~operator_owned:(Lane_addon_operator_authority.operator_owned
                ~configuration:e.Lane_addon_instance.configuration ~source_access:e.Lane_addon_instance.source_access)
              ~read_tools:e.Lane_addon_instance.package.read_tools)
            e.Lane_addon_instance.package.tool_callers in
        let on_authority authority =
          e.Lane_addon_instance.authority <- Some authority;
          Lane_addon_instance_record.persist m e in
        let created c = e.Lane_addon_instance.connection <- Some {export_owner;Lane_addon_instance.worker=c};
          e.Lane_addon_instance.resolved_image <- c.Lane_addon_instance.resolved_image;
          Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Acquired e (Some c.Lane_addon_instance.resource) None;
          (match Lane_addon_instance_record.persist m e with Ok () -> () | Error message ->
            Lane_addon_instance.retire_admission e;
            e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e (Lifecycle.Persistence_failed message));
          if e.Lane_addon_instance.stopping then stop_entry ~sw ~backend m e in
        let started = let* state_owner = Lane_addon_instance.state_owner_for_entry m e
            |> Result.map_error (fun message -> Lifecycle.Worker_failed message) in
          backend.Lane_addon_instance.start ~state_owner ~sw:worker_sw ~instance_id:e.Lane_addon_instance.instance_id
            ~installation_id
            ~package:e.Lane_addon_instance.package ~binding:e.Lane_addon_instance.binding ~on_authority
            ~is_live_instance:(is_live_instance m) ~on_created:created in
        match started with
        | Error failure ->
            Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Acquire_failed e
              (Option.map (fun c -> c.Lane_addon_instance.worker.Lane_addon_instance.resource) e.Lane_addon_instance.connection) (Some (Lifecycle.failure_detail failure));
            if e.Lane_addon_instance.stopping then (
              match e.Lane_addon_instance.connection with None -> e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e failure
              | Some _ -> stop_entry ~sw ~backend m e)
            else (
              Lane_addon_instance.log_event e Log.Warn ~event:"start" ~outcome:"failed"
                ("worker startup failed: " ^ Lifecycle.failure_kind failure);
              Lane_addon_instance_record.failed m e failure)
        | Ok c ->
            let export_owner =
              match e.Lane_addon_instance.configuration, e.Lane_addon_instance.visibility, e.Lane_addon_instance.source_access with
              | Some owner, Lane_addon_visibility.Shared, Lane_addon_sources.Operator_configuration ->
                  Lane_addon_tool_export.configured_owner ~owner:export_owner
                    ~observation_effect:c.Lane_addon_instance.observation_effect ~installation_id:owner.Lane_addon_retained_binding.id
                    ~run_id:e.Lane_addon_instance.run_id ~source_path:owner.Lane_addon_retained_binding.source_path ~package:e.Lane_addon_instance.package ~binding:e.Lane_addon_instance.binding
              | None, _, _ | Some _, (Lane_addon_visibility.Operator_only | Lane_addon_visibility.Keeper_only _), _
              | Some _, Lane_addon_visibility.Shared, (Lane_addon_sources.Keeper _ | Unauthenticated) -> export_owner in
            e.Lane_addon_instance.connection <- Some {export_owner;Lane_addon_instance.worker=c};
            let mark_started () =
              e.Lane_addon_instance.started <- true;
              Eio.Condition.broadcast e.Lane_addon_instance.changed;
              Lane_addon_instance.notify_exports m e;
              if not e.Lane_addon_instance.stopping then
                Lane_addon_instance.log_event e Log.Info ~event:"start" ~outcome:"started" "worker started"
            in
            (* A replacement can have pending work on disk, but only lane_observe
               supplies this incarnation's record grants. Sampling workers keep
               their single observation after the batch. *)
            let bind_first = has_record_grants && Option.is_some c.Lane_addon_instance.host &&
              match e.Lane_addon_instance.package.model_access with
              | Model_disabled -> true | Host_sampling -> false in
            if not bind_first then mark_started ();
            (* Every stop this runtime asks for marks the entry stopping before
               the worker is told. A process that ends without that request
               cannot serve again, so the entry turns failed and stopping. Its
               owner retires it as it retires a failed start: a declaration on
               the next configuration pass, which then starts a new instance,
               and an instance attached without one on the operator's Detach. *)
            Lane_addon_instance_record.fork_isolated ~sw:worker_sw (fun () ->
              let ended = c.Lane_addon_instance.await_exit () in
              if not e.Lane_addon_instance.stopping then (
                let cause = Lifecycle.Worker_failed ("worker process ended on its own: " ^ ended) in
                Lane_addon_instance.log_event e Log.Warn ~event:"exit" ~outcome:"unexpected"
                  "worker process ended unexpectedly";
                Lane_addon_instance.retire_admission e;
                e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e cause;
                Eio.Condition.broadcast e.Lane_addon_instance.changed;
                Lane_addon_instance.notify_exports m e;
                (* Persistence records the operation and stage of a failed write. *)
                Result.iter (fun () -> Lane_addon_instance_inputs.wake_dependents m e)
                  (Lane_addon_instance_record.persist m e)));
            (match c.Lane_addon_instance.host, e.Lane_addon_instance.configuration with
             | Some _, Some owner ->
                 (* A publication that changes one of this installation's add-on
                    lanes is a host event. The callback only signals. *)
                 let unsubscribes = List.filter_map (fun (output : exact_output) ->
                   match Runtime_schema.addon_lane ~declaration_id:owner.Lane_addon_retained_binding.id ~output:output.name with
                   | Ok lane ->
                       Some (Runtime_exact_output_registry.subscribe_lane_changes
                         ~lane_id:(Runtime_schema.exact_lane_key (Runtime_schema.Addon lane))
                         (fun () -> Eio_context.run_on_owner_domain (fun () -> Lane_addon_instance.wake_host e)))
                   | Error reason ->
                       Lane_addon_instance.log_event e Log.Error ~event:"start" ~outcome:"output_unavailable"
                         ("could not register exact output: " ^ reason);
                       None) e.Lane_addon_instance.package.exact_outputs in
                 Eio.Switch.on_release worker_sw (fun () -> List.iter (fun unsubscribe -> unsubscribe ()) unsubscribes)
             | Some _, None | None, (Some _ | None) -> ());
            (* Keep the initial walk owed even while the binding is pending. *)
            if Option.is_some c.Lane_addon_instance.host then Lane_addon_instance.wake_host e;
            let observe ~refresh_dependents request =
              let previous_state = e.Lane_addon_instance.state in
              if request=Lane_addon_instance.Observe_now then observing m e;
              let* sources = backend.Lane_addon_instance.acquire ~access:e.Lane_addon_instance.source_access ~store:m.Lane_addon_instance.store ~package:e.Lane_addon_instance.package ~binding:e.Lane_addon_instance.binding
                ~resolve_machine_output:(Lane_addon_instance_inputs.resolve_machine_output m ~consumer_id:e.Lane_addon_instance.instance_id)
                ~resolve_lane_output:(Lane_addon_instance_inputs.resolve_lane_output m ~access:e.Lane_addon_instance.source_access ~visibility:e.Lane_addon_instance.visibility
                  ~shared_storage:e.Lane_addon_instance.package.shared_storage ~run_id:e.Lane_addon_instance.run_id)
                ~read_browser_document:(read_browser_document ~access:e.Lane_addon_instance.source_access
                  ~visibility:e.Lane_addon_instance.visibility ~shared_storage:e.Lane_addon_instance.package.shared_storage) in
              if e.Lane_addon_instance.stopping then Ok () else
              let* fingerprint = match e.Lane_addon_instance.package.refresh_policy with
                | Source_changes -> Lane_addon_sources.refresh_fingerprint e.Lane_addon_instance.refresh_interest sources
                | Every_hint -> Ok None in
              if request=Lane_addon_instance.Refresh_sources && previous_state=Lifecycle.Attached
                && not e.Lane_addon_instance.observation_failed
                && Option.is_some fingerprint && fingerprint=e.Lane_addon_instance.last_committed_sources
              then (
                e.Lane_addon_instance.unchanged_source_refreshes <- e.Lane_addon_instance.unchanged_source_refreshes + 1;
                Ok ())
              else (
                observing m e;
                let* output = c.Lane_addon_instance.observe ~binding:e.Lane_addon_instance.binding ~sources in
                let* () = Lane_addon_instance_record.commit_output ~refresh_dependents m e ~sources output in
                e.Lane_addon_instance.last_committed_sources <- fingerprint;
                Ok ())
            in
            let publish request =
              match request with
              | Lane_addon_instance.Idle | Lane_addon_instance.Run_actions -> ()
              | Lane_addon_instance.Observe_now | Lane_addon_instance.Refresh_sources ->
                  (* Capture before I/O. A sampling reader can attach during
                     observation, even behind an ordinary intermediary. *)
                  let refresh_dependents = Host_progress.refresh_dependents e.Lane_addon_instance.host_progress in
                  let was_failed = e.Lane_addon_instance.observation_failed in
                  let previous_seq = e.Lane_addon_instance.seq in
                  (match observe ~refresh_dependents request with
                   | Ok () ->
                       if was_failed && not e.Lane_addon_instance.stopping
                          && e.Lane_addon_instance.seq > previous_seq then
                         Lane_addon_instance.log_event e Log.Info ~event:"observe" ~outcome:"recovered"
                           "observations resumed"
                   | Error message ->
                       (* A failed binding leaves the initial walk pending, so
                          there is no later publication to wake its readers. *)
                       let refresh_dependents =
                         refresh_dependents || not e.Lane_addon_instance.started in
                       Lane_addon_instance_record.failed ~refresh_dependents m e (Lifecycle.Worker_failed message);
                       e.Lane_addon_instance.observation_failed <- true;
                       if not (was_failed || e.Lane_addon_instance.stopping) then
                         Lane_addon_instance.log_event e Log.Warn ~event:"observe" ~outcome:"failed"
                           "observation failed");
                  (* A command's failure may have arrived during this read.
                     Wake readers after every attempt, including a failure. *)
                  Eio.Condition.broadcast e.Lane_addon_instance.changed
            in
            let rec loop () =
              if e.Lane_addon_instance.stopping then (
                match e.Lane_addon_instance.state with Lifecycle.Detached _ -> () | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Failed _ -> let pending = e.Lane_addon_instance.wake in
                  Eio.Promise.await pending; Lane_addon_instance.clear_wake e; loop ())
              else (
                let pending = e.Lane_addon_instance.wake in
                Eio.Promise.await pending;
                let request = e.Lane_addon_instance.pending in
                Lane_addon_instance.clear_wake e;
                if e.Lane_addon_instance.stopping then loop () else (
                  let request =
                    if e.Lane_addon_instance.started then request
                    else (
                      (* Consume the initial observation before forking the walk.
                         On failure wait for a new wake without losing the walk,
                         admitting actions, or retrying on a timer. *)
                      publish Lane_addon_instance.Observe_now;
                      if not (e.Lane_addon_instance.observation_failed || e.Lane_addon_instance.stopping) then
                        mark_started ();
                      Lane_addon_instance.Idle)
                  in
                  if e.Lane_addon_instance.started && not e.Lane_addon_instance.stopping then (
                  match Lane_addon_instance.host_decision e with
                  | Host_progress.Act ->
                    let queued = Queue.take e.Lane_addon_instance.action_queue in
                    Lane_addon_action_dispatch.perform_action m e c queued;
                    (* The package result is committed with its own output.
                       Carry forward only what this wake still owes: the next
                       queued action, or an observation request that arrived
                       beside the action. No Keeper turn waits on this queue. *)
                    let follow_up = match request, Queue.is_empty e.Lane_addon_instance.action_queue with
                      | (Lane_addon_instance.Observe_now | Lane_addon_instance.Refresh_sources), _ -> Some request
                      | (Lane_addon_instance.Run_actions | Lane_addon_instance.Idle), false -> Some Lane_addon_instance.Run_actions
                      | (Lane_addon_instance.Run_actions | Lane_addon_instance.Idle), true -> None in
                    Option.iter (fun request -> Lane_addon_instance.wake ~request e) follow_up;
                    if Option.is_some c.Lane_addon_instance.host then Lane_addon_instance.wake_host e
                  | Host_progress.Start ->
                    let batch = match e.Lane_addon_instance.package.model_access with
                      | Host_sampling -> true | Model_disabled -> false in
                    Lane_addon_instance.host_event e (Host_progress.Begin_walk batch);
                    let walk () =
                      Option.iter (Lane_addon_host_cycle.run_host_cycle m e) c.Lane_addon_instance.host;
                      Lane_addon_instance.host_event e Host_progress.Walk_ended
                    in
                    if batch then (
                      (* Preserve the single coalesced read after all queued
                         actions and walks when reading may call a model. *)
                      walk ();
                      if not e.Lane_addon_instance.stopping then Lane_addon_instance.wake e)
                    else (
                      (* One child owns the complete walk. The worker switch
                         joins it on retirement. Only this loop commits rows. *)
                      Eio.Fiber.fork ~sw:worker_sw walk;
                      if not e.Lane_addon_instance.stopping then publish request)
                  | Host_progress.Publish next ->
                    (* Consume before I/O. A result arriving during this read
                       schedules a further read even when the walk is busy. *)
                    Lane_addon_instance.set_host_progress e next;
                    publish Lane_addon_instance.Observe_now
                  | Host_progress.Wait -> publish request);
                  Lane_addon_instance_inputs.resume_captures m e;
                  loop ()))
            in loop ());
    with
    | Lane_addon_instance.Worker_detached -> ()
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
        Lane_addon_instance_record.failed m e (Lifecycle.Worker_failed (Printexc.to_string exn));
        Lane_addon_instance.log_event e Log.Warn ~event:"run" ~outcome:"failed"
          ("worker loop raised " ^ Printexc.exn_slot_name exn)
    in
    match work () with
    | () -> e.Lane_addon_instance.running <- false; e.Lane_addon_instance.cancel_worker <- None;
        Eio.Cancel.protect (fun () -> Lane_addon_action_dispatch.finalize_actions m e);
        if e.Lane_addon_instance.stopping && not (Lane_addon_instance.is_detached e.Lane_addon_instance.state) then stop_entry ~sw ~backend m e;
        Eio.Condition.broadcast e.Lane_addon_instance.changed;
        Lane_addon_instance_record.release_detached m e
    | exception exn -> e.Lane_addon_instance.running <- false; e.Lane_addon_instance.cancel_worker <- None;
        Eio.Cancel.protect (fun () -> Lane_addon_action_dispatch.finalize_actions m e);
        Eio.Condition.broadcast e.Lane_addon_instance.changed;
        Lane_addon_instance_record.release_detached m e; raise exn)
