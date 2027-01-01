open Lane_addon_types
module Host_progress = Lane_host_progress_laws
module Lifecycle = Lane_addon_lifecycle
module String_set = Set.Make (String)
open Result.Syntax

let validate_connection m ~run_id ~configuration_id ~binding =
  let* input_installations = Lane_addon_sources.dependencies binding in
  let graph = Lane_addon_instance.entries m |> List.filter_map (fun e -> match e.Lane_addon_instance.configuration with
    | Some o when not e.Lane_addon_instance.stopping && e.Lane_addon_instance.run_id = run_id -> Some (o.Lane_addon_retained_binding.id, e.Lane_addon_instance.input_installations)
    | _ -> None) in
  let graph = List.to_seq graph |> Hashtbl.of_seq in
  Hashtbl.replace graph configuration_id input_installations;
  let complete = Hashtbl.create (Hashtbl.length graph) in
  let rec visit trail id =
    if Hashtbl.mem complete id then Ok ()
    else if List.mem id trail then Error ("cyclic lane_output connection: " ^ String.concat " -> " (List.rev (id :: trail)))
    else match Hashtbl.find_opt graph id with
      | None -> Ok () (* An unavailable upstream has no active dependency edges. *)
      | Some dependencies ->
          let* () = Masc_result_list.iter (visit (id :: trail)) dependencies in
          Hashtbl.add complete id ();
          Ok () in
  let* () = visit [] configuration_id in
  Ok input_installations

let validate_live_connections m candidate =
  let nodes = candidate :: List.filter (fun (e : Lane_addon_instance.entry) -> not e.Lane_addon_instance.stopping) (Lane_addon_instance.entries m) in
  let complete = Hashtbl.create (List.length nodes) in
  let rec visit trail (node : Lane_addon_instance.entry) =
    if List.mem node.Lane_addon_instance.instance_id trail then Error "cyclic Lane source connection, including implicit machine inputs"
    else if Hashtbl.mem complete node.Lane_addon_instance.instance_id then Ok ()
    else
      let* () = List.fold_left (fun result producer ->
        let* () = result in
        if Lane_addon_instance_inputs.depends_on ~consumer:node ~producer then visit (node.Lane_addon_instance.instance_id::trail) producer else Ok ())
        (Ok ()) nodes in
      Hashtbl.add complete node.Lane_addon_instance.instance_id (); Ok () in
  List.fold_left (fun result node -> let* () = result in visit [] node) (Ok ()) nodes

(* A restart leaves one line when it is asked for and one when a pass stops the
   worker for it. The settled stop and the replacement's attach have their own. *)
type restart_step = Restart_requested | Restart_stopping
let log_restart (e : Lane_addon_instance.entry) step =
  let outcome, text = match step with
    | Restart_requested -> "requested", "restart requested"
    | Restart_stopping -> "stopping", "stopping for a requested restart" in
  Lane_addon_instance.log_event e Log.Info ~event:"restart" ~outcome text

let package_ready m ~package =
  (Lane_addon_worker_backend.backend ~store:m.Lane_addon_instance.store ~artifact_store:m.Lane_addon_instance.artifact_store ~base_path:m.Lane_addon_instance.base_path ()).Lane_addon_instance.package_ready ~package

let attach_live_entry ~sw m ~run_id ~package ~binding ~configuration ~webhook_actions ~webhook_outputs ~source_access ~visibility ~max_exact_in_flight ~caller_opened =
  let* () =
    if package.shared_storage && not (visibility = Lane_addon_visibility.Operator_only && Lane_addon_operator_authority.operator_owned ~configuration ~source_access)
    then Error "shared storage requires an operator-only declaration with operator_authority = true"
    else Ok ()
  in
  (* An image that is not on the host is not a worker that failed. Creating one
     would fail the same way on every attempt and leave an instance behind each
     time (#37897). Every caller looks first, so a declaration and a direct
     Attach both stop before an instance exists. *)
  let* () = package_ready m ~package in
  (* Record grants are checked before an instance exists (RFC operator-quiz
     §4.5): only an operator-owned declaration may hold them. *)
  let* grants =
    Lane_addon_records.grants ~operator_owned:(Lane_addon_operator_authority.operator_owned ~configuration ~source_access) binding in
  let* delivery_origin = match configuration, package.state_storage with
    | None, _ -> Ok None
    | Some owner, Ephemeral -> Ok (Some owner.Lane_addon_retained_binding.source_path)
    | Some owner, Persistent ->
        let* reading = Lane_addon_inventory.read_retained_bindings m in
        let* () = match Lane_addon_retained_binding.blocking_faults ~id:owner.Lane_addon_retained_binding.id ~source_path:owner.Lane_addon_retained_binding.source_path reading.Lane_addon_retained_binding.faults with
          | [] -> Ok ()
          | _ :: _ -> Error "Persistent state cannot be checked while this installation has unreadable retained bindings" in
        let* () = Lane_addon_binding_visibility.preserve_state_owner ~configuration ~visibility ~package
          (List.map (fun (binding : Lane_addon_retained_binding.retained_binding) -> `Assoc binding.Lane_addon_retained_binding.binding_fields) reading.Lane_addon_retained_binding.readable
           @ Lane_addon_retained_binding.terminal_fault_records ~id:owner.Lane_addon_retained_binding.id ~source_path:owner.Lane_addon_retained_binding.source_path reading.Lane_addon_retained_binding.faults) in
        Lane_addon_retained_binding.delivery_origin owner reading.readable |> Result.map Option.some in
  let* refresh_interest = Lane_addon_sources.refresh_interest binding in
  let* input_installations = match configuration with
    | None -> Lane_addon_sources.dependencies binding
    | Some owner -> validate_connection m ~run_id ~configuration_id:owner.Lane_addon_retained_binding.id ~binding in
  let promise, resolver = Eio.Promise.create () in
  let e = { Lane_addon_instance.instance_id = Random_id.uuid_v7 (); run_id; package; binding;
    state = Lifecycle.Attached; authority = None; resolved_image = None; seq = 0; output = {rows=[];coverage=[]}; held = None; connection = None;
    export_activity = Lane_addon_instance.Taking_calls 0;
    stopping = false; cleanup_running = false; changed = Eio.Condition.create (); wake = promise; resolver; pending = Lane_addon_instance.Idle;
    refresh_interest; source_access; visibility; caller_opened; last_committed_sources=None; unchanged_source_refreshes=0;
    running = true; started = false; active_tool_calls = 0; deferred_captures = String_set.empty;
    persistence_mutex = Eio.Mutex.create (); coalesced_wakes = 0;
    observation_failed = false;
    webhook_actions; action_queue = Queue.create (); schedule_waiters = Queue.create (); current_action = None;
    host_progress = Host_progress.Quiet; host_status = { Lane_addon_instance.cycles = 0; waiting = []; preparing = false;
      omitted_waits = false; exact_waiting = []; observed_at = None; issue = None;
      rechecked = Hashtbl.create 4 };
    host_cycle_resolved_asks = None; host_listing = Lane_addon_instance.From_start;
    cancel_worker = None; cancel_exact = Hashtbl.create 4;
    exact_rings = Lane_addon_exact_rings.create (); max_exact_in_flight; configuration; delivery_origin;
    restart_request = None;
    input_installations; webhook_outputs } in
  let* () = validate_live_connections m e in
  (* Construction only validates the registered host boundary. backend.start
     constructs the callback that the worker's own fiber runs. *)
  let* _prepared = Lane_addon_worker_backend.prepare_sampling_handler ~store:m.Lane_addon_instance.store
    ~instance_id:e.Lane_addon_instance.instance_id ~package ~binding in
  let* () = Lane_addon_instance_record.persist ~attaching:true m e in
  Hashtbl.add m.Lane_addon_instance.entries e.Lane_addon_instance.instance_id e;
  Lane_addon_instance.log_event e Log.Info ~event:"attach" ~outcome:"attached"
    (match configuration with
     | Some owner -> "attached for installation " ^ owner.Lane_addon_retained_binding.id
     | None -> "attached manually");
  Lane_addon_instance.wake e;
  Lane_addon_instance_run.run ~sw ~has_record_grants:(not (List.is_empty grants))
    ~read_browser_document:(Lane_addon_browser_service.read_browser_document m)
    (Lane_addon_worker_backend.backend ~store:m.Lane_addon_instance.store ~artifact_store:m.Lane_addon_instance.artifact_store ~base_path:m.Lane_addon_instance.base_path ()) m e;
  Ok e
let attach_entry ~sw m ~run_id ~package ~binding ~configuration ~webhook_actions ~webhook_outputs ~source_access ~visibility ~max_exact_in_flight =
  attach_live_entry ~sw m ~run_id ~package ~binding ~configuration ~webhook_actions ~webhook_outputs ~source_access ~visibility ~max_exact_in_flight
    ~caller_opened:false
  |> Result.map Lane_addon_instance.entry_json

let detach_entry ?(mode = Lane_addon_instance.Immediate) ~sw m e =
  (match e.Lane_addon_instance.state with
   | Lifecycle.Detached _ -> ()
   | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Failed _ ->
    let earlier = match e.Lane_addon_instance.state with
      | Lifecycle.Failed failed | Lifecycle.Detaching (Some failed) -> Some failed
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _ -> None in
    Lane_addon_instance.retire_admission ~mode e;
    e.Lane_addon_instance.state <- Lifecycle.Detaching earlier; Lane_addon_instance.notify_exports m e; Lane_addon_instance.wake e;
    Lane_addon_instance_inputs.wake_dependents m e;
    Lane_addon_instance_run.stop_entry ~sw ~backend:(Lane_addon_worker_backend.backend ~store:m.Lane_addon_instance.store ~artifact_store:m.Lane_addon_instance.artifact_store ~base_path:m.Lane_addon_instance.base_path ()) m e);
  let* () = Lane_addon_instance_record.persist m e in Ok (Lane_addon_instance.entry_json e)
