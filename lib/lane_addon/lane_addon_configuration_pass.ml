open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

(* Why the privacy owner of a declaration's document was not settled.
   [Records_unsettled] and [Owner_write_failed] are faults of what the server
   already holds. [Connection_unresolved] is the connection the declaration
   asks for resolving to no read visibility: an upstream with no declaration,
   a cycle, a webhook that carries another Keeper's identity than the one the
   binding reads as. *)
type document_owner_fault =
  | Records_unsettled of string
  | Connection_unresolved of string
  | Owner_write_failed of string
let document_owner_fault_message = function
  | Records_unsettled message | Connection_unresolved message | Owner_write_failed message -> message

let retain_configured_document_owner m (d : Lane_addon_config.declaration) visibility =
  match visibility with
  | Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only -> Lane_addon_instance.offload (fun () ->
      Lane_addon_document_owner.revoke ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~source_path:d.source_path)
  | Lane_addon_visibility.Keeper_only keeper -> Lane_addon_instance.offload (fun () ->
      let* document = Lane_addon_declaration.read ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory:(Filename.dirname d.source_path)
        ~source_path:d.source_path |> Result.map_error (fun error -> error.Lane_addon_declaration.message) in
      if document.desired_revision <> Some d.revision
      then Error "declaration changed before ownership admission"
      else Lane_addon_document_owner.assign ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~source_path:d.source_path
        ~keeper ~source_revision:document.source_revision)

let configuration_event_packages m previous (current : Lane_addon_instance.configuration_reading) =
  let packages (reading : Lane_addon_instance.configuration_reading)=
    List.map (fun (d : Lane_addon_config.declaration) -> d.package.id) reading.Lane_addon_instance.snapshot.declarations in
  let candidates=packages current @ (match previous with None -> [] | Some reading -> packages reading)
    @ List.map (fun (e : Lane_addon_instance.entry) -> e.Lane_addon_instance.package.id) (Lane_addon_instance.entries m) |> List.sort_uniq String.compare in
  let identity package_id (reading : Lane_addon_instance.configuration_reading) =
    reading.Lane_addon_instance.directory,reading.Lane_addon_instance.snapshot.complete,
    List.filter_map (fun (d : Lane_addon_config.declaration) ->
      if d.package.id=package_id then Some (d.id,d.source_path,d.source_revision,d.revision,d.enabled) else None)
      reading.Lane_addon_instance.snapshot.declarations in
  List.filter (fun package_id -> match previous with
    | None -> true | Some before -> identity package_id before <> identity package_id current) candidates
(* Whether the reasons a declaration was not applied changed, the load's own
   refusals included: the Add-ons screen shows them beside the declarations.
   Before the first reading it has none to show. *)
let configuration_notices_changed previous (current : Lane_addon_instance.configuration_reading) =
  match previous with
  | None -> true
  | Some (before : Lane_addon_instance.configuration_reading) ->
      before.Lane_addon_instance.issues <> current.Lane_addon_instance.issues
(* Whether a worker already has the ports that the declared webhooks use. That
   is all a worker depends on in them: the host reads a connection's key,
   identity and address from the current declaration for each delivery. *)
let has_declared_webhook_ports (e : Lane_addon_instance.entry) (d : Lane_addon_config.declaration) =
  List.equal String.equal e.webhook_outputs (Lane_webhook_config.inbound_output_ids d.webhooks)
  && List.equal String.equal e.webhook_actions (Lane_webhook_config.outbound_action_ids d.webhooks)

(* Publishing another copy of the same native package changes the resolved
   directory in the declaration revision. Never extend the old lifetime
   across a change of authority, binding, webhook ports, or execution
   contract. *)
let retirement_for_update (e : Lane_addon_instance.entry)
    (d : Lane_addon_config.declaration) ~visibility ~reads_as =
  (* If publication was rolled back before the worker answered, admission
     stays closed. Keep the original deadline and finish the reply. *)
  let already_waiting = match e.export_activity with
    | Finishing_calls _ -> true
    | Taking_calls _ | Calls_closed -> false in
  match e.configuration, e.package.execution, e.package.worker_service with
  | Some owner, Host_process _, Mcp_tools
    when owner.source_path = d.source_path
      && (if owner.revision = d.revision then already_waiting
          else e.package.directory <> d.package.directory)
      && e.running && e.started && Option.is_none e.restart_request
      && e.run_id = d.run_id && e.visibility = visibility
      && Lane_addon_operator_authority.same_access e.source_access reads_as
      && has_declared_webhook_ports e d
      && not e.package.shared_storage && Yojson.Safe.equal e.binding d.binding
      && same_execution_package { e.package with directory = d.package.directory } d.package ->
      Lane_addon_instance.Package_refresh { successor = d.revision }
  | (Some _ | None), (Host_process _ | Container _), (Mcp_tools | Browser_service _) ->
      Lane_addon_instance.Immediate

let reconcile_configuration ~config ~directory = Eio_context.run_on_owner_domain (fun () ->
  let m = Lane_addon_instance.manager config in
  let* (changed,notices_changed),removal=Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
    let snapshot = Lane_addon_instance.offload (fun () -> Lane_addon_config.load ~packages:(Lane_addon_instance.carried_packages m) ~workspace:m.Lane_addon_instance.base_path ~directory) in
    let desired_visibility = Lane_addon_binding_visibility.declaration_desired_visibility snapshot.declarations in
    m.Lane_addon_instance.configuration_visibility <- List.filter_map
      (fun (d : Lane_addon_config.declaration) -> match desired_visibility d.id with
        | Ok visibility -> Some (d.id, visibility)
        | Error _ -> None) snapshot.declarations;
    let issues = ref snapshot.issues in
    let cleanup_failed = ref [] in
    let add_issue ?id source_path message =
      issues :=
        { Lane_addon_config.source_path; id; kind = Reconciliation_notice; message } :: !issues in
    let owned e id = match e.Lane_addon_instance.configuration with
      | Some owner -> String.equal owner.Lane_addon_retained_binding.id id | None -> false in
    let live_for id = List.filter (fun e -> owned e id) (Lane_addon_instance.entries m) in
    let root_switch = match Eio_context.get_root_switch_opt () with
      | Some sw -> Ok sw | None -> Error "server background owner unavailable" in
    (* The folders are listed before the bindings are
       read, so a folder listed here belongs to a binding this reading holds
       unless that binding is gone. *)
    let folders = Lane_addon_instance.offload (fun () -> Lane_addon_store.instance_folders m.Lane_addon_instance.store) in
    (* A store whose directory cannot be listed stops reconciliation. A record
       that cannot be read is a fault that holds back the declarations it may
       belong to; every other declaration proceeds. *)
    let reading = Lane_addon_pass_records.read m ~folders:(Result.value folders ~default:[]) in
    (match reading, folders with
     | Error message, (Ok _ | Error _) -> add_issue directory message
     | Ok _, Error message -> add_issue directory ("Lane instance folders cannot be listed: " ^ message)
     | Ok _, Ok _ -> ());
    let superseded, records = match reading with
      | Error _ -> None, Lane_addon_pass_records.none
      | Ok (superseded, records) -> Some superseded, records in
    let faults = records.faults in
    let unfinished_of id = List.filter (fun (owner, _) ->
      String.equal owner.Lane_addon_retained_binding.id id) records.unfinished in
    let records_of = Lane_addon_pass_records.of_declaration m records in
    let own_faults (d : Lane_addon_config.declaration) =
      Lane_addon_retained_binding.blocking_faults ~id:d.id ~source_path:d.source_path faults in
    let can_apply = Result.is_ok reading && snapshot.complete in
    if not can_apply then
      List.iter (fun (d : Lane_addon_config.declaration) ->
        if not d.enabled then add_issue ~id:d.id d.source_path
          "Off requested; worker cleanup waits for a complete declaration and retained-binding reading") snapshot.declarations;
    (* A failure whose variant says the attempt would only repeat the refusal
       is left alone until its condition holds. That is one cheap read, not a
       cleanup, a persisted write or an event per beat. *)
    let engine_control = Lane_addon_worker_backend.backend ~store:m.Lane_addon_instance.store ~artifact_store:m.Lane_addon_instance.artifact_store ~base_path:m.Lane_addon_instance.base_path () in
    let waiting ~runtime = function
      | Lifecycle.Failed failed ->
          (match Lifecycle.heal failed.cause with
           | Lifecycle.Retry -> false
           | Lifecycle.Wait_until condition -> not (engine_control.Lane_addon_instance.condition_met ~runtime condition))
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _ -> false in
    let record_waiting fields =
      let runtime = let* package = match List.assoc_opt "package" fields with
        | Some json -> Lane_addon_json.object_ json | None -> Error "missing persisted package" in
        Lane_addon_retained_binding.retained_runtime package in
      match Lane_addon_retained_binding.lifecycle_of_fields fields, runtime with
      | Ok state, Ok (Some runtime) -> waiting ~runtime state
      | Ok _,Ok None -> false
      | Error _, _ | _, Error _ -> false in
    let retire ?(mode = Lane_addon_instance.Immediate) sw e =
      let blocked = match e.Lane_addon_instance.package.execution with
        | Container container -> waiting ~runtime:container.runtime e.Lane_addon_instance.state
        | Host_process _ -> false in
      if blocked then () else
      match Lane_addon_attach.detach_entry ~mode ~sw m e with
      | Ok _ -> ()
      | Error message ->
          let path = Option.fold ~none:directory ~some:(fun o -> o.Lane_addon_retained_binding.source_path) e.Lane_addon_instance.configuration in
          add_issue path message in
    let retire_past sw ((owner, binding) : Lane_addon_pass_records.record) =
      if record_waiting binding.binding_fields || Lane_addon_pass_records.ended_beside m records binding.instance_id then () else
      match Lane_addon_retained_cleanup.historical_detach ~sw m binding with
      | Ok _ -> () | Error message -> add_issue ~id:owner.Lane_addon_retained_binding.id owner.Lane_addon_retained_binding.source_path message in
    (* Containers a dead server left behind are found by their labels, not by
       a record. Each engine runtime that a declaration or a retained record
       uses is swept on the first beat its engine answers, and again on later
       beats while a refusal in it is one [Lifecycle.heal] says to retry (the
       removal itself failed). A refusal that waits for a condition, such as a
       foreign holder, ends the sweep for this process. An engine that does
       not answer is an issue of this beat while something still needs it: a
       declaration, an unfinished record or a removal to retry. Detached
       records alone do not: the host may have dropped their engine. Why it did
       not answer is then logged once, since a refused permission looks the
       same here, and it is still swept if it answers again. *)
    let needed_runtimes =
      List.filter_map (fun (d : Lane_addon_config.declaration) ->
        Lane_addon_types.container_runtime d.package) snapshot.declarations
      @ List.filter_map Lane_addon_pass_records.runtime_of_record records.unfinished in
    let runtimes_in_use = List.sort_uniq Stdlib.compare (needed_runtimes @ records.runtimes) in
    if can_apply then
      List.iter (fun runtime ->
        if not (List.mem runtime m.Lane_addon_instance.swept) then
          match engine_control.Lane_addon_instance.sweep ~runtime ~is_live_instance:(Lane_addon_instance_run.is_live_instance m) with
          | Ok items ->
              Hashtbl.remove m.Lane_addon_instance.sweep_unanswered runtime;
              let now = Masc_domain.now_iso () in
              let previous_retries =
                Hashtbl.find_opt m.Lane_addon_instance.sweep_retries runtime |> Option.value ~default:[]
              in
              let previous_warned =
                Hashtbl.find_opt m.Lane_addon_instance.sweep_warned runtime |> Option.value ~default:[]
              in
              let current_refused =
                List.filter_map
                  (fun (item : Lane_addon_slot.sweep_item) ->
                    match item.verdict with
                    | Lane_addon_slot.Refused failure ->
                        Some (item.container_id, item.instance, failure, item)
                    | Lane_addon_slot.Removed | Lane_addon_slot.Live -> None)
                  items
              in
              let refused_signature =
                current_refused
                |> List.map (fun (id, inst, failure, _) -> (id, inst, failure))
                |> List.sort Stdlib.compare
              in
              if refused_signature = [] then
                Hashtbl.remove m.Lane_addon_instance.sweep_warned runtime
              else
                Hashtbl.replace m.Lane_addon_instance.sweep_warned runtime refused_signature;
              let next_retries =
                List.filter_map
                  (fun (container_id, instance, failure, _) ->
                    match Lifecycle.heal failure with
                    | Lifecycle.Retry ->
                        let first_refused_at =
                          match
                            List.find_opt
                              (fun (prev : Lane_addon_instance.sweep_retry) ->
                                String.equal prev.Lane_addon_instance.container_id container_id)
                              previous_retries
                          with
                          | Some prev -> prev.Lane_addon_instance.first_refused_at
                          | None -> now
                        in
                        Some { Lane_addon_instance.container_id; instance; failure; first_refused_at }
                    | Lifecycle.Wait_until _ -> None)
                  current_refused
              in
              if next_retries = [] then (
                Hashtbl.remove m.Lane_addon_instance.sweep_retries runtime;
                m.Lane_addon_instance.swept <- runtime :: m.Lane_addon_instance.swept)
              else (
                Hashtbl.replace m.Lane_addon_instance.sweep_retries runtime next_retries;
                List.iter
                  (fun (retry : Lane_addon_instance.sweep_retry) ->
                    add_issue directory
                      (Printf.sprintf
                         "Orphan container sweep retrying container %s (incarnation %s, first refused at %s): %s"
                         retry.Lane_addon_instance.container_id
                         (Option.value ~default:"none" retry.Lane_addon_instance.instance)
                         retry.Lane_addon_instance.first_refused_at
                         (Lifecycle.failure_to_string retry.Lane_addon_instance.failure)))
                  next_retries);
              List.iter
                (fun (item : Lane_addon_slot.sweep_item) ->
                  match item.verdict with
                  | Lane_addon_slot.Live -> ()
                  | Lane_addon_slot.Removed ->
                      (match
                         List.find_opt
                           (fun (prev : Lane_addon_instance.sweep_retry) ->
                             String.equal prev.Lane_addon_instance.container_id item.container_id)
                           previous_retries
                       with
                       | None ->
                           Log.Misc.info "%s" (Lane_addon_slot.sweep_item_to_string item)
                       | Some prev ->
                           Log.Misc.info
                             "%s (resolved after retry since %s)"
                             (Lane_addon_slot.sweep_item_to_string item)
                             prev.Lane_addon_instance.first_refused_at)
                  | Lane_addon_slot.Refused failure ->
                      if
                        not
                          (List.mem
                             (item.container_id, item.instance, failure)
                             previous_warned)
                      then
                        Log.Misc.warn "%s" (Lane_addon_slot.sweep_item_to_string item))
                items;
              List.iter
                (fun (prev : Lane_addon_instance.sweep_retry) ->
                  let still_present =
                    List.exists
                      (fun (item : Lane_addon_slot.sweep_item) ->
                        String.equal item.container_id prev.Lane_addon_instance.container_id)
                      items
                  in
                  if not still_present then
                    Log.Misc.info
                      "Lane Add-on sweep retry resolved for container %s (incarnation %s, first refused at %s): container is gone"
                      prev.Lane_addon_instance.container_id
                      (Option.value ~default:"none" prev.Lane_addon_instance.instance)
                      prev.Lane_addon_instance.first_refused_at)
                previous_retries
          | Error failure ->
              let needed = List.mem runtime needed_runtimes || Hashtbl.mem m.Lane_addon_instance.sweep_retries runtime in
              let not_run = "Orphan container sweep did not run: " ^ Lifecycle.failure_to_string failure in
              (match Lifecycle.heal failure with
               | Lifecycle.Wait_until Lifecycle.Engine_reachable when not needed ->
                   if Hashtbl.find_opt m.Lane_addon_instance.sweep_unanswered runtime <> Some failure then (
                     Hashtbl.replace m.Lane_addon_instance.sweep_unanswered runtime failure;
                     Log.Misc.info "%s (only released Lane Add-ons used this engine)" not_run)
               | Lifecycle.Wait_until (Lifecycle.Engine_reachable | Lifecycle.Engine_is _ | Lifecycle.Holder_changes _)
               | Lifecycle.Retry ->
                   add_issue directory not_run);
              (match Hashtbl.find_opt m.Lane_addon_instance.sweep_retries runtime with
               | None -> ()
               | Some retries ->
                   List.iter
                     (fun (retry : Lane_addon_instance.sweep_retry) ->
                       add_issue directory
                         (Printf.sprintf
                            "Orphan container sweep retrying container %s (incarnation %s, first refused at %s): %s"
                            retry.Lane_addon_instance.container_id
                            (Option.value ~default:"none" retry.Lane_addon_instance.instance)
                            retry.Lane_addon_instance.first_refused_at
                            (Lifecycle.failure_to_string retry.Lane_addon_instance.failure)))
                     retries))
        runtimes_in_use;
    let protected owner =
      List.exists (fun (d : Lane_addon_config.declaration) -> d.id = owner.Lane_addon_retained_binding.id) snapshot.declarations
      || List.exists (fun (i : Lane_addon_config.issue) ->
        i.id = Some owner.Lane_addon_retained_binding.id || i.source_path = owner.Lane_addon_retained_binding.source_path) snapshot.issues in
    (match root_switch with
     | Error message -> add_issue directory message
     | Ok sw when snapshot.complete && can_apply ->
         List.iter (fun e -> match e.Lane_addon_instance.configuration with
           | Some owner when not (protected owner) -> retire sw e
           | Some _ | None -> ()) (Lane_addon_instance.entries m);
         List.iter (fun ((owner, _) as record) ->
           if not (protected owner) then retire_past sw record) records.unfinished
     | Ok _ -> ());
    (match root_switch with
     | Error _ -> ()
     | Ok sw when can_apply ->
         List.iter (fun (d : Lane_addon_config.declaration) ->
           (* RFC lane-declaration-operator-authority
              3.3. The operator's line is outside the revision. A worker that
              does what only the line allows stops as soon as the file no
              longer carries it, before any check below that could leave a
              worker of this declaration running. *)
           (match d.authority with
            | Lane_addon_config.Operator_marked -> ()
            | Unmarked ->
                List.iter (fun e -> if Lane_addon_operator_authority.operator_held e then (
                  (match d.enabled, e.Lane_addon_instance.package.execution with
                   | true, Lane_addon_types.Host_process _ ->
                       add_issue ~id:d.id d.source_path (Lane_addon_operator_authority.host_process_denied ^ Lane_addon_operator_authority.marker_lifts_it)
                   | true, Lane_addon_types.Container _ | false, (Lane_addon_types.Host_process _ | Container _) -> ());
                  retire sw e)) (live_for d.id));
           (* A record that may belong to this declaration and cannot be read
              may hold its running worker or its privacy owner, and neither can
              be checked. The declaration waits for the record to be repaired
              or moved away; a declaration no such record may belong to does
              not wait. A detached record that names this declaration holds no
              worker and does not make it wait. *)
           match d.enabled, own_faults d with
           | true, (_ :: _ as unreadable) ->
               add_issue ~id:d.id d.source_path
                 (Printf.sprintf "Not applied while %d retained bindings that may belong to this declaration cannot be read: %s"
                    (List.length unreadable)
                    (String.concat "; " (List.map Lane_addon_retained_binding.blocking_fault_detail unreadable)))
           | false, (_ :: _) ->
               (* A disabled declaration with an unreadable record that may
                  belong to it leaves its privacy owner untouched: the
                  retention decision cannot be made, so nothing is revoked,
                  while the worker cleanup still runs. *)
               List.iter (retire sw) (live_for d.id);
               List.iter (retire_past sw) (unfinished_of d.id)
           | true, [] | false, [] ->
           let retained_visibility =
             let same (owner : Lane_addon_retained_binding.configuration_owner) = owner.Lane_addon_retained_binding.id = d.id
               && owner.Lane_addon_retained_binding.source_path = d.source_path && owner.Lane_addon_retained_binding.revision = d.revision in
             let live = live_for d.id |> List.filter_map (fun e ->
               match e.Lane_addon_instance.configuration with Some owner when same owner -> Some e.Lane_addon_instance.visibility | _ -> None) in
             let past = records_of d.id |> List.filter_map (fun ((owner, binding) : Lane_addon_pass_records.record) ->
               if same owner then Some binding.read_visibility else None) in
             (* An unreadable record that names this same declaration may
                hold its privacy owner, detached records included: they hold
                no worker, but the visibility they would name cannot be
                checked. A record whose read authority is present but cannot
                be read holds the decision; a record with no read authority
                at all holds no privacy owner and passes. *)
             let unreadable, unreadable_hold =
               List.fold_left
                 (fun (visibilities, hold) (fault : Lane_addon_retained_binding.retained_fault) ->
                   match fault.Lane_addon_retained_binding.fault_owner with
                   | Lane_addon_retained_binding.Owned_by owner when same owner && fault.Lane_addon_retained_binding.fault_reason <> Lane_addon_retained_binding.Read_authority_absent -> (
                       match Lane_addon_visibility.effective_visibility fault.Lane_addon_retained_binding.fault_fields with
                       | Ok visibility -> (visibility :: visibilities, hold)
                       | Error _ -> (visibilities, true))
                   | Lane_addon_retained_binding.Owned_by _ | Lane_addon_retained_binding.Owner_unreadable | Lane_addon_retained_binding.Unowned -> (visibilities, hold))
                 ([], false) faults in
             if unreadable_hold
             then Error (Records_unsettled "declaration retains a binding whose read visibility cannot be read")
             else
             match List.sort_uniq Stdlib.compare (live @ past @ unreadable) with
             | [visibility] ->
                 let* () =
                   if d.package.shared_storage then
                     desired_visibility d.id |> Result.map (Fun.const ())
                     |> Result.map_error (fun message -> Connection_unresolved message)
                   else Ok ()
                 in
                 Ok visibility
             | [] -> desired_visibility d.id
                 |> Result.map_error (fun message -> Connection_unresolved message)
             | _ -> Error (Records_unsettled "declaration has ambiguous retained ownership") in
           let document_owner =
             let* visibility = retained_visibility in
             let* visibility = Lane_addon_binding_visibility.installation_visibility d visibility
                 |> Result.map_error (fun message -> Connection_unresolved message) in
             let* () = retain_configured_document_owner m d visibility
               |> Result.map_error (fun message -> Owner_write_failed message) in
             Ok visibility in
           if not d.enabled then (
             (* Disabling keeps the document and its privacy owner. Cleanup
                must not depend on an upstream connection or an available image. *)
             (match document_owner with
              | Ok _ -> ()
              (* No record of this revision states a read visibility, and the
                 connection the declaration asks for resolves to none. A
                 declaration that is off asks for no worker, so it has not
                 failed to apply that connection; turned on, the same fault is
                 its issue below. The owner record is not touched. One that
                 names other bytes than the file now holds was to be decided
                 again here and was not, and that much is still said. *)
              | Error (Connection_unresolved message) ->
                  (match Lane_addon_instance.offload (fun () -> Lane_addon_document_owner.read
                           ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~source_path:d.source_path) with
                   | Ok None -> ()
                   | Ok (Some owner) ->
                       if not (Lane_addon_document_owner.admits owner ~source_revision:d.source_revision)
                       then add_issue ~id:d.id d.source_path
                         ("the document owner on record names other bytes and was not decided again: " ^ message)
                   | Error detail -> add_issue ~id:d.id d.source_path detail)
              | Error (Records_unsettled message | Owner_write_failed message) ->
                  add_issue ~id:d.id d.source_path message);
             List.iter (retire sw) (live_for d.id);
             List.iter (retire_past sw) (unfinished_of d.id))
           else
           let admitted =
             let* visibility = document_owner |> Result.map_error document_owner_fault_message in
             let* () = Lane_addon_binding_visibility.preserve_state_owner ~visibility
               ~configuration:(Some {Lane_addon_retained_binding.id=d.id; source_path=d.source_path; revision=d.revision})
               ~package:d.package
               (List.map Lane_addon_instance.entry_json (live_for d.id) @ List.map (fun ((_, binding) : Lane_addon_pass_records.record) -> `Assoc binding.binding_fields) (records_of d.id)
                @ Lane_addon_retained_binding.terminal_fault_records ~id:d.id ~source_path:d.source_path faults) in
             let* _ = Lane_addon_attach.validate_connection m ~run_id:d.run_id ~configuration_id:d.id ~binding:d.binding in
             Ok visibility in
           match admitted with
           | Error message ->
               add_issue ~id:d.id d.source_path message;
               (* Do not leave a previously granted worker active through a
                  refused change to its private owner or inputs. *)
               List.iter (fun e -> if e.Lane_addon_instance.package.shared_storage then retire sw e) (live_for d.id)
           | Ok visibility -> match Lane_addon_operator_authority.declared_authority d.authority visibility with
           | Error message ->
               (* A worker this declaration no longer
                  authorizes stops; it keeps no authority from an earlier pass. *)
               add_issue ~id:d.id d.source_path message;
               List.iter (retire sw) (live_for d.id)
           | Ok authority -> match live_for d.id with
           | [e] ->
               let owner = {Lane_addon_retained_binding.id=d.id; source_path=d.source_path; revision=d.revision} in
               (* A worker keeps running only with the
                  read authority and personal webhook grants this pass gives
                  the declaration. A worker started with another one restarts
                  with this one. What only the operator's line allows was
                  checked at the top of this pass, and the same revision runs
                  the same package. *)
               (match Lane_webhook_grant.authorize_declaration ~base_path:config.Workspace.base_path d with
                | Error message ->
                    add_issue ~id:d.id d.source_path message;
                    retire sw e
                | Ok () ->
                    (match e.Lane_addon_instance.configuration with
                     | Some applied when applied.Lane_addon_retained_binding.revision = d.revision && e.Lane_addon_instance.running && not e.Lane_addon_instance.stopping
                         && Lane_addon_operator_authority.same_access e.Lane_addon_instance.source_access authority.Lane_addon_operator_authority.reads_as
                         && has_declared_webhook_ports e d ->
                         let keep () =
                           (* The count is outside the revision: the next pass of this
                              worker reads it. *)
                           e.Lane_addon_instance.max_exact_in_flight <- d.max_exact_in_flight;
                           if applied.Lane_addon_retained_binding.source_path <> d.source_path then (
                             e.Lane_addon_instance.configuration <- Some owner;
                             match Lane_addon_instance_record.persist m e with Ok () -> ()
                             | Error message -> add_issue ~id:d.id d.source_path message) in
                         (match e.Lane_addon_instance.restart_request with
                          | None -> keep ()
                          | Some request ->
                              (* The replacement passes the same checks when it
                                 attaches. Asked first, a refusal leaves this
                                 worker running, and it is the request that
                                 waits: the declaration is still applied, so
                                 the refusal is not its issue. *)
                              let replaceable =
                                let* () = Lane_addon_operator_authority.admit_declared ~workspace:config.Workspace.base_path
                                  ~configuration:(Some owner) d visibility authority in
                                Lane_addon_attach.package_ready m ~package:d.package in
                              match replaceable with
                              | Ok () ->
                                  retire sw e;
                                  (* [retire] leaves a worker that waits for its
                                     engine or slot alone. *)
                                  if e.Lane_addon_instance.stopping then Lane_addon_attach.log_restart e Lane_addon_attach.Restart_stopping
                              | Error reason ->
                                  e.Lane_addon_instance.restart_request <- Some { request with Lane_addon_instance.held_by = Some reason };
                                  keep ())
                     | Some _ | None ->
                         let mode = retirement_for_update e d ~visibility
                             ~reads_as:authority.Lane_addon_operator_authority.reads_as in
                         retire ~mode sw e))
           | [] ->
               let pending = unfinished_of d.id in
               if pending <> [] then (
                 (* The first pass can read a failure that an earlier server
                    left, and it tries that cleanup again. A failure that a
                    later pass reads is one this process did not get past. *)
                 if Option.is_some m.configuration_status
                    && List.exists (fun ((_, binding) : Lane_addon_pass_records.record) -> Lane_addon_retained_binding.record_is_failed binding.binding_fields) pending
                 then cleanup_failed := d.id :: !cleanup_failed;
                 List.iter (retire_past sw) pending)
               else (
                 (* A missing image is reported by [attach_entry] as this
                    declaration's issue, and looked for again on the next beat,
                    so an image built later attaches without a TOML edit. *)
                 let owner = Some {Lane_addon_retained_binding.id=d.id; source_path=d.source_path; revision=d.revision} in
                 let attached =
                   (* The same parse that is attached is
                      admitted, with the authority the declaration carries. *)
                   let* () = Lane_addon_operator_authority.admit_declared ~workspace:config.Workspace.base_path ~configuration:owner
                     d visibility authority in
                   Lane_addon_attach.attach_entry ~sw m ~run_id:d.run_id ~package:d.package ~binding:d.binding ~configuration:owner
                     ~webhook_actions:(Lane_webhook_config.outbound_action_ids d.webhooks)
                     ~webhook_outputs:(Lane_webhook_config.inbound_output_ids d.webhooks)
                     ~source_access:authority.Lane_addon_operator_authority.reads_as ~visibility ~max_exact_in_flight:d.max_exact_in_flight in
                 match attached with
                 | Ok _ -> () | Error message -> add_issue ~id:d.id d.source_path message)
           | _ -> add_issue ~id:d.id d.source_path "multiple workers claim this configuration identity") snapshot.declarations
     | Ok _ -> ());
    let exports = Lane_addon_instance.entries m |> List.filter_map (fun e ->
      let configured_off = snapshot.complete && match e.Lane_addon_instance.configuration with
        | None -> false
        | Some owner -> List.exists (fun (d : Lane_addon_config.declaration) ->
            d.id = owner.Lane_addon_retained_binding.id && not d.enabled) snapshot.declarations in
      (* Cleanup failures retain their worker and evidence for retry, but a
         retiring owner cannot supply a usable Skill. An incomplete reading
         does not authorize inferring desired activity for a running owner. *)
      if e.Lane_addon_instance.stopping || configured_off then None else
      match e.Lane_addon_instance.package.skills_directory, Lane_addon_instance.phase_of e with
      | None, _ | Some _, Detached -> None
      | Some _, (Attached | Observing | Failed _ | Detaching) ->
          let owner = Lane_addon_exports.skill_export_owner ~instance_id:e.Lane_addon_instance.instance_id
            ~installation_id:(Option.map (fun (owner : Lane_addon_retained_binding.configuration_owner) -> owner.Lane_addon_retained_binding.id) e.Lane_addon_instance.configuration) in
          Some {owner; Lane_addon_exports.instance_id=e.Lane_addon_instance.instance_id; Lane_addon_exports.package=e.Lane_addon_instance.package})
      |> List.sort (fun a b -> String.compare (Lane_addon_exports.skill_source_id a.Lane_addon_exports.owner) (Lane_addon_exports.skill_source_id b.Lane_addon_exports.owner)) in
    (match !Lane_addon_exports.skill_export_handler with
     | None when exports <> [] -> add_issue directory "package Skill publisher is unavailable"
     | None -> ()
     | Some publish ->
         (match publish ~config exports with
          | Ok () -> () | Error message -> add_issue directory message));
    let reading={Lane_addon_instance.directory;snapshot;issues=List.rev !issues;superseded;cleanup_failed = !cleanup_failed} in
    let changed=configuration_event_packages m m.Lane_addon_instance.configuration_status reading in
    let notices_changed=configuration_notices_changed m.Lane_addon_instance.configuration_status reading in
    m.Lane_addon_instance.configuration_status <- Some reading;
    Eio.Condition.broadcast m.Lane_addon_instance.installations_changed;
    Ok ((changed,notices_changed),records.removal)) in
  (* The patchbay rack reads the declarations each time it is asked
     ([Patchbay_offered_jacks.load_addon_config]): which add-ons it offers,
     their jacks and whether they ring follow them. [changed] names every
     package whose declarations this reading found different. It goes out
     first: the reading is already stored, so a later step that raised would
     leave the next reconcile finding nothing changed. *)
  let declared_changed = not (List.is_empty changed) in
  if declared_changed then Workspace_dataset_event.announce Workspace_dataset_event.Patchbay;
  if declared_changed || notices_changed
  then Workspace_dataset_event.announce Workspace_dataset_event.Lane_addon_declarations;
  Lane_addon_superseded_removal.remove_superseded m (Lane_addon_superseded_removal.keep_owed_receipts m ~config removal);
  (* A bounded page walk keeps its cursor. After the last page, only
     explicit preparation asks for a new head on a maintenance pass. *)
  List.iter (fun (e : Lane_addon_instance.entry) ->
    if e.running && not e.stopping then
      match e.host_listing with
      | From_start when not e.host_status.preparing -> ()
      | From_start | Continue_after _ | Recheck_head _ | Resume_tail _ ->
          match e.host_progress with
          | Quiet | Finishing false -> Lane_addon_instance.host_event e Lane_host_progress_laws.Request
          | Requested | Walking _ | Batching _ | Finishing true | Retired -> ())
    (Lane_addon_instance.entries m);
  List.iter (fun package_id -> Lane_addon_instance.publish_owner_event ~root:(Lane_addon_store.root m.Lane_addon_instance.store) ~package_id Lane_addon_instance.Configuration_observed) changed;
  Ok (Lane_addon_instance_record.notify_change m))

let wake_expired_exact_waits m ~now =
  Eio_context.run_on_owner_domain (fun () ->
    Lane_addon_instance.entries m
    |> List.iter (fun e ->
      if (not e.Lane_addon_instance.stopping)
         && List.exists
              (fun wait -> Option.exists (fun until -> Float.compare until now <= 0)
                  (Lane_addon_instance.exact_retry_at wait))
              e.Lane_addon_instance.host_status.Lane_addon_instance.exact_waiting
      then begin
        Lane_addon_exact_rings.release_for_beat e.Lane_addon_instance.exact_rings;
        Lane_addon_instance.wake_host e
      end))

(* A patch is written in a pool job, and a walk ends on a fiber of its own.
   Neither waits for the owner. *)
let post_to_manager ~config change =
  let run () =
    Option.iter change
      (Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config)) in
  match Eio_context.owner_post () with
  | Some post -> post run
  | None -> run ()

let wake_rung m ~rung =
  Lane_addon_instance.entries m
  |> List.iter (fun e ->
    if (not e.Lane_addon_instance.stopping) && rung e.Lane_addon_instance.exact_rings
    then Lane_addon_instance.wake_host e)

let routes_changed ~config =
  post_to_manager ~config (fun m ->
    Atomic.incr m.Lane_addon_instance.routes_generation;
    wake_rung m ~rung:Lane_addon_exact_rings.any)

let walk_settled ~config walk =
  post_to_manager ~config (fun m ->
    wake_rung m ~rung:(fun rings -> Lane_addon_exact_rings.awaits rings walk))

(* [Expected]: the server has announced the service and not started it yet. *)
type configuration_service = Expected | Running of { stop : unit -> unit }
let configuration_services : (string, configuration_service) Hashtbl.t = Hashtbl.create 4
let expect_configuration_service ~config =
  let key = Workspace.masc_dir config in
  if not (Hashtbl.mem configuration_services key)
  then Hashtbl.add configuration_services key Expected

let start_configuration_service ~config ~sw ~clock =
  let key = Workspace.masc_dir config in
  match Hashtbl.find_opt configuration_services key with
  | Some (Running _) -> ()
  | Some Expected | None ->
    let directory = Lane_addon_declaration_files.configuration_directory config in
    let active = ref true in
    let consumer : (module Pulse.Consumer) = (module struct
      let name = "lane-addon-configuration"
      let should_act _ = !active
      let on_beat _ =
        wake_expired_exact_waits (Lane_addon_instance.manager config) ~now:(Eio.Time.now clock);
        reconcile_configuration ~config ~directory
    end) in
    (* Configuration is maintenance work. Reuse the existing maintenance
       cadence on an independent Pulse, outside Keeper sweeps and turns. *)
    let interval = Env_config_runtime_services.Timeouts.maintenance_pulse_interval_sec () in
    let pulse = Pulse.create ~clock
      ~rhythm:{Pulse.base_s=interval; min_s=interval; max_s=interval; quiet=(0,0)}
      ~consumers:[consumer] in
    let stop () = active := false; Pulse.shutdown pulse in
    Hashtbl.replace configuration_services key (Running { stop });
    let m = Lane_addon_instance.manager config in
    m.Lane_addon_instance.configuration_nudge <- (fun () -> Pulse.nudge pulse ~reason:"configuration reconciliation requested");
    Eio.Switch.on_release sw (fun () ->
      stop (); Hashtbl.remove configuration_services key;
      m.Lane_addon_instance.configuration_nudge <- (fun () -> ()));
    Pulse.run ~sw pulse

(* A pass attaches a declaration only when no earlier instance of it is left. It
   first cleans that instance up, and a later pass attaches the next worker, so
   after a server start this is the state of every declaration whose instance
   the previous server left behind. A pass that refuses a declaration, or fails
   to attach it, leaves an issue that names it. One that cannot read the records
   of earlier instances attaches nothing and names only their folder. *)
let between_workers m (reading : Lane_addon_instance.configuration_reading) (d : Lane_addon_config.declaration) =
  reading.Lane_addon_instance.snapshot.complete && d.enabled
  && not (List.exists (fun (e : Lane_addon_instance.entry) -> match e.Lane_addon_instance.configuration with
       | Some owner -> String.equal owner.Lane_addon_retained_binding.id d.id
       | None -> false) (Lane_addon_instance.entries m))
  && not (List.exists (fun (issue : Lane_addon_config.issue) ->
       issue.id = Some d.id || String.equal issue.source_path d.source_path) reading.Lane_addon_instance.issues)

let still_starting ~config ~access = Eio_context.run_on_owner_domain (fun () ->
  let first_pass_is_coming () = Hashtbl.mem configuration_services (Workspace.masc_dir config) in
  match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
  | None -> first_pass_is_coming ()
  | Some m ->
      let exports (package : Lane_addon_types.package) =
        Lane_addon_exports.serves_public_tools package.worker_service && package.exported_tools <> [] in
      (match m.Lane_addon_instance.configuration_status with
       | None -> first_pass_is_coming ()
       | Some reading ->
           List.exists (fun (d : Lane_addon_config.declaration) ->
             exports d.package && Lane_addon_instance.offers m access d.package
             && Lane_addon_binding_visibility.reads_declaration m ~access d.id && between_workers m reading d)
             reading.Lane_addon_instance.snapshot.declarations)
      || List.exists (fun (e : Lane_addon_instance.entry) ->
           exports e.Lane_addon_instance.package && Lane_addon_instance.offers m access e.Lane_addon_instance.package
           && Lane_addon_visibility.can_read access e.Lane_addon_instance.visibility
           && match Lane_addon_instance.readiness e with
              | Lane_addon_instance.Unready Lane_addon_unready.Starting -> true
              | Lane_addon_instance.Ready _ | Lane_addon_instance.Unready (Lane_addon_unready.Stopping | Detaching | Failed _) | Lane_addon_instance.Gone -> false)
           (Lane_addon_instance.entries m))

let nudge_configuration ~config =
  if Eio_guard.is_ready () then
    Eio_context.run_on_owner_domain (fun () ->
      match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
      | Some m -> m.Lane_addon_instance.configuration_nudge ()
      | None -> ())

(* Whether a worker of this declaration is still on its way up. The pass that
   follows a cleanup starts the new worker, so one that leaves or is gone counts
   as well. A cleanup that failed may fail on every beat, so its declaration is
   not waited for. *)
let on_its_way m (reading : Lane_addon_instance.configuration_reading) (d : Lane_addon_config.declaration) =
  let comes_up (e : Lane_addon_instance.entry) = match e.Lane_addon_instance.configuration with
    | Some owner when String.equal owner.Lane_addon_retained_binding.id d.id ->
        (match Lane_addon_instance.readiness e with
         | Lane_addon_instance.Unready (Lane_addon_unready.Starting | Lane_addon_unready.Detaching)
         | Lane_addon_instance.Gone -> true
         | Lane_addon_instance.Ready _
         | Lane_addon_instance.Unready (Lane_addon_unready.Failed _ | Lane_addon_unready.Stopping) -> false)
    | Some _ | None -> false in
  d.enabled
  && (List.exists comes_up (Lane_addon_instance.entries m)
      || (between_workers m reading d && not (List.mem d.id reading.Lane_addon_instance.cleanup_failed)))

let await_declared_tool ~config ~name = Lane_addon_tool_call.with_tool_call_owner (fun () ->
  let m = Lane_addon_instance.manager config in
  Eio.Condition.loop_no_mutex m.Lane_addon_instance.installations_changed (fun () ->
    match m.Lane_addon_instance.configuration_status with
    | None -> None
    | Some reading ->
        (* A pass that could not read every declaration, or the retained
           bindings, starts nothing. *)
        let applied = reading.Lane_addon_instance.snapshot.complete && Option.is_some reading.Lane_addon_instance.superseded in
        let declares (d : Lane_addon_config.declaration) = List.mem name d.package.exported_tools in
        if applied
           && List.exists (fun d -> declares d && on_its_way m reading d) reading.Lane_addon_instance.snapshot.declarations
        then None
        else Some ()))

(* The binary that
   wrote a native cleanup descriptor settles it, so the next server finds a
   Detached record and attaches instead of retiring the record. Configuration
   maintenance stops first: a settled Detach nudges reconciliation, and an
   enabled declaration would attach a replacement while this server stops. *)
module Shutdown_detach = struct
  type t = {
    instance_id : string;
    package_id : string;
    settlement : (unit, string) result;
    elapsed_s : float;
  }
end
let detach_native_for_shutdown ~config = Eio_context.run_on_owner_domain (fun () ->
  (match Hashtbl.find_opt configuration_services (Workspace.masc_dir config) with
   | Some (Running { stop }) -> stop ()
   | Some Expected | None -> ());
  let m = Lane_addon_instance.manager config in
  m.Lane_addon_instance.configuration_nudge <- (fun () -> ());
  match Eio_context.get_root_switch_opt () with
  | None -> Error "server background owner unavailable"
  | Some sw ->
      (* Held until every cleanup settles, as managed Detach holds it: an
         Attach during the wait would start an instance this pass never
         detaches. The cleanup path does not take this mutex. *)
      Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
        let started = Lane_addon_instance.entries m |> List.filter_map (fun e ->
          match e.Lane_addon_instance.package.execution with
          | Container _ -> None
          | Host_process _ when Lane_addon_instance.is_detached e.Lane_addon_instance.state -> None
          | Host_process _ ->
              let stopwatch = Monotonic_deadline.start () in
              Some (e, stopwatch, Lane_addon_attach.detach_entry ~sw m e)) in
        Ok (Eio.Fiber.List.map (fun ((e : Lane_addon_instance.entry), stopwatch, detaching) ->
          (* The settled cleanup persists its own terminal state, so a lost
             Detaching write does not change what the next server reads. *)
          (match detaching with
           | Ok (_ : Yojson.Safe.t) -> ()
           | Error message ->
               Log.Misc.warn "Lane Add-on instance %s: its Detaching record was not written at shutdown: %s"
                 e.Lane_addon_instance.instance_id message);
          let settlement = Lane_addon_instance_record.await_settled e in
          let elapsed_s = Monotonic_deadline.elapsed_seconds stopwatch in
          {Shutdown_detach.instance_id = e.Lane_addon_instance.instance_id; package_id = e.Lane_addon_instance.package.id; settlement; elapsed_s})
          started)))
