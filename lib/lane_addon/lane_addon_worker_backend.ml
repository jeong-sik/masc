open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

let override : Lane_addon_instance.backend option ref = ref None
let sampling_factory = ref None
let register_sampling_factory factory = sampling_factory := Some factory
let prepare_sampling_handler ~store ~instance_id ~(package : package) ~binding =
  match package.model_access with
  | Model_disabled -> Ok None
  | Host_sampling ->
      let* factory = match !sampling_factory with Some factory -> Ok factory
        | None -> Error "host sampling runtime is unavailable" in
      factory ~store ~instance_id ~package ~binding |> Result.map Option.some
(* A browser worker serves its package's one source, given that source's
   table in the runtime.toml this server loaded and no other. A source whose
   table is missing does not start. *)
let browser_source_table configuration ~backend source =
  let unstarted reason = Error (Printf.sprintf "the %s browser source does not start: %s"
      (Browser_lane.Backend.to_wire backend) reason) in
  match configuration with
  | None -> unstarted "this server has not loaded a runtime.toml"
  | Some configuration -> (match Browser_configuration.source_table source configuration with
      | Some table -> Ok table
      | None -> unstarted (Printf.sprintf "the runtime.toml this server loaded has no [%s] table"
          (Browser_configuration.source_path source)))
let native_invocation_error = function
  | Lane_addon_native_worker.Protocol (Lane_addon_worker_protocol.Host_refusal refusal) -> Lane_addon_call_context.Host_refusal refusal
  | (Lane_addon_native_worker.Invalid_specification _ | Start_failed _ | Admission _
    | Protocol (Lane_addon_worker_protocol.Invalid_contract _ | Protocol_failed _ | Invalid_observation _ | Stopped)
    | Cleanup_unconfirmed _ | Stopped) as error ->
      Lane_addon_call_context.Transport_error (Lane_addon_native_worker.error_to_string error)
let container_invocation_error = function
  | Lane_addon_worker.Host_refusal refusal -> Lane_addon_call_context.Host_refusal refusal
  | (Lane_addon_worker.Stopped | Invalid_package _ | Docker_failed _ | Engine_failed _ | Control_timed_out _ | Engine_fault _ | Lifecycle _ | Protocol_failed _ | Invalid_observation _) as error ->
      Lane_addon_call_context.Transport_error (Lane_addon_worker.error_to_string error)
let backend ~store ~artifact_store ~base_path () = match !override with
  | Some backend -> backend
  | None ->
    let clock = Eio_context.get_clock_opt () in
    let control_timeout_sec = Env_config_runtime.Lane_addon_control.command_timeout_sec () in
    let scope = Agent_core_sha256.hex (Lane_addon_store.root store) in
    let stored_files = Lane_addon_stored_file.reader ~base_path in
    {
      Lane_addon_instance.start = (fun ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority ~is_live_instance ~on_created ->
        match package.execution with
        | Host_process { command_lookup; max_reply_bytes = _ } ->
            let* executable = Lane_addon_native_claim.native_package_ready ~command_lookup package
              |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* launcher = Native_addon_program.(locate Launcher) |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* clock = Option.to_result ~none:(Lifecycle.Worker_failed "native clock is unavailable") clock in
            let* fs = Option.to_result ~none:(Lifecycle.Worker_failed "native filesystem is unavailable") (Fs_compat.get_fs_opt ()) in
            let* contract = Lane_addon_worker_protocol.contract_of_package package
              |> Result.map_error (fun _ -> Lifecycle.Worker_failed "invalid native MCP contract") in
            let* () = match package.state_storage, state_owner with
              | Persistent, None -> Error (Lifecycle.Worker_failed
                  "persistent state requires a host-owned installation identity")
              | Ephemeral, Some _ -> Error (Lifecycle.Worker_failed "package did not declare persistent state")
              | Persistent, Some owner when not (Lane_addon_worker_state.belongs_to owner ~package_id:package.id) ->
                  Error (Lifecycle.Worker_failed "persistent state owner belongs to a different package")
              | Persistent, Some _ | Ephemeral, None -> Ok () in
            (* The directory exists before the worker starts, so an owner that
               another installation holds refuses the attach instead of being
               discovered by the worker's first write. *)
            let* arguments_of_command = match state_owner with
              | None -> Ok Fun.id
              | Some owner ->
                  let* directory = Lane_addon_instance.offload (fun () ->
                    Lane_addon_worker_state.ensure_native_directory ~root:(Lane_addon_store.root store) owner)
                    |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
                  Ok (Lane_addon_types.with_state_directory ~directory) in
            let* command = match arguments_of_command
                (Lane_addon_types.with_max_reply_bytes package package.command) with
              | [] -> Error (Lifecycle.Worker_failed "native command is empty")
              | (_ : string)::arguments -> Ok {Lane_addon_native_worker.executable;arguments} in
            let inherited = Browser_addon_environment.project (Unix.environment ()) in
            let* env = match package.worker_service with
              | Browser_service _ -> Ok inherited
              | Mcp_tools -> Lane_addon_instance.offload (fun () -> Runtime_process_folder.environment inherited)
                  |> Result.map (fun env -> Array.append env Lane_addon_radio_source.environment)
                  |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* cleanup_context,live_ego=match package.worker_service with
              | Mcp_tools -> Ok (None,None)
              | Browser_service backend -> Lane_addon_instance.offload (fun () ->
                  (* The browser outlives its worker; the SDK session follows
                     the worker's IPC lifetime. Its configuration rides the
                     worker's arguments, not the cleanup descriptor. *)
                  let* default=browser_source_table (Runtime.browser_configuration ()) ~backend
                    (Browser_ego_installation.table backend) in
                  let* target=Browser_ego_installation.target binding in
                  let* served=Browser_ego_installation.resolve ~backend ~default target in
                  Browser_addon_socket.context ~instance_id ~source:backend
                  |> Result.map (fun context -> Some context,Some served))
                  |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
            let* admission = Lane_addon_native_claim.prepare_native ~store ~installation_id ~instance_id ~cleanup_context ~is_live_instance in
            let retire () = Lane_addon_instance.offload (fun () -> Native_addon_lease.retire admission) |> Lane_addon_native_claim.native_result in
            (* A stop that comes before the worker answers its start ends that
               start, and then both settle this one allocation. Together, one
               removes the directory while the other reads it, and a stop that
               finds it gone in the middle reports a failure nothing retries.
               One at a time, the second finds the released record. *)
            let settling = Eio.Mutex.create () in
            let settle () = Eio.Mutex.use_ro settling (fun () -> Lane_addon_native_claim.native_settlement ~store admission) in
            let settled () = Result.map (fun (_ : Browser_addon_socket.settlement) -> ()) (settle ()) in
            (try
            Eio.Switch.check sw;
            let* () = match on_authority (Lifecycle.Native_admission {installation_id}) with
              | Ok () -> Ok ()
              | Error detail ->
                  let* () = retire () in Error (Lifecycle.Persistence_failed detail) in
            let* socket=match package.worker_service with
              | Mcp_tools -> Ok None
              | Browser_service _ ->
                  let directory=List.hd (Native_addon_lease.directories admission) in
                  (match Eio.Cancel.protect (fun () -> Lane_addon_instance.offload (fun () -> Browser_addon_socket.acquire ~admission ~directory)) with
                   | Ok socket -> Ok (Some socket)
                   | Error detail -> let* ()=retire () in
                       let* ()=settled () in Error (Lifecycle.Worker_failed detail)) in
            let command=match socket with None -> command | Some socket ->
              {command with arguments=command.arguments @ Browser_addon_socket.arguments socket
                ~max_message_bytes:(Lane_addon_types.max_reply_bytes package)
                @ (match live_ego with Some ego -> Browser_addon_live_ego.arguments ego | None -> [])} in
            let browser_client=ref None and combined_release=ref None in
            let stop_worker worker=match !combined_release with
              | Some receipt -> Ok receipt
              | None ->
                (* Orderly backend cleanup precedes the native worker's short
                   abort grace. Unknown transport cannot authorize a replay. *)
                (match !browser_client with
                 | Some client when Lane_addon_native_worker.phase worker=Lane_addon_native_worker.Serving ->
                     ignore (Browser_addon_client.call client ~on_cancel_after_dispatch:(fun () -> ()) Browser_addon_wire.Retire)
                 | None|Some _ -> ());
                Option.iter Browser_addon_client.revoke !browser_client;
                let* _receipt=Lane_addon_native_worker.stop worker
                  |> Result.map_error (fun error -> Lifecycle.Cleanup_unconfirmed (Lane_addon_native_worker.error_to_string error)) in
                let* settlement=settle () in
                let receipt=Lane_addon_native_claim.native_release ~installation_id ~instance_id settlement in
                combined_release:=Some receipt;Ok receipt in
            let wrap ~ready worker =
              let* browser=match !browser_client,socket with
                | Some client,Some _ -> Ok (Some client)
                | None,None -> Ok None
                | Some _,None -> Error "native browser socket ownership changed"
                | None,Some socket ->
                    let* client=Browser_addon_client.create ~socket_path:(Browser_addon_socket.socket_path socket)
                      ~incarnation:instance_id ~max_message_bytes:(Lane_addon_types.max_reply_bytes package)
                      ~control_timeout_sec ~available:(fun () -> Lane_addon_native_worker.phase worker=Lane_addon_native_worker.Serving) in
                    browser_client:=Some client;Ok (Some client) in
              let browser_snapshot ()=match browser with
                | None -> Ok None
                | Some client ->
                    (match Browser_addon_client.call client ~on_cancel_after_dispatch:(fun () -> ()) Browser_addon_wire.Snapshot with
                     | Ok (Browser_addon_wire.Snapshot_result snapshot) -> Ok (Some snapshot)
                     | Ok (Download_reply _|Poll_result _|Receipt|Issue_result _|Service_refusal _) -> Error "browser service readiness was refused"
                     | Error (Browser_addon_client.Unavailable detail|Outcome_unknown detail) -> Error detail) in
              let* ()=if ready then browser_snapshot () |> Result.map (fun _ -> ()) else Ok () in
              let* resource = Option.to_result ~none:"native child identity is unavailable"
                (Lane_addon_native_worker.process_identity worker) in
              let finalize_result=match socket,browser with
                | Some socket,Some client -> Some (Browser_addon_artifacts.finalize ~socket ~client ~store:artifact_store)
                | None,None | Some _,None | None,Some _ -> None in
              Ok {
                resource;browser;
                Lane_addon_instance.resolved_image=None;
                (* The manifest refuses exact outputs and asks in a browser
                   package, so only a tools worker reaches this port. *)
                Lane_addon_instance.host=(if not (uses_host_requests package) then None else Some {
                  Lane_addon_instance.list_requests=(fun ~after -> Lane_addon_native_worker.host_requests worker ~after
                    |> Result.map_error Lane_addon_native_worker.error_to_string);
                  deliver=(fun ~arguments -> Lane_addon_native_worker.host_result worker ~arguments
                    |> Result.map_error Lane_addon_native_worker.error_to_string)});
                Lane_addon_instance.exported_tools=(fun () -> Lane_addon_native_worker.exported_tools worker);
                Lane_addon_instance.action_schema=(fun () -> Lane_addon_native_worker.action_schema worker);
                Lane_addon_instance.operator_schema=(fun () -> Lane_addon_native_worker.operator_schema worker);
                Lane_addon_instance.observation_effect=(fun name -> Lane_addon_native_worker.observation_effect worker name);
                Lane_addon_instance.call_operator=(fun ~admit ~arguments -> Lane_addon_native_worker.call_operator worker ~admit ~arguments);
                Lane_addon_instance.call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~model ~name ~arguments ->
                  Lane_addon_native_worker.call_exported_tool ~on_result ~on_dispatch ?authorize ~principal ?model ?finalize_result ~stored_files worker ~name ~arguments
                  |> Result.map_error native_invocation_error);
                Lane_addon_instance.explain=(fun ~principal ~name ~arguments ->
                  Lane_addon_native_worker.explain worker ~principal ~name ~arguments |> Result.map_error native_invocation_error);
                Lane_addon_instance.act=(fun ~arguments -> Lane_addon_native_worker.act worker ~arguments |> Result.map_error Lane_addon_native_worker.error_to_string);
                Lane_addon_instance.observe=(fun ~binding ~sources ->
                  let* snapshot=browser_snapshot () in
                  match snapshot with
                  | Some snapshot -> Browser_addon_observation.of_snapshot ~observed_at:(Time_compat.now ()) snapshot
                  | None -> Lane_addon_native_worker.observe worker ~binding ~sources
                      |> Result.map_error Lane_addon_native_worker.error_to_string);
                Lane_addon_instance.stop=(fun () -> stop_worker worker);
                Lane_addon_instance.await_exit=(fun () -> match Lane_addon_native_worker.await_completion worker with
                  | Ok release -> Format.asprintf "%a" Eio.Process.pp_status release.exit_status
                  | Error error -> Lane_addon_native_worker.error_to_string error);
              } in
               match Lane_addon_native_worker.start ~sw ~clock ~installation_id ~admission ~launcher ~contract ~command
                 ~env
                 ~grace_seconds:Process_eio.child_exit_grace_seconds ~cwd:Eio.Path.(fs / package.directory)
                 ~artifact_store:store ~on_created:(fun worker ->
                   let* connection = wrap ~ready:false worker in on_created connection;Ok ()) () with
               | Ok worker ->
                   (match wrap ~ready:true worker with
                    | Ok connection -> Ok connection
                    | Error detail -> let* _receipt=stop_worker worker in
                        Error (Lifecycle.Worker_failed detail))
               | Error error -> let* () = retire () in
                   let* () = settled () in
                   Error (match error with
                    | Lane_addon_native_worker.Cleanup_unconfirmed detail -> Lifecycle.Cleanup_unconfirmed detail
                    | (Invalid_specification _ | Start_failed _ | Admission _ | Protocol _ | Stopped) as error ->
                        Lifecycle.Worker_failed (Lane_addon_native_worker.error_to_string error))
             with Eio.Cancel.Cancelled _ as exn ->
               Eio.Cancel.protect (fun () ->
                 match retire () with
                 | Error failure -> Log.Misc.error "Cancelled native retirement: %s" (Lifecycle.failure_detail failure)
                 | Ok () -> match settled () with
                   | Ok () -> ()
                   | Error failure -> Log.Misc.error "Cancelled native resources remain retained: %s" (Lifecycle.failure_detail failure));
               raise exn)
        | Container container ->
          let* sampling_handler = prepare_sampling_handler ~store ~instance_id ~package ~binding
            |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
          let recorded = ref None in
          let on_engine engine =
            let* () = on_authority (Lifecycle.Container_authority {runtime=container.runtime;engine}) in
            recorded := Some engine;Ok () in
          let wrap worker = {
            Lane_addon_instance.resource=Lifecycle.Container_resource (Lane_addon_worker.container_id worker);
             resolved_image=Some (Lane_addon_worker.image_identity worker);
            browser=None;
            host=(if not (uses_host_requests package) then None else Some {
              Lane_addon_instance.list_requests=(fun ~after -> Lane_addon_worker.host_requests worker ~after
                |> Result.map_error Lane_addon_worker.error_to_string);
              deliver=(fun ~arguments -> Lane_addon_worker.host_result worker ~arguments |> Result.map_error Lane_addon_worker.error_to_string)});
            exported_tools=(fun () -> Lane_addon_worker.exported_tools worker);
            operator_schema=(fun () -> Lane_addon_worker.operator_schema worker);
            observation_effect=(fun name -> Lane_addon_worker.observation_effect worker name);
            call_operator=(fun ~admit ~arguments -> Lane_addon_worker.call_operator worker ~admit ~arguments);
            call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~model ~name ~arguments ->
              Lane_addon_worker.call_exported_tool ~on_result ~on_dispatch ?authorize ~principal ?model ~stored_files worker ~name ~arguments
              |> Result.map_error container_invocation_error);
            explain=(fun ~principal ~name ~arguments ->
              Lane_addon_worker.explain worker ~principal ~name ~arguments |> Result.map_error container_invocation_error);
            action_schema=(fun () -> Lane_addon_worker.action_schema worker);
            act=(fun ~arguments -> Lane_addon_worker.act worker ~arguments |> Result.map_error Lane_addon_worker.error_to_string);
            observe=(fun ~binding ~sources -> Lane_addon_worker.observe worker ~binding ~sources |> Result.map_error Lane_addon_worker.error_to_string);
            stop=(fun () ->
              let* () = Lane_addon_worker.stop worker |> Result.map_error Lane_addon_worker.cleanup_failure in
              match !recorded with
              | Some engine -> Ok (Lifecycle.Released {engine;container_id=Some (Lane_addon_worker.container_id worker)})
              | None -> Error (Lifecycle.Cleanup_unconfirmed "container has no recorded engine"));
            await_exit=(fun () -> Format.asprintf "%a" Eio.Process.pp_status (Lane_addon_worker.await_exit worker)) } in
          let* clock = Option.to_result ~none:(Lifecycle.Worker_failed "container clock is unavailable") clock in
          Lane_addon_worker.start ~sw ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr
            ~installation_id ~instance_id ~package ?state_owner ~on_engine ~is_live_instance ~scope
            ~on_created:(fun worker -> on_created (wrap worker)) ~artifact_store:store ?sampling_handler ()
          |> Result.map wrap |> Result.map_error Lane_addon_worker.start_failure);
      acquire=Lane_addon_sources.acquire;
      package_ready=(fun ~package -> match package.execution with
        | Host_process { command_lookup; max_reply_bytes = _ } ->
            Lane_addon_native_claim.native_package_ready ~command_lookup package |> Result.map (fun (_ : string) -> ())
        | Container _ ->
            let* clock = Option.to_result ~none:"container clock is unavailable" clock in
            Lane_addon_worker.inspect_image ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~package ()
            |> Result.map (fun (_ : Lane_addon_engine.image_identity) -> ()) |> Result.map_error Lane_addon_worker.error_to_string);
      recover_stop=(fun ~state_owner ~instance_id ~authority ~resource -> match authority with
        | Lifecycle.Native_admission {installation_id} -> Lane_addon_native_claim.native_recover ~store ~installation_id ~instance_id
        | Container_authority {runtime;engine} ->
            let* container_id = match resource with
              | None -> Ok None | Some (Lifecycle.Container_resource id) -> Ok (Some id)
              | Some (Lifecycle.Native_resource _) -> Error (Lifecycle.Cleanup_unconfirmed "native identity cannot authorize container cleanup") in
            let* clock = Option.to_result ~none:(Lifecycle.Cleanup_unconfirmed "container clock is unavailable") clock in
            let* () = Lane_addon_worker.recover_stop ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr
              ~runtime ~instance_id ~container_id ~engine ?state_owner () |> Result.map_error Lane_addon_worker.cleanup_failure in
            Ok (Lifecycle.Released {engine;container_id}));
      condition_met=(fun ~runtime condition -> match clock with
        | None -> false
        | Some clock -> match condition with
          | Lifecycle.Engine_reachable -> Result.is_ok (Lane_addon_worker.read_engine ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime ())
          | Engine_is expected -> (match Lane_addon_worker.read_engine ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime () with
              | Ok actual -> Lifecycle.engine_equal actual expected | Error _ -> false)
          | Holder_changes holder -> Lane_addon_worker.holder_changed ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime holder);
      sweep=(fun ~runtime ~is_live_instance ->
        let* clock = Option.to_result ~none:(Lifecycle.Worker_failed "container clock is unavailable") clock in
        Lane_addon_worker.sweep ~clock ~control_timeout_sec ~mgr:Posix_spawn_process_mgr.mgr ~runtime ~scope ~is_live_instance ()) }
