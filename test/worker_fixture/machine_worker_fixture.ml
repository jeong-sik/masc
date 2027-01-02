open Alcotest

(* The saved-slot cap the workers read from their manifests; these tests
   save far fewer, so it never refuses here. *)
let slot_cap =
  match Machine_checkpoint.slot_cap_of_int 100 with
  | Ok cap -> cap
  | Error message -> failwith message
;;

(* Real SDK stdio worker under an attached Runtime installation. Only container
   creation is substituted; seat calls still cross discovery and lane_call. *)
let with_worker ?other_backend ~machine ~create ~clock ~sw ~base_path f =
  let module Lane_addon_operation = Masc.Lane_addon_operation in
  let module Lane_addon_exports = Masc.Lane_addon_exports in
  let module Lane_addon_runtime = Masc.Lane_addon_runtime in
  let module Transport = Mcp_protocol_eio.Stdio_transport in
  let module Client = Mcp_protocol_eio.Generic_client.Make (Transport) in
  let module S = Mcp_protocol.Mcp_types in
  let unwrap = function Ok value -> value | Error message -> fail message in
  let config = Masc.Workspace.default_config base_path in
  let request_source, request_sink = Eio_unix.pipe sw in
  let response_source, response_sink = Eio_unix.pipe sw in
  let max_reply_bytes = 4194304 in
  let transport = Transport.create ~stdin:response_source ~stdout:request_sink ~max_size:max_reply_bytes () in
  let client = Client.create ~transport ~clock () in
  Eio.Fiber.first
    (fun () -> Mcp_protocol_eio.Server.run (create ~base_path ~max_reply_bytes ~slot_cap ())
      ~stdin:request_source ~stdout:response_sink ~clock ())
    (fun () ->
      ignore (unwrap (Client.initialize client ~client_name:"machine-fixture" ~client_version:"1"));
      let tools = unwrap (Client.list_tools_all client) in
      let control_ports = ["lane_observe";Lane_addon_call_context.tool_name;
        Lane_addon_call_context.effects_tool;
        Machine_controller_contract.snapshot_tool;Machine_controller_contract.release_tool;
        Machine_input_history.tool_name] in
      let names = List.filter_map (fun (tool : S.tool) ->
        if List.mem tool.name control_ports then None else Some tool.name) tools in
      (* Read the worker's declaration the way the worker protocol does. *)
      let effects = if List.exists (fun (tool : S.tool) ->
          tool.name = Lane_addon_call_context.effects_tool
          && Lane_addon_call_context.supports_effects_tool tool.input_schema) tools then
          let reply = unwrap (Client.call_tool client ~name:Lane_addon_call_context.effects_tool
            ~arguments:(`Assoc []) ()) in
          unwrap (Lane_addon_call_context.effects_of_json
            ~listed:(List.map (fun (tool : S.tool) -> tool.name) tools)
            (Option.value ~default:`Null reply.S.structured_content))
        else [] in
      let mutex = Eio.Mutex.create () in
      let rpc ~name ~arguments = Client.call_tool client ~name ~arguments () in
      let call name arguments = Eio.Mutex.use_ro mutex (fun () -> rpc ~name ~arguments) in
      let backend : Lane_addon_runtime.For_testing.backend = {
        package_ready=(fun ~package:_ -> Ok ());
        recover_stop=(fun ~state_owner:_ ~instance_id:_ ~authority ~resource ->
      match authority,resource with
      | Masc.Lane_addon_lifecycle.Container_authority {engine;_},None ->
          Ok (Masc.Lane_addon_lifecycle.Released {engine;container_id=None})
      | Masc.Lane_addon_lifecycle.Container_authority {engine;_},Some (Masc.Lane_addon_lifecycle.Container_resource id) ->
          Ok (Masc.Lane_addon_lifecycle.Released {engine;container_id=Some id})
      | Masc.Lane_addon_lifecycle.Container_authority _,Some (Masc.Lane_addon_lifecycle.Native_resource _)
      | Masc.Lane_addon_lifecycle.Native_admission _,(None | Some _) ->
          Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "container fixture cannot release native resources"));
        condition_met = (fun ~runtime:_ _ -> true);
        sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok []);
        acquire=(fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ -> Ok (`List []));
        start=(fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~(package : Masc.Lane_addon_types.package) ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
          let store = Masc.Lane_addon_store.create
            ~root:(Filename.concat (Masc.Workspace.masc_dir config) "lane-addons") in
          let history = Masc.Lane_addon_machine_history.create () in
          let connection : Lane_addon_runtime.For_testing.connection = {browser=None;
            await_exit = (fun () -> Eio.Fiber.await_cancel ());
            resolved_image = (match Masc.Lane_addon_engine.image_of_inspect Masc.Lane_addon_types.Docker
              ("sha256:" ^ String.make 64 'a') with
              | Ok image -> Some image | Error message -> fail message);
                        host = None; resource=Masc.Lane_addon_lifecycle.Container_resource instance_id;
            exported_tools=(fun () -> List.filter (fun (tool : S.tool) ->
              List.mem tool.name package.exported_tools) tools);
            call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~model:_ ~name ~arguments ->
              Masc.Lane_addon_worker_invocation.run ~invocation:package.tool_invocation
                ~authorize ~principal ~model:None ~files:Lane_addon_call_context.no_files ~name ~arguments
                ~call:(fun ~check ~name ~arguments -> Eio.Mutex.use_ro mutex (fun () ->
                  match Option.fold ~none:(Ok ()) ~some:(fun recheck -> recheck ()) check with
                  | Error why -> Error (Lane_addon_call_context.Host_refusal why)
                  | Ok () ->
                    let open Result.Syntax in
                    let* () = on_dispatch () |> Result.map_error (fun why -> Lane_addon_call_context.Host_refusal why) in
                    rpc ~name ~arguments
                    |> Result.map_error (fun detail -> Lane_addon_call_context.Transport_error detail)
                    |> Result.map (fun result -> on_result result;result))));
            observe=(fun ~binding ~sources -> Eio.Mutex.use_ro mutex (fun () ->
              let open Result.Syntax in
              let* result = rpc ~name:"lane_observe" ~arguments:(`Assoc ["binding",binding;"sources",sources]) in
              let* () = if result.is_error=Some true then Error (Agent_core.Mcp.text_of_tool_result result) else Ok () in
              let* output = match result.structured_content with
                | Some packet -> Eio_unix.run_in_systhread (fun () -> Masc.Lane_addon_packet.decode ~store packet)
                | None -> Error "worker omitted observation packet" in
              Masc.Lane_addon_machine_history.retain history ~store ~instance_id
                ~max_response_bytes:(Masc.Lane_addon_types.max_reply_bytes package) ~call:rpc output));
            explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
            operator_schema=(fun () -> None);
            observation_effect=(fun name -> match List.assoc_opt name effects with
              | Some declared -> declared
              | None -> Lane_addon_call_context.May_change);
            call_operator=(fun ~admit:_ ~arguments:_ -> Error Masc.Lane_addon_worker_protocol.Operator_unavailable);
            action_schema=(fun () -> None);
            act=(fun ~arguments:_ -> Error "no fixture action port");
            stop=(fun () -> Ok (Masc.Lane_addon_lifecycle.Released {engine=Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine";container_id=Some (instance_id)}))
          } in
          ignore (on_authority (Masc.Lane_addon_lifecycle.Container_authority {runtime=Masc.Lane_addon_types.Docker;engine=Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine"}));
          on_created connection; Ok connection)
      } in
      let backend = match other_backend with
        | None -> backend
        | Some (other : Lane_addon_runtime.For_testing.backend) ->
            { other with start=(fun ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority ~is_live_instance ~on_created ->
                let selected = if package.Masc.Lane_addon_types.id = machine ^ "-fixture"
                  then backend else other in
                selected.start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority ~is_live_instance ~on_created) }
      in
      Lane_addon_runtime.For_testing.with_backend backend (fun () ->
        let manifest = Filename.concat base_path (machine ^ "-fixture.toml") in
        Out_channel.with_open_bin manifest (fun channel -> output_string channel (Printf.sprintf {|id = "%s-fixture"
revision = "fixture-1"
title = "Machine fixture"
image = "fixture/%s"
command = ["worker"]
contributions = ["observe"]
[world.tools]
invocation = "host_context"
export = [%s]
[resources]
cpus = 1.0
memory_bytes = 536870912
pids = 32
max_reply_bytes = %d
|} machine machine (String.concat "," (List.map (Printf.sprintf "%S") names)) max_reply_bytes));
        let attached = Lane_addon_runtime.dispatch ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
          ~access:Masc.Lane_addon_sources.Operator_configuration ~config
          ~operation:Lane_addon_operation.Attach (`Assoc ["manifest_path",`String manifest;
            "run_id",`String "seat";"binding",`Assoc ["sources",`List []]])
          |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
        let id = Yojson.Safe.Util.(attached |> member "instance_id" |> to_string) in
        let rec ready () =
          let reading = Lane_addon_exports.tool_export_snapshot ~config ~access:Masc.Lane_addon_sources.Unauthenticated ~reserved:[] in
          if List.length reading.exports = List.length names then () else (Eio.Time.sleep clock 0.001; ready ()) in
        ready ();
        (* Export listing precedes the first completed observation, and machine
           routes read a completed one: readiness must cover both, or the
           first seat read races the observation cycle. *)
        (match names with
         | [] -> ()
         | name :: _ ->
           let rec observed () =
             match Lane_addon_exports.observation_for_export ~config ~access:Masc.Lane_addon_sources.Unauthenticated ~name with
             | Ok (Some _) -> ()
             | _ -> Eio.Time.sleep clock 0.001; observed () in
           observed ());
        let invoke ~principal ~controller ~name ~arguments =
          call Lane_addon_call_context.tool_name
            (Lane_addon_call_context.to_json_with_controller ~controller ~principal ~tool:name ~arguments) in
        let detach () = ignore (Lane_addon_runtime.dispatch ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
          ~access:Masc.Lane_addon_sources.Operator_configuration
          ~config ~operation:Lane_addon_operation.Detach (`Assoc ["instance_id",`String id])
          |> Result.map_error Lane_addon_operation.error_to_string |> unwrap) in
        f ~invoke ~detach))


let with_dos ~clock ~sw ~base_path f =
  with_worker ~machine:"dos"
    ~create:(fun ~base_path ~max_reply_bytes ~slot_cap () ->
      Dos_addon_worker.create ~base_path ~max_reply_bytes ~slot_cap ())
    ~clock ~sw ~base_path f

let with_msx ?other_backend ~clock ~sw ~base_path f =
  with_worker ?other_backend ~machine:"msx"
    ~create:Msx_addon_worker.create ~clock ~sw ~base_path
    (fun ~invoke ~detach ->
      f ~invoke:(fun ~principal ~name ~arguments -> invoke ~principal ~controller:None ~name ~arguments) ~detach)
