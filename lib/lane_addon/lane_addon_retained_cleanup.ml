open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

type cleanup_writer = store:Lane_addon_store.t -> instance_id:string -> Yojson.Safe.t option -> (unit,string) result
let cleanup_writer_key : cleanup_writer Eio.Fiber.key = Eio.Fiber.create_key ()
let default_cleanup_writer ~store ~instance_id = function
  | None -> Lane_addon_store.remove_binding store ~instance_id
  | Some json -> Lane_addon_store.save_binding store ~instance_id json
let log_retained ~installation_id ~id level ~event ~outcome message =
  Log.LaneAddon.emit level
    ~details:(`Assoc ["event", `String event; "outcome", `String outcome;
                     "installation_id", `String installation_id; "instance_id", `String id])
    (Printf.sprintf "instance %s: %s" id message)

let publish_cleanup m ~id ~writer ~attempt publication =
  Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Publishing_cleanup publication);
  let persisted =
    try Lane_addon_instance.offload (fun () -> writer ~store:m.Lane_addon_instance.store ~instance_id:id publication.Lane_addon_instance.terminal) with
    | Eio.Cancel.Cancelled _ as exn ->
        Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_commit_failed (publication,"publication cancelled"));
        raise exn
    | exn -> Error (Printexc.to_string exn) in
  match persisted with
  | Ok () ->
      Hashtbl.remove m.Lane_addon_instance.recovering id;
      Lane_addon_instance_record.notify_retained m ~instance_id:id publication.Lane_addon_instance.fields;
      if Lane_addon_instance.is_detached publication.Lane_addon_instance.terminal_state then m.Lane_addon_instance.configuration_nudge ();
      Ok publication.Lane_addon_instance.terminal_state
  | Error message ->
      (* Keep the owner even after rename/unlink. The next maintenance beat
         retries only publication: successful resource release is not replayed. *)
      Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_commit_failed (publication,message));
      (* A failed write remains the same obligation on each maintenance beat. *)
      (match attempt with
       | `Retry -> ()
       | `Initial installation_id ->
           log_retained ~installation_id ~id Log.Error ~event:"cleanup" ~outcome:"persistence_failed"
             "the recovered cleanup result could not be saved");
      Error message
let fork_recovery ~sw m ~id ~on_failure work =
  (* Cancellation can occur while scheduling, before the child starts. Keep
     the same retry obligation as a cancellation inside its work. *)
  try Lane_addon_instance_record.fork_isolated ~sw work with
  | Eio.Cancel.Cancelled _ as exn ->
      Hashtbl.replace m.Lane_addon_instance.recovering id (on_failure (Printexc.to_string exn)); raise exn
  | exn -> Hashtbl.replace m.Lane_addon_instance.recovering id (on_failure (Printexc.to_string exn)); raise exn
(* What a retained record's cleanup came to by the time the call returned. *)
type detach_outcome =
  | Already_detached
  | In_progress  (* another cleanup of this record is still running *)
  | Started      (* forked; its result is published later *)
  | Finished of Lifecycle.state

(* A caller waiting to remove a declaration needs the acknowledgement of the
   write as well as the release. Background failures stay in [recovering]. *)
let run_recovery ~sw ~wait m ~id ~on_failure work =
  if wait then
    try
      match work () with
      | Ok state -> Ok (Finished state)
      | Error detail -> Error ("Could not confirm saving the cleanup result. Inspect the current declaration before retrying. " ^ detail)
    with exn ->
      (* An exception after release must not turn a pending write back into a
         request to stop the same resource again. *)
      (match Hashtbl.find_opt m.Lane_addon_instance.recovering id with
       | Some (Lane_addon_instance.Cleaning _ | Lane_addon_instance.Publishing_cleanup _) ->
           Hashtbl.replace m.Lane_addon_instance.recovering id (on_failure (Printexc.to_string exn))
       | None | Some (Lane_addon_instance.Cleanup_commit_failed _ | Lane_addon_instance.Cleanup_request_failed _
                    | Lane_addon_instance.Cleanup_unconfirmed _) -> ());
      raise exn
  else (
    fork_recovery ~sw m ~id ~on_failure (fun () -> ignore (work () : (Lifecycle.state, string) result));
    Ok Started)

let historical_detach ~sw ?(wait = false) m (binding : Lane_addon_retained_binding.retained_binding) =
  let fields = binding.Lane_addon_retained_binding.binding_fields in
  let id = binding.Lane_addon_retained_binding.instance_id in
  let* previous = Lane_addon_retained_binding.lifecycle_of_fields fields in
  let writer = Option.value ~default:default_cleanup_writer (Eio.Fiber.get cleanup_writer_key) in
  match Hashtbl.find_opt m.Lane_addon_instance.recovering id with
  | Some (Lane_addon_instance.Cleaning _ | Lane_addon_instance.Publishing_cleanup _) ->
      Ok In_progress
  | Some (Lane_addon_instance.Cleanup_commit_failed (publication,_)) ->
      Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Publishing_cleanup publication);
      run_recovery ~sw ~wait m ~id ~on_failure:(fun detail -> Lane_addon_instance.Cleanup_commit_failed (publication,detail))
        (fun () -> publish_cleanup m ~id ~writer ~attempt:`Retry publication)
  | None when Lane_addon_instance.is_detached previous -> Ok Already_detached
  | None | Some (Lane_addon_instance.Cleanup_request_failed _ | Lane_addon_instance.Cleanup_unconfirmed _) ->
    let* authority,resource = Lane_addon_retained_binding.retained_execution fields in
    let* package = match List.assoc_opt "package" fields with
      | Some json -> Lane_addon_json.object_ json | None -> Error "missing persisted package" in
    let run_id = binding.Lane_addon_retained_binding.run_id in
    let* retained_runtime = Lane_addon_retained_binding.retained_runtime package in
    let* package_id = Lane_addon_json.text package "id" in
    let* package_revision = Lane_addon_json.text package "revision" in
    let configuration = binding.Lane_addon_retained_binding.binding_owner in
    let installation_id = Lane_addon_instance.name_installation ~instance_id:id configuration in
    let* state_storage = match List.assoc_opt "state_storage" package with
      | None | Some (`String "ephemeral") -> Ok Ephemeral
      | Some (`String "persistent") -> Ok Persistent
      | Some _ -> Error "invalid retained state storage" in
    let* state_owner = Lane_addon_instance.state_owner_for ~store:m.Lane_addon_instance.store ~instance_id:id ~package_id
        ~configuration state_storage in
    let* () = match authority,retained_runtime with
      | None,_ -> Ok ()
      | Some (Lifecycle.Container_authority owned),Some runtime when owned.runtime=runtime -> Ok ()
      | Some (Lifecycle.Native_admission owned),None ->
          if owned.installation_id=installation_id then Ok () else Error "native installation authority mismatch"
      | Some (Lifecycle.Container_authority _ | Lifecycle.Native_admission _),(None | Some _) ->
          Error "retained execution authority differs from package runtime" in
    let detaching = Lane_addon_retained_binding.replace_state fields (Lifecycle.Detaching (Lane_addon_retained_binding.failed_in fields)) in
    Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleaning fields);
    let intent =
      try Lane_addon_instance.offload (fun () -> Lane_addon_store.save_binding m.Lane_addon_instance.store ~instance_id:id detaching) with
      | Eio.Cancel.Cancelled _ as exn ->
          Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_request_failed (fields,"publication cancelled"));
          raise exn
      | exn -> Error (Printexc.to_string exn) in
    let* () = match intent with
      | Ok () -> Lane_addon_instance_record.notify_retained m ~instance_id:id fields; Ok ()
      | Error message -> Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_request_failed (fields,message)); Error message in
    let backend = Lane_addon_worker_backend.backend ~store:m.Lane_addon_instance.store ~artifact_store:m.Lane_addon_instance.artifact_store ~base_path:m.Lane_addon_instance.base_path () in
    run_recovery ~sw ~wait m ~id ~on_failure:(fun detail -> Lane_addon_instance.Cleanup_unconfirmed (fields,detail)) (fun () ->
      let result = match authority with
        | None -> Lane_addon_instance_run.check_release ~instance_id:id ~authority ~resource Lifecycle.Never_created
        | Some owner ->
            (try backend.Lane_addon_instance.recover_stop ~state_owner ~instance_id:id ~authority:owner ~resource with
             | Eio.Cancel.Cancelled _ as exn ->
                 Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_unconfirmed (fields,"cleanup cancelled before its result was confirmed"));raise exn
             | exn -> Error (Lifecycle.Cleanup_unconfirmed (Printexc.to_string exn)))
            |> fun result -> let* release = result in Lane_addon_instance_run.check_release ~instance_id:id ~authority ~resource release in
      let state = match result with
        | Ok release -> Lifecycle.Detached release | Error failure -> Lane_addon_retained_binding.failed_after fields failure in
      let terminal =
        if Lane_addon_instance.leaves_no_record ~seq:binding.Lane_addon_retained_binding.committed ~resource state
        then None else Some (Lane_addon_retained_binding.replace_state fields state) in
      let publication = {fields;terminal;Lane_addon_instance.terminal_state=state} in
      (* Event publication can yield. The cleanup result already exists, so
         preserve its storage obligation before reporting the resource event. *)
      Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Publishing_cleanup publication);
      (try
         (* A log call that raises is a publication failure like the rest of
            this block: the obligation is kept and the next beat retries it. *)
         Lane_addon_instance_run.log_cleanup ~configuration ~package_id ~run_id ~instance_id:id result;
         Lane_addon_resource_events.publish
           (match result with
            | Ok _ -> Lane_addon_resource_events.Release_confirmed
            | Error _ -> Lane_addon_resource_events.Release_incomplete)
           { instance_id = id; run_id; package_id; package_revision;
             resource;
             detail = (match result with Ok _ -> None | Error failure -> Some (Lifecycle.failure_detail failure)) };
         publish_cleanup m ~id ~writer ~attempt:(`Initial installation_id) publication
       with
       | Eio.Cancel.Cancelled _ as exn ->
           Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_commit_failed (publication,"result publication cancelled"));
           raise exn
       | exn ->
           Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_commit_failed (publication,Printexc.to_string exn));
           raise exn))
(* The operator takes over the resources of a native instance whose cleanup
   could not be confirmed. The host
   still confirms what it can observe, in [native_retain]. What it cannot
   observe, an allocation's contents, is not inferred: the
   record says the operator took it over, and the declaration may start a new
   instance. A refusal changes nothing. *)
let retain_unconfirmed m args =
  let* id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in
  let refused detail = Error (Lane_addon_operation.Request_rejected detail) in
  Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
    if Hashtbl.mem m.Lane_addon_instance.entries id then
      refused "this Lane instance is still held by this server process; use Detach"
    else
    let previous = Hashtbl.find_opt m.Lane_addon_instance.recovering id in
    match previous with
    | Some (Lane_addon_instance.Cleaning _ | Lane_addon_instance.Publishing_cleanup _ | Lane_addon_instance.Cleanup_commit_failed _) ->
        refused "cleanup of this instance is in progress; repeat once it ends"
    | None | Some (Lane_addon_instance.Cleanup_request_failed _ | Lane_addon_instance.Cleanup_unconfirmed _) ->
    let* binding = Lane_addon_inventory.persisted_binding m id in
    let fields = binding.Lane_addon_retained_binding.binding_fields in
    let* state = Lane_addon_operation.runtime_result (Lane_addon_retained_binding.lifecycle_of_fields fields) in
    let* () = match state with
      | Lifecycle.Failed {cause = Lifecycle.Cleanup_unconfirmed _; _} -> Ok ()
      | Lifecycle.Failed {cause = (Lifecycle.Engine_unreachable _ | Engine_mismatch _ | Slot_foreign _
          | Slot_predecessor_unremovable _ | Worker_failed _ | Persistence_failed _ | Previous_process
          | Effect_outcome_unknown _); _}
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ ->
          refused "only a failed instance whose cleanup was not confirmed can be retained" in
    let* authority,resource = Lane_addon_operation.runtime_result (Lane_addon_retained_binding.retained_execution fields) in
    let* installation_id = match authority with
      | Some (Lifecycle.Native_admission {installation_id}) -> Ok installation_id
      | None | Some (Lifecycle.Container_authority _) ->
          refused "only a native instance can be retained; a container's engine confirms its absence" in
    let expected = Lane_addon_instance.name_installation ~instance_id:id
        binding.Lane_addon_retained_binding.binding_owner in
    let* () = if installation_id = expected then Ok ()
      else Error (Lane_addon_operation.Runtime_failed "native installation authority mismatch") in
    (* Checked before anything is written: [native_retain] answers with this
       exact installation and incarnation. *)
    let* (_ : Lifecycle.release) =
      Lane_addon_instance_run.check_release ~instance_id:id ~authority ~resource (Lifecycle.Native_retained {installation_id;instance_id=id})
      |> Result.map_error (fun failure -> Lane_addon_operation.Request_rejected (Lifecycle.failure_detail failure)) in
    let restore () = match previous with
      | None -> Hashtbl.remove m.Lane_addon_instance.recovering id
      | Some recovery -> Hashtbl.replace m.Lane_addon_instance.recovering id recovery in
    Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleaning fields);
    let retained = try Lane_addon_native_claim.native_retain ~store:m.Lane_addon_instance.store ~installation_id ~instance_id:id with
      | Eio.Cancel.Cancelled _ as exn -> restore (); raise exn
      | exn -> Error (Browser_addon_socket.Retained_record_unconfirmed (Printexc.to_string exn)) in
    match retained with
    | Error (Browser_addon_socket.Retain_refused detail) ->
        restore (); refused ("the host could not confirm what it observes: " ^ detail)
    | Error (Browser_addon_socket.Retained_record_unconfirmed detail) ->
        (* The binding still says Failed, so the next cleanup pass reads the
           acquisition record and records whatever it finds. *)
        restore ();
        Error (Lane_addon_operation.Runtime_failed ("the retained record was not confirmed written; the allocation may already be retained, and the next cleanup pass records this instance from what it finds: " ^ detail))
    | Ok release ->
    (* [native_release] names the installation and incarnation checked above;
       a mismatch here would follow a write, so it is never a refusal. *)
    match Lane_addon_instance_run.check_release ~instance_id:id ~authority ~resource release with
    | Error failure ->
        restore ();
        Error (Lane_addon_operation.Runtime_failed ("the allocation was answered for, but its release does not match the retained authority: "
          ^ Lifecycle.failure_detail failure))
    | Ok release ->
        let state = Lifecycle.Detached release in
        let terminal = Lane_addon_retained_binding.replace_state fields state in
        let publication = {fields; Lane_addon_instance.terminal = Some terminal; Lane_addon_instance.terminal_state = state} in
        let writer = Option.value ~default:default_cleanup_writer (Eio.Fiber.get cleanup_writer_key) in
        (* The release already holds. As in [historical_detach], a raising log
           call is a publication failure: the next maintenance beat retries
           only the publication. *)
        let published = try
           let level, outcome, message = match release with
             | Lifecycle.Native_retained _ ->
                 Log.Warn, "retained", "the operator kept the remaining resources"
             | Lifecycle.Native_released _ | Lifecycle.Never_created | Lifecycle.Released _ ->
                 Log.Info, "released", "the requested resources were already released"
           in
           log_retained ~installation_id ~id level ~event:"retain" ~outcome message;
           publish_cleanup m ~id ~writer ~attempt:(`Initial installation_id) publication
         with
         | Eio.Cancel.Cancelled _ as exn ->
             Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_commit_failed (publication,"retain publication cancelled"));
             raise exn
         | exn ->
             let detail = Printexc.to_string exn in
             Hashtbl.replace m.Lane_addon_instance.recovering id (Lane_addon_instance.Cleanup_commit_failed (publication,detail));
             Error detail in
        match published with
        | Ok _ -> Ok terminal
        | Error detail ->
            Error (Lane_addon_operation.Runtime_failed ("retained, but the record was not saved; the next maintenance pass saves it: " ^ detail)))
