open Lane_addon_types
module Fleet_ledger = Lane_addon_broadcast_delivery
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

type evidence_destination = Preserve_only | To_keeper of Keeper_id.Keeper_name.t | To_broadcast
type evidence_delivery = Delivery_receipt of Yojson.Safe.t | Delivery_failed of string
  | Delivery_outcome_unknown of string | Delivery_pending_commit of string
exception Fleet_commit_uncertain of string
exception Fleet_commit_pending of string
let delivery_handler = ref None
let register_delivery_handler handler = delivery_handler := Some handler
let find m args = let* id = Lane_addon_json.text args "instance_id" in
  match Hashtbl.find_opt m.Lane_addon_instance.entries id with Some e -> Ok e | None -> Error "unknown active instance"

(* No worker was installed. The request and failure text can include private
   paths or binding values, which stay in the caller's error. *)
let log_manual_attach_refused ~run_id error =
  let level, outcome, reason = match error with
    | Lane_addon_operation.Request_rejected _ -> Log.Warn, "rejected", "invalid request"
    | Lane_addon_operation.Policy_rejected _ -> Log.Warn, "rejected", "access denied"
    | Lane_addon_operation.Runtime_failed _ -> Log.Error, "failed", "runtime failure"
    | Lane_addon_operation.Authorization_unread _ -> Log.Error, "failed", "access could not be checked" in
  Log.LaneAddon.emit level
    ~details:(`Assoc [
      "event", `String "attach";
      "outcome", `String outcome;
      "installation_id", `Null;
      "run_id", Json_encode.string_opt run_id;
      "reason", `String reason ])
    (Printf.sprintf "manual Attach %s: %s" outcome reason)

(* One line for each accepted Observe command. The observation itself runs
   later on the worker fiber, so the line says it was asked for, not that it
   finished. Scheduled and source-driven observations do not come this way. *)
let log_observe_requested (e : Lane_addon_instance.entry) =
  Lane_addon_instance.log_event e Log.Info ~event:"observe" ~outcome:"requested"
    "observation requested"

let attach_visibility_multi_account m ~access ~keeper_caller binding =
  let* sources =
    Result.map_error (fun detail -> Lane_addon_operation.Request_rejected detail)
      (Lane_addon_sources.parse binding)
  in
  let merge left right = match left, right with
    | Lane_addon_visibility.Shared, value | value, Lane_addon_visibility.Shared -> value
    | Lane_addon_visibility.Keeper_only a, Lane_addon_visibility.Keeper_only b when String.equal a b -> Lane_addon_visibility.Keeper_only a
    | Lane_addon_visibility.Operator_only, _ | _, Lane_addon_visibility.Operator_only | Lane_addon_visibility.Keeper_only _, Lane_addon_visibility.Keeper_only _ -> Lane_addon_visibility.Operator_only in
  List.fold_left (fun result source ->
    let* current = result in
    let* restriction = match source with
      | Lane_addon_sources.Lane_output { installation_id; _ } ->
          let* visibility =
            match Lane_addon_instance.entries m |> List.filter (fun e -> match e.Lane_addon_instance.configuration with
                | Some owner -> String.equal owner.Lane_addon_retained_binding.id installation_id | None -> false) with
              | [ producer ] -> Ok producer.Lane_addon_instance.visibility
              | [] ->
                (match List.assoc_opt installation_id m.Lane_addon_instance.configuration_visibility with
                 | Some visibility -> Ok visibility
                 | None ->
                     Error
                       (Lane_addon_operation.Request_rejected
                          "upstream installation is unavailable to this caller"))
              | _ ->
                  Error
                    (Lane_addon_operation.Request_rejected "upstream installation identity is ambiguous")
          in
          let* () =
            Lane_addon_visibility.require_visibility_for_caller
              ~access ~keeper_caller ~scope:Keeper_access_scope.Private_mutate
              visibility
          in
          Ok visibility
      | Snapshot_file _ | Msx_capture _ | Dos_capture _ | Browser_document _ -> Ok Lane_addon_visibility.Shared
    in
    Ok (merge current restriction)) (Ok Lane_addon_visibility.Shared) sources

let authorized_installation m ~access ~keeper_caller ~scope id =
  let* visibility, installation = match Hashtbl.find_opt m.Lane_addon_instance.entries id with
    | Some e -> Ok (e.Lane_addon_instance.visibility, Lane_addon_instance.installation_name e)
    | None ->
        let* binding = Lane_addon_inventory.persisted_binding m id in
        Ok (binding.Lane_addon_retained_binding.read_visibility,
          Lane_addon_instance.name_installation ~instance_id:id binding.Lane_addon_retained_binding.binding_owner) in
  let+ () = Lane_addon_visibility.require_visibility_for_caller
    ~access ~keeper_caller ~scope visibility in
  installation

(* An exact-instance read checks the caller before even reporting a
   missing request id. Keep the installation that admitted this read. *)
let read_action m ~access ~keeper_caller ~config ~instance_id read_request_id =
  let* installation = authorized_installation m ~access ~keeper_caller
      ~scope:Keeper_access_scope.Private_read instance_id in
  let* request_id = read_request_id () in
  let* reading = Lane_addon_operation.runtime_result
      (Lane_addon_action_dispatch.retained_action ~config ~instance_id ~request_id) in
  match reading with
  | Lane_addon_action_dispatch.Action_held receipt -> Ok (Some (Lane_addon_action.to_json receipt), installation)
  | No_action_held -> Ok (None, installation)
  | No_instance_record -> Error (Lane_addon_operation.Request_rejected "Lane action history unavailable")

let lookup_action ~access ~keeper_caller ~config ~instance_id ~request_id =
  Eio_context.run_on_owner_domain (fun () ->
    read_action (Lane_addon_instance.manager config) ~access ~keeper_caller ~config ~instance_id
      (fun () -> Ok request_id))

let dispatch_attributed ?caller ?(access = Lane_addon_sources.Unauthenticated) ~keeper_caller ?judged_keeper ~config ~operation json = Eio_context.run_on_owner_domain (fun () ->
  let reader = { Lane_addon_visibility.access; keeper_caller } in
  let* args = Lane_addon_operation.request_result (Lane_addon_json.object_ json) in
  let allowed = match operation with
    | Lane_addon_operation.Attach -> ["manifest_path"; "run_id"; "binding"; "expected_execution_revision"]
    | Lane_addon_operation.List_live | Lane_addon_operation.Inspect_live -> []
    | Lane_addon_operation.Inspect -> ["instance_id"]
    | Lane_addon_operation.Observe | Lane_addon_operation.Detach | Lane_addon_operation.Restart | Lane_addon_operation.Retain -> ["instance_id"]
    | Lane_addon_operation.Slice -> ["run_id"; "instance_id"; "lane_id"; "since"; "until"]
    | Lane_addon_operation.Evidence -> ["instance_id"; "row_ids"; "keeper_name"; "broadcast"; "request_id"]
    | Lane_addon_operation.Act -> ["instance_id"; "expected_incarnation"; "request_id"; "action"]
    | Lane_addon_operation.Action_status -> ["instance_id"; "request_id"] in
  let names = List.map fst args in
  let* () = if List.length names <> List.length (List.sort_uniq String.compare names)
    || List.exists (fun name -> not (List.mem name allowed)) names
    then Error (Lane_addon_operation.Request_rejected "duplicate or unknown Lane request field") else Ok () in
  let* () = match operation, access with
    | Lane_addon_operation.Retain, Lane_addon_sources.Operator_configuration -> Ok ()
    | Lane_addon_operation.Retain, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) ->
        Error (Lane_addon_operation.Request_rejected "only the operator takes over a Lane instance's resources")
    | Lane_addon_operation.Restart, Lane_addon_sources.Operator_configuration -> Ok ()
    | Lane_addon_operation.Restart, (Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated) ->
        Error (Lane_addon_operation.Request_rejected "only the operator restarts a declared worker")
    | (Lane_addon_operation.Attach | Lane_addon_operation.List_live | Lane_addon_operation.Inspect | Lane_addon_operation.Inspect_live | Lane_addon_operation.Observe | Lane_addon_operation.Detach | Lane_addon_operation.Slice | Lane_addon_operation.Evidence | Lane_addon_operation.Act | Lane_addon_operation.Action_status), _ -> Ok () in
  let m = Lane_addon_instance.manager config in
  (* A durable delivery retry must authorize its saved caller before this
     lookup: its original source binding may already be gone. *)
  let* () =
    match
      match operation with
      | Lane_addon_operation.List_live | Lane_addon_operation.Inspect | Lane_addon_operation.Inspect_live | Lane_addon_operation.Slice | Lane_addon_operation.Attach | Lane_addon_operation.Evidence -> None
      | Lane_addon_operation.Action_status -> None (* [read_action] authorizes the read and returns its attribution. *)
      | Lane_addon_operation.Observe -> Some Keeper_access_scope.Private_read
      | Lane_addon_operation.Detach | Lane_addon_operation.Restart | Lane_addon_operation.Act -> Some Keeper_access_scope.Private_mutate
      | Lane_addon_operation.Retain -> Some Keeper_access_scope.Operator_admin
    with
    | None -> Ok ()
    | Some scope ->
        let* id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in
        let+ _ = authorized_installation m ~access ~keeper_caller ~scope id in
        () in
  let unattributed answer = Result.map (fun data -> data, []) answer in
  match operation with
  | Lane_addon_operation.Act -> unattributed (Lane_addon_action_dispatch.enqueue_action ?caller m args)
  | Lane_addon_operation.Action_status ->
      let* instance_id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in
      let* receipt, installation =
        read_action m ~access ~keeper_caller ~config ~instance_id (fun () ->
          Lane_addon_operation.request_result (Lane_addon_json.text args "request_id")) in
      (match receipt with
       | Some value -> Ok (value, [installation])
       | None -> Error (Lane_addon_operation.Request_rejected "unknown action request"))
  | Lane_addon_operation.List_live -> Ok (Lane_addon_snapshot.live_listing m ~reader)
  | Lane_addon_operation.Inspect ->
      let* shown = match List.assoc_opt "instance_id" args with
        | None -> Ok Lane_addon_snapshot.Every_instance
        | Some _ ->
            Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id")
            |> Result.map (fun instance_id -> Lane_addon_snapshot.One_instance instance_id) in
      Lane_addon_operation.runtime_result (Lane_addon_snapshot.snapshot m ~reader shown)
  | Lane_addon_operation.Inspect_live -> Lane_addon_operation.runtime_result (Lane_addon_snapshot.snapshot m ~reader Lane_addon_snapshot.Live_only)
  | Lane_addon_operation.Slice -> Lane_addon_snapshot.slice m ~reader args
  (* The answer names retained records by digest and holds none of their text. *)
  | Lane_addon_operation.Evidence -> unattributed (
      let* broadcast = match List.assoc_opt "broadcast" args with
        | None | Some (`Bool false) -> Ok false
        | Some (`Bool true) -> Ok true
        | Some _ -> Error (Lane_addon_operation.Request_rejected "broadcast requires a boolean") in
      let* destination = match broadcast, judged_keeper, List.assoc_opt "keeper_name" args with
        | true, Some _, (None | Some _) | true, None, Some _ ->
            Error (Lane_addon_operation.Request_rejected "choose Broadcast or one Keeper, not both")
        | true, None, None -> Ok To_broadcast
        | false, Some k, (None | Some _) -> Ok (To_keeper k)
        | false, None, (None | Some `Null) -> Ok Preserve_only
        | false, None, Some (`String raw) ->
            (match Keeper_id.Keeper_name.of_string raw with
             | Ok k -> Ok (To_keeper k)
             | Error detail ->
                 Error (Lane_addon_operation.Request_rejected (Printf.sprintf "invalid keeper_name %S: %s" raw detail)))
        | false, None, Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
            Error (Lane_addon_operation.Request_rejected "keeper_name must be a string") in
      let* broadcast_request_id = match destination, List.assoc_opt "request_id" args with
        | To_broadcast, _ ->
            let* value=Lane_addon_operation.request_result (Lane_addon_json.text args "request_id") in
            let* _valid=Lane_addon_operation.request_result (Fleet_ledger.Request_id.of_string value) in Ok (Some value)
        | (Preserve_only | To_keeper _), None -> Ok None
        | (Preserve_only | To_keeper _), Some _ -> Error (Lane_addon_operation.Request_rejected "request_id is only used with Broadcast") in
      let* id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in
      let* ids = match List.assoc_opt "row_ids" args with
        | Some (`List values) ->
            List.fold_left (fun acc -> function `String id -> let* ids = acc in Ok (id :: ids)
              | _ -> Error (Lane_addon_operation.Request_rejected "row_ids must contain strings")) (Ok []) values
        | _ -> Error (Lane_addon_operation.Request_rejected "row_ids requires an array") in
      let* () =
        match destination with
        | To_keeper keeper_name ->
          Keeper_access.judge_named_keeper
            ~caller:keeper_caller
            ~scope:Keeper_access_scope.Private_mutate
            ~allow_unregistered_for_admin:false
            ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
          |> Result.map_error Lane_addon_visibility.refused
        | Preserve_only | To_broadcast -> Ok ()
      in
      let freeze_with_visibility () =
        let* binding, visibility = match Hashtbl.find_opt m.Lane_addon_instance.entries id with
          | Some e -> Ok (Lane_addon_instance.entry_json e, e.Lane_addon_instance.visibility)
          | None ->
              let* binding = Lane_addon_inventory.persisted_binding m id in
              Ok (`Assoc binding.Lane_addon_retained_binding.binding_fields, binding.Lane_addon_retained_binding.read_visibility) in
        let* () =
          Lane_addon_visibility.require_visibility_for_caller
            ~access
            ~keeper_caller
            ~scope:Keeper_access_scope.Private_read
            visibility
        in
        let* frozen = Lane_addon_operation.runtime_result (Lane_addon_instance.offload (fun () -> Lane_addon_store.freeze m.Lane_addon_instance.store
          ~instance_id:id ~binding ~row_ids:ids)) in
        Ok (frozen, visibility) in
      let freeze () = Result.map fst (freeze_with_visibility ()) in
      (match destination with
       | Preserve_only -> freeze ()
       | To_keeper _ | To_broadcast ->
           let destination_name = match destination with
             | To_keeper _ -> "keeper" | To_broadcast -> "broadcast" | Preserve_only -> "preserve" in
           let deliver () =
             let* caller = match caller with
               | Some value when String.trim value <> "" -> Ok value
               | _ -> Error "evidence delivery requires an authenticated caller" in
             let* broadcast_request, evidence = match destination with
               | To_broadcast ->
                   let* request_id = Option.to_result ~none:"Broadcast request identity is missing" broadcast_request_id in
                   Lane_addon_fleet_broadcast.prepare_broadcast m ~base_path:config.base_path ~caller ~access
                     ~keeper_caller
                     ~instance_id:id ~request_id ~row_ids:ids
                     ~freeze:(fun () -> freeze_with_visibility () |> Result.map_error Lane_addon_operation.error_to_string)
                   |> Result.map (fun (id,evidence) -> Some id,evidence)
               | To_keeper _ | Preserve_only ->
                   let* frozen = freeze () |> Result.map_error Lane_addon_operation.error_to_string in
                   Lane_addon_instance.offload (fun () -> Lane_addon_store.publish_for_keeper
                     ~base_path:config.base_path m.Lane_addon_instance.store frozen)
                   |> Result.map (fun evidence -> None,evidence) in
             let* fields = Lane_addon_json.object_ evidence in let* prompt = Lane_addon_json.text fields "message" in
             let receipt = try (match destination with
               | To_keeper keeper_name ->
                   let* handler = match !delivery_handler with
                     | Some handler -> Ok handler | None -> Error "Keeper evidence delivery is unavailable" in
                   handler ~config ~caller ~keeper_caller ~keeper_name ~prompt
               | To_broadcast ->
                   let* request_id = match broadcast_request with
                     | Some id -> Ok id | None -> Error "Broadcast request identity is missing" in
                   let* operation=match broadcast_request_id with
                     | Some value -> Ok value | None -> Error "Broadcast operation identity is missing" in
                   let* record=Lane_addon_fleet_broadcast.admit_fleet m ~config ~caller ~access ~request_id:operation evidence in
                   let* () = if Fleet_ledger.Request_id.to_string record.workspace_request_id<>request_id then
                     Error "Fleet durable identity contradicts prepared evidence" else Ok () in
                   m.Lane_addon_instance.fleet_nudge ();
                   let delivery=match Lane_addon_fleet_broadcast.commit_fleet m ~config record with
                     | Ok delivery -> delivery
                     | Error (Lane_addon_fleet_broadcast.Fleet_pending_commit e) -> raise (Fleet_commit_pending e)
                     | Error (Lane_addon_fleet_broadcast.Fleet_uncertain_commit e) -> raise (Fleet_commit_uncertain e) in
                   Ok (Workspace_broadcast.broadcast_delivery_to_yojson delivery)
               | Preserve_only -> Error "evidence preservation has no delivery destination")
                 |> (function Ok receipt -> Delivery_receipt receipt | Error detail -> Delivery_failed detail) with
               | Eio.Cancel.Cancelled _ as exn -> raise exn
               | Fleet_commit_pending detail -> Delivery_pending_commit detail
               | Fleet_commit_uncertain detail -> Delivery_outcome_unknown detail
               | exn -> Delivery_outcome_unknown (Printexc.to_string exn) in
             Ok (evidence, receipt)
           in
           let* published, receipt = match deliver () with
             | Ok result -> Ok result
             | Error message ->
                 let* frozen = freeze () in Ok (frozen, Delivery_failed message) in
           let recipient_fields = match destination with
             | To_keeper name -> ["keeper_name", `String (Keeper_id.Keeper_name.to_string name)]
             | To_broadcast | Preserve_only -> [] in
           let delivery_fields = match receipt with
             | Delivery_receipt receipt -> ["status", `String (match destination with To_broadcast -> "committed"
                   | To_keeper _ | Preserve_only -> "accepted"); "receipt", receipt]
             | Delivery_failed message -> ["status", `String "failed"; "error", `String message]
             | Delivery_pending_commit message -> ["status",`String "pending_commit";"detail",`String message]
             | Delivery_outcome_unknown message -> ["status",`String "outcome_unknown";"error",`String message] in
           let delivery = `Assoc (("destination",`String destination_name) :: recipient_fields @ delivery_fields) in
           let delivery = match broadcast_request_id, delivery with
             | Some request_id, `Assoc fields -> `Assoc (("request_id",`String request_id) :: fields)
             | _ -> delivery in
           let* fields = Lane_addon_operation.runtime_result (Lane_addon_json.object_ published) in Ok (`Assoc (("delivery", delivery) :: fields))))
  | Lane_addon_operation.Attach -> unattributed (
      let attempt () =
      let* path = Lane_addon_operation.request_result (Lane_addon_json.text args "manifest_path") in let* run_id = Lane_addon_operation.request_result (Lane_addon_json.text args "run_id") in
      let* binding = match List.assoc_opt "binding" args with Some (`Assoc _ as value) -> Ok value
        | _ -> Error (Lane_addon_operation.Request_rejected "binding requires an object") in
      let source_access = match caller, access with
        | None, Lane_addon_sources.Operator_configuration -> Lane_addon_sources.Unauthenticated
        | None, ((Keeper _ | Unauthenticated) as access)
        | Some _, ((Operator_configuration | Keeper _ | Unauthenticated) as access) -> access in
      (* Operator configuration names packages wherever it installed them. A
         Keeper or an unauthenticated caller only reaches a manifest inside the
         workspace, checked before the file is opened. *)
      let* package = Lane_addon_instance.offload (fun () ->
          let readable = match source_access with
            | Lane_addon_sources.Operator_configuration -> Some path
            | Keeper _ | Unauthenticated ->
                Lane_addon_manifest.resolve_in_workspace ~workspace:config.Workspace.base_path path in
          match readable with
          | None -> Error (Lane_addon_operation.Request_rejected Lane_addon_manifest.outside_workspace)
          | Some path -> Lane_addon_manifest.load ~path |> Result.map_error (function
              | Lane_addon_manifest.Invalid_manifest detail -> Lane_addon_operation.Request_rejected detail
              | Io_failure detail -> Lane_addon_operation.Runtime_failed detail)) in
      let* () = Lane_addon_operation.request_result (Lane_addon_operator_authority.authorize_execution ~access:source_access package) in
      (* A catalog path can name a different package by the time the
         operator accepts its preview. Compare against the loaded value
         used below. Clients attaching by path alone still opt into latest. *)
      let* () = match List.assoc_opt "expected_execution_revision" args with
        | None -> Ok ()
        | Some _ ->
            let* expected = Lane_addon_operation.request_result (
              let* text = Lane_addon_json.text args "expected_execution_revision" in
              Agent_core_sha256.of_hex text |> Result.map_error (fun error ->
                "expected_execution_revision: " ^ Agent_core_sha256.hex_error_to_string error)) in
            if Agent_core_sha256.equal (Lane_addon_types.execution_package_revision package) expected
            then Ok ()
            else Error (Lane_addon_operation.Request_rejected "Package changed since preview. Refresh the catalog and preview it again.") in
      let* () = Lane_addon_operation.request_result (Lane_addon_sources.validate binding) in
      let* () = Lane_addon_operation.request_result (match package.binding_schema with
        | None -> Ok ()
        | Some schema -> Lane_addon_instance.offload (fun () ->
            Lane_addon_binding_schema.validate ~schema binding)) in
      let* () = Lane_addon_operation.request_result (Browser_ego_installation.validate package.worker_service binding) in
      let* sw = match Eio_context.get_root_switch_opt () with
        | Some sw -> Ok sw | None -> Error (Lane_addon_operation.Runtime_failed "server background owner unavailable") in
      Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
      let* visibility =
        match Runtime_account_access.keeper_access_environment () with
        | Runtime_account_access.Test_operator_access ->
          let* () = Lane_addon_operation.request_result (Lane_addon_sources.authorize ~workspace:config.Workspace.base_path ~access:source_access binding) in
          Lane_addon_operation.request_result (Lane_addon_binding_visibility.binding_visibility m ~access:source_access binding)
        | Runtime_account_access.Multi_account_zone _
        | Runtime_account_access.No_keeper_access ->
          attach_visibility_multi_account
            m ~access:source_access ~keeper_caller binding
      in
      (* A private attachment reads as its Keeper on every later wake.
         Operator authority may attach the binding, but must not remain the
         worker's acquisition authority. *)
      let source_access = match visibility with
        | Lane_addon_visibility.Keeper_only keeper -> Lane_addon_sources.Keeper keeper
        | Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only -> source_access in
      let* () = Lane_addon_operation.request_result (Lane_addon_sources.authorize ~workspace:config.Workspace.base_path ~access:source_access binding) in
      (* Name the package actually used to start the worker. A later catalog
         read may already point at another revision of the same path. *)
      let revision = Lane_addon_types.execution_package_revision package |> Agent_core_sha256.to_hex in
      let* entry = Lane_addon_operation.runtime_result
          (Lane_addon_attach.attach_entry ~sw m ~run_id ~package ~binding ~configuration:None
             ~webhook_actions:[] ~webhook_outputs:[] ~source_access ~visibility
             ~max_exact_in_flight:Lane_addon_config.one_exact_at_a_time) in
      let* fields = Lane_addon_operation.runtime_result (Lane_addon_json.object_ entry) in
      Ok (`Assoc (("manifest_path", `String path) :: ("execution_revision", `String revision) :: fields))) in
      let attached = attempt () in
      (match attached with
       | Ok _ -> ()
       | Error error ->
           let run_id = Result.to_option (Lane_addon_json.text args "run_id") in
           log_manual_attach_refused ~run_id error);
      attached)
  | Lane_addon_operation.Observe -> unattributed (
      let* e = Lane_addon_operation.request_result (find m args) in
      if e.Lane_addon_instance.stopping then Error (Lane_addon_operation.Request_rejected "instance is stopping or detached")
      else if not e.Lane_addon_instance.running then
        Error (Lane_addon_operation.Request_rejected (match e.Lane_addon_instance.configuration with
          | Some _ -> "worker stopped; a later configuration pass attaches its declaration again, or reports an issue when it cannot"
          | None -> "worker stopped; detach and attach again to restart"))
      else (log_observe_requested e; Lane_addon_instance.wake e; Ok (Lane_addon_instance.entry_json e)))
  | Lane_addon_operation.Restart -> unattributed (
      let* e = Lane_addon_operation.request_result (find m args) in
      (match e.Lane_addon_instance.configuration with
       | None ->
           Error (Lane_addon_operation.Request_rejected "instance has no declaration to attach it again; detach it and attach it by hand")
       | Some _ when e.Lane_addon_instance.stopping -> Error (Lane_addon_operation.Request_rejected "instance is stopping or detached")
       | Some _ ->
           (match e.Lane_addon_instance.restart_request with
            | Some _ -> ()
            | None ->
                e.Lane_addon_instance.restart_request <- Some { Lane_addon_instance.requested_at = Time_compat.now (); held_by = None };
                Lane_addon_attach.log_restart e Lane_addon_attach.Restart_requested);
           m.Lane_addon_instance.configuration_nudge ();
           Ok (`Assoc (Lane_addon_instance.restart_request_field e :: Lane_addon_instance.entry_fields e))))
  | Lane_addon_operation.Retain -> unattributed (Lane_addon_retained_cleanup.retain_unconfirmed m args)
  | Lane_addon_operation.Detach -> unattributed (
      let* id = Lane_addon_operation.request_result (Lane_addon_json.text args "instance_id") in
      let* sw = match Eio_context.get_root_switch_opt () with
        | Some sw -> Ok sw | None -> Error (Lane_addon_operation.Runtime_failed "server background owner unavailable") in
      (* Each owned transition is recoverable from its binding record.
         Cancellation releases the serializer so a later pass can reconcile. *)
      Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
        let directory = Lane_addon_declaration_files.configuration_directory config in
        (* The declaration is what keeps the worker wanted. It is checked before
           anything stops, so a change made since it was applied is refused with
           the worker still running, and it is removed only after the cleanup is
           confirmed. A cleanup that fails leaves the declaration in place and
           returns the failure. *)
        let module Files = Lane_addon_declaration_files in
        let prepare = function
          | Files.Leave_declaration outcome -> Ok (fun () -> Ok outcome)
          | Files.Remove_declaration owner ->
              let observed = Option.bind m.Lane_addon_instance.configuration_status (fun reading ->
                List.find_map (fun (d : Lane_addon_config.declaration) ->
                  if d.id = owner.id then Some d.source_revision else None)
                  reading.Lane_addon_instance.snapshot.declarations) in
              let packages = Lane_addon_instance.carried_packages m and workspace = m.Lane_addon_instance.base_path in
              let* removal = Lane_addon_operation.runtime_result (Lane_addon_instance.offload (fun () ->
                Files.check_configuration_removable ~packages ~access ~workspace ~directory ~observed owner)) in
              Ok (fun () ->
                let* outcome = Lane_addon_operation.runtime_result (Lane_addon_instance.offload (fun () ->
                  Files.remove_configuration_file ~packages ~access ~workspace ~directory removal)) in
                (match outcome with
                 | Files.Declaration_removed _ ->
                     Lane_addon_declaration.log_detach_removal
                       ~installation_id:owner.Lane_addon_retained_binding.id ~instance_id:id
                 | Files.Not_declared | Files.Declaration_absent | Files.Declaration_kept _ -> ());
                Ok outcome) in
        let answer fields outcome =
          `Assoc (fields @ ["declaration", Lane_addon_declaration_files.declaration_outcome_json outcome]) in
        match Hashtbl.find_opt m.Lane_addon_instance.entries id with
        | None ->
            let* binding = Lane_addon_inventory.persisted_binding m id in
            let* state = Lane_addon_operation.runtime_result (Lane_addon_retained_binding.lifecycle_of_fields binding.Lane_addon_retained_binding.binding_fields) in
            let removing = match state, binding.Lane_addon_retained_binding.binding_owner with
              | (Lifecycle.Detached _, None) | (Lifecycle.Attached, None) | (Lifecycle.Observing, None)
              | (Lifecycle.Failed _, None) | (Lifecycle.Detaching _, None) -> Lane_addon_declaration_files.Leave_declaration Lane_addon_declaration_files.Not_declared
              | (Lifecycle.Detached _, Some _) -> Lane_addon_declaration_files.Leave_declaration (Lane_addon_declaration_files.Declaration_kept Lane_addon_declaration_files.Instance_already_detached)
              | (Lifecycle.Attached, Some owner) | (Lifecycle.Observing, Some owner)
              | (Lifecycle.Failed _, Some owner) | (Lifecycle.Detaching _, Some owner) ->
                  let another_owner = List.exists (fun e -> match e.Lane_addon_instance.configuration with
                    | Some current -> current.Lane_addon_retained_binding.id = owner.Lane_addon_retained_binding.id | None -> false) (Lane_addon_instance.entries m) in
                  if another_owner then Lane_addon_declaration_files.Leave_declaration (Lane_addon_declaration_files.Declaration_kept Lane_addon_declaration_files.Applied_by_another_instance)
                  else Lane_addon_declaration_files.Remove_declaration owner in
            let* remove_declaration = prepare removing in
            let* outcome = Lane_addon_operation.runtime_result (Lane_addon_retained_cleanup.historical_detach ~sw ~wait:true m binding) in
            let* fields = match outcome with
              | Lane_addon_retained_cleanup.Already_detached -> Ok binding.binding_fields
              | Lane_addon_retained_cleanup.Finished (Lifecycle.Detached _ as terminal) ->
                  let record = Lane_addon_retained_binding.replace_state binding.binding_fields terminal in
                  Lane_addon_operation.runtime_result (Lane_addon_json.object_ record)
              | Lane_addon_retained_cleanup.Finished (Lifecycle.Failed failed) ->
                  Error (Lane_addon_operation.Runtime_failed (Lifecycle.failed_to_string failed))
              | Lane_addon_retained_cleanup.Finished (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _) | Lane_addon_retained_cleanup.Started ->
                  Error (Lane_addon_operation.Runtime_failed "cleanup did not finish; the declaration was kept")
              | Lane_addon_retained_cleanup.In_progress ->
                  Error (Lane_addon_operation.Request_rejected "cleanup of this instance is already in progress; repeat Detach once it ends") in
            let+ outcome = remove_declaration () in
            answer fields outcome
        | Some e ->
            let* remove_declaration = prepare (match e.Lane_addon_instance.configuration with
              | None -> Files.Leave_declaration Files.Not_declared
              | Some owner -> Files.Remove_declaration owner) in
            let* _ = Lane_addon_operation.runtime_result (Lane_addon_attach.detach_entry ~sw m e) in
            let* () = Lane_addon_operation.runtime_result (Lane_addon_instance_record.await_settled e) in
            let* outcome = remove_declaration () in
            Ok (answer (Lane_addon_instance.entry_fields e) outcome))))
let dispatch ?caller ?access ~keeper_caller ?judged_keeper ~config ~operation json =
  Result.map fst (dispatch_attributed ?caller ?access ~keeper_caller ?judged_keeper ~config ~operation json)

module For_testing = struct
  type nonrec machine_view = Lane_addon_instance.machine_view
  let machine_view_change = Lane_addon_instance.machine_view_change
  let with_change_observer observer f =
    let previous = !Lane_addon_instance.change_observer in
    Lane_addon_instance.change_observer := observer;
    Fun.protect ~finally:(fun () -> Lane_addon_instance.change_observer := previous) f
  let with_action_settled_observer observer f =
    let previous = !Lane_addon_action_dispatch.action_settled_observer in
    Lane_addon_action_dispatch.action_settled_observer := observer;
    Fun.protect ~finally:(fun () -> Lane_addon_action_dispatch.action_settled_observer := previous) f
  let await_run_stopped ~config ~instance_id =
    Eio_context.run_on_owner_domain (fun () ->
      let root = Lane_addon_instance.store_directory config in
      match Hashtbl.find_opt Lane_addon_instance.managers root with
      | None -> ()
      | Some m ->
          match Hashtbl.find_opt m.Lane_addon_instance.entries instance_id with
          | None -> ()
          | Some e ->
              let rec wait () =
                if e.Lane_addon_instance.running then (Eio.Condition.await_no_mutex e.Lane_addon_instance.changed; wait ())
              in wait ())
  let with_tool_change_handler handler f =
    let previous= !Lane_addon_instance.tool_change_handler in
    Lane_addon_instance.tool_change_handler:=handler;
    Fun.protect ~finally:(fun () -> Lane_addon_instance.tool_change_handler:=previous) f
  let with_cleanup_writer writer f = Eio.Fiber.with_binding Lane_addon_retained_cleanup.cleanup_writer_key writer f
  let with_browser_cleanup cleanup f = Eio.Fiber.with_binding Lane_addon_native_claim.browser_cleanup_key cleanup f
  let with_declaration_writer writer f = Eio.Fiber.with_binding Lane_addon_declaration_files.declaration_writer_key writer f
  type nonrec host_port = Lane_addon_instance.host_port = {
    list_requests : after:string option -> (Yojson.Safe.t, string) result;
    deliver : arguments:Yojson.Safe.t -> (Yojson.Safe.t, string) result;
  }
  type nonrec connection = Lane_addon_instance.connection = {
    observe : binding:Yojson.Safe.t -> sources:Yojson.Safe.t -> (output, string) result;
    exported_tools : unit -> Mcp_protocol.Mcp_types.tool list;
    call_exported_tool : on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> on_dispatch:(unit -> (unit, Lane_addon_call_context.host_refusal) result) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal -> model:string option -> name:string -> arguments:Yojson.Safe.t ->
      (Mcp_protocol.Mcp_types.tool_result, Lane_addon_call_context.invocation_error) result;
    explain : principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
      (Lane_addon_call_context.explained option, Lane_addon_call_context.invocation_error) result;
    action_schema : unit -> Yojson.Safe.t option;
    operator_schema : unit -> Yojson.Safe.t option;
    observation_effect : string -> Lane_addon_call_context.observation_effect;
    call_operator : admit:(unit -> (unit, Lane_addon_instance.operator_error) result) -> arguments:Yojson.Safe.t -> (Yojson.Safe.t, Lane_addon_instance.operator_error) result;
    act : arguments:Yojson.Safe.t -> (Lane_addon_action.package_result, string) result;
    stop : unit -> (Lifecycle.release, Lifecycle.failure) result;
    await_exit : unit -> string;
    resource : Lifecycle.resource;
  resolved_image : Lane_addon_engine.image_identity option;
    host : Lane_addon_instance.host_port option;
    browser : Browser_addon_client.t option;
  }
  type nonrec backend = Lane_addon_instance.backend = {
    start : sw:Eio.Switch.t -> state_owner:Lane_addon_worker_state.owner option -> instance_id:string -> installation_id:string -> package:package -> binding:Yojson.Safe.t ->
      on_authority:(Lifecycle.authority -> (unit, string) result) ->
      is_live_instance:(string -> bool) ->
      on_created:(Lane_addon_instance.connection -> unit) -> (Lane_addon_instance.connection, Lifecycle.failure) result;
    acquire : access:Lane_addon_sources.access -> store:Lane_addon_store.t -> package:package ->
      resolve_machine_output:(Machine_lane.t -> (Lane_addon_sources.machine_output, string) result) ->
    resolve_lane_output:(installation_id:string -> (Lane_addon_sources.lane_output, string) result) ->
    read_browser_document:(installation_id:string -> route:Browser_lane.route -> tab_id:int -> (Browser_lane.answer, string) result) ->
      binding:Yojson.Safe.t ->
      (Yojson.Safe.t, string) result;
    recover_stop : state_owner:Lane_addon_worker_state.owner option -> instance_id:string ->
      authority:Lifecycle.authority -> resource:Lifecycle.resource option -> (Lifecycle.release, Lifecycle.failure) result;
    package_ready : package:package -> (unit, string) result;
    condition_met : runtime:runtime -> Lifecycle.condition -> bool;
    sweep : runtime:runtime -> is_live_instance:(string -> bool) ->
      (Lane_addon_slot.sweep_item list, Lifecycle.failure) result;
  }
  let with_backend backend f = let previous = !Lane_addon_worker_backend.override in Lane_addon_worker_backend.override := Some backend;
    Fun.protect ~finally:(fun () -> Lane_addon_worker_backend.override := previous) f
  let with_action_writer write f = Eio.Fiber.with_binding Lane_addon_action_dispatch.action_writer_key write f
  let with_observation_writer write f = Eio.Fiber.with_binding Lane_addon_instance_record.observation_writer_key write f
  let with_binding_writer write f = Eio.Fiber.with_binding Lane_addon_instance_record.binding_writer_key write f
  let reset () =
    Hashtbl.iter (fun _ -> function
      | Lane_addon_configuration_pass.Running { stop } -> stop ()
      | Lane_addon_configuration_pass.Expected -> ()) Lane_addon_configuration_pass.configuration_services;
    Hashtbl.clear Lane_addon_configuration_pass.configuration_services; Hashtbl.clear Lane_addon_instance.managers;
    Hashtbl.iter (fun _ stop -> stop ()) Lane_addon_fleet_broadcast.fleet_services; Hashtbl.clear Lane_addon_fleet_broadcast.fleet_services;
    Lane_addon_fleet_broadcast.fleet_backend := None; delivery_handler := None; Lane_addon_worker_backend.sampling_factory := None; Lane_addon_exports.skill_export_handler := None;
    Lane_addon_host_cycle.web_search_runner := None
end
