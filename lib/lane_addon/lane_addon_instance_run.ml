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

(* One LaneAddon line when an instance's release is confirmed, whatever asked
   for the Detach: a removed or disabled declaration, the operator, or server
   shutdown. A cleanup that is not confirmed is [log_cleanup_failure]. *)
let log_detached ~(configuration : Lane_addon_retained_binding.configuration_owner option) ~package_id ~run_id ~instance_id =
  Log.LaneAddon.emit Log.Info
    ~details:(`Assoc [
      "event", `String "detach";
      "outcome", `String "detached";
      "installation_id", Lane_addon_instance.installation_field configuration;
      "instance_id", `String instance_id;
      "package_id", `String package_id;
      "run_id", `String run_id ])
    (Printf.sprintf "detached %s instance %s%s" package_id instance_id
       (match configuration with
        | Some owner -> " for installation " ^ owner.Lane_addon_retained_binding.id
        | None -> " attached by manual Attach"))

(* Attach has already logged this instance as attached, so a start that fails
   needs its own line, in the module where that one is read. *)
let log_not_started (e : Lane_addon_instance.entry) failure =
  let reason = Lifecycle.failure_to_string failure in
  Log.LaneAddon.emit Log.Warn
    ~details:(`Assoc [
      "event", `String "start";
      "outcome", `String "failed";
      "installation_id", Lane_addon_instance.installation_field e.Lane_addon_instance.configuration;
      "instance_id", `String e.Lane_addon_instance.instance_id;
      "package_id", `String e.Lane_addon_instance.package.id;
      "run_id", `String e.Lane_addon_instance.run_id;
      "reason", `String reason ])
    (Printf.sprintf "%s instance %s did not start: %s" e.Lane_addon_instance.package.id e.Lane_addon_instance.instance_id reason)

let log_cleanup_failure instance_id package_id resource failure =
  Log.Misc.warn "Lane Add-on cleanup was not confirmed for instance %s (package %s, resource %s): %s"
    instance_id package_id (Option.fold ~none:"none" ~some:Lifecycle.resource_to_string resource) (Lifecycle.failure_to_string failure)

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
              let result = try stop () with
                | Eio.Cancel.Cancelled _ as exn -> raise exn
                | exn -> Error (Lifecycle.Cleanup_unconfirmed (Printexc.to_string exn)) in
              (match result with
               | Ok release ->
                   (match check_release ~instance_id:e.Lane_addon_instance.instance_id ~authority:e.Lane_addon_instance.authority ~resource release with
                    | Ok release ->
                        let already_detached = Lane_addon_instance.is_detached e.Lane_addon_instance.state in
                        e.Lane_addon_instance.state <- Lifecycle.Detached release; Lane_addon_instance.wake e;
                        Option.iter (fun cancel -> cancel ()) e.Lane_addon_instance.cancel_worker;
                        (* start-hang can run stop twice; the release is announced
                           once, at the transition into Detached. *)
                        if not already_detached then (
                          log_detached ~configuration:e.Lane_addon_instance.configuration ~package_id:e.Lane_addon_instance.package.id
                            ~run_id:e.Lane_addon_instance.run_id ~instance_id:e.Lane_addon_instance.instance_id;
                          Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Release_confirmed e
                            resource None)
                    | Error failure ->
                        e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e failure;
                        log_cleanup_failure e.Lane_addon_instance.instance_id e.Lane_addon_instance.package.id resource failure;
                        Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Release_incomplete e
                          resource (Some (Lifecycle.failure_detail failure)))
               | Error failure ->
                   e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e failure;
                   log_cleanup_failure e.Lane_addon_instance.instance_id e.Lane_addon_instance.package.id resource failure;
                   Lane_addon_instance_record.publish_resource Lane_addon_resource_events.Release_incomplete e
                     resource (Some (Lifecycle.failure_detail failure)));
              (match Lane_addon_instance_record.persist m e with Ok () -> () | Error message ->
                e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e (Lifecycle.Persistence_failed ("cleanup state persistence: " ^ message)));
              Lane_addon_instance_inputs.wake_dependents m e)
           with
           | () -> ()
           | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
           | exception exn ->
               Log.Misc.error "Lane Add-on cleanup of instance %s raised after its verdict: %s"
                 e.Lane_addon_instance.instance_id (Printexc.to_string exn));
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

let run ~sw ~read_browser_document backend m e =
  Lane_addon_instance_record.fork_isolated ~sw (fun () ->
    let work () = try
      Eio.Switch.run (fun worker_sw ->
        e.Lane_addon_instance.cancel_worker <- Some (fun () -> Eio.Switch.fail worker_sw Lane_addon_instance.Worker_detached);
        let installation_id = Lane_addon_instance.installation_name e in
        let export_owner =
          Lane_addon_tool_export.naming_reads
            (Lane_addon_tool_export.create_owner ~installation_id ~package_id:e.Lane_addon_instance.package.id
              ~instance_id:e.Lane_addon_instance.instance_id)
            ~operator_owned:(Lane_addon_operator_authority.operator_owned
              ~configuration:e.Lane_addon_instance.configuration ~source_access:e.Lane_addon_instance.source_access)
            ~read_tools:e.Lane_addon_instance.package.read_tools in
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
              log_not_started e failure;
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
            e.Lane_addon_instance.connection <- Some {export_owner;Lane_addon_instance.worker=c}; e.Lane_addon_instance.started <- true;
            Eio.Condition.broadcast e.Lane_addon_instance.changed;
            Lane_addon_instance.notify_exports m e;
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
                Log.Misc.warn "Lane Add-on instance %s (package %s): %s" e.Lane_addon_instance.instance_id e.Lane_addon_instance.package.id
                  (Lifecycle.failure_to_string cause);
                Lane_addon_instance.retire_admission e;
                e.Lane_addon_instance.state <- Lane_addon_instance.fail_state e cause;
                Eio.Condition.broadcast e.Lane_addon_instance.changed;
                Lane_addon_instance.notify_exports m e;
                (match Lane_addon_instance_record.persist m e with Ok () -> Lane_addon_instance_inputs.wake_dependents m e | Error detail ->
                  Log.Misc.error "Lane Add-on instance %s exit state persistence: %s" e.Lane_addon_instance.instance_id detail)));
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
                   | Error detail ->
                       Log.Misc.error "Lane Add-on %s cannot own exact output %s: %s" owner.Lane_addon_retained_binding.id output.name detail;
                       None) e.Lane_addon_instance.package.exact_outputs in
                 Eio.Switch.on_release worker_sw (fun () -> List.iter (fun unsubscribe -> unsubscribe ()) unsubscribes)
             | Some _, None | None, (Some _ | None) -> ());
            (* A worker that finished initializing is the first host event. *)
            if Option.is_some c.Lane_addon_instance.host then Lane_addon_instance.wake_host e;
            let observe ~refresh_dependents request =
              let previous_state = e.Lane_addon_instance.state in
              e.Lane_addon_instance.observation_failed <- false;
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
                  (match observe ~refresh_dependents request with
                   | Ok () -> ()
                   | Error message ->
                       Lane_addon_instance_record.failed ~refresh_dependents m e (Lifecycle.Worker_failed message);
                       e.Lane_addon_instance.observation_failed <- true);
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
                  (match Lane_addon_instance.host_decision e with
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
    | exn -> Lane_addon_instance_record.failed m e (Lifecycle.Worker_failed (Printexc.to_string exn))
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
