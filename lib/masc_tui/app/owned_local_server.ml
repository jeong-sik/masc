open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let is_health_body_ready body =
  match Yojson.Safe.from_string body with
  | json -> (
      match Wire_common.decode_server_health json with
      | Ok health -> (
          health.ok
          &&
          match health.ready with
          | Some false -> false
          | Some true | None -> true)
      | Error _ -> false)
  | exception Yojson.Json_error _ -> false

let stop_owned_server_async owned =
  Eio.Cancel.protect (fun () ->
      Eio_unix.run_in_systhread (fun () ->
          Masc_server_lifecycle.stop owned ~grace_sec:5.0))

let execute_start_local_server t =
  if not t.Executor_state.cli.auto_start then
    Ui_bus.publish_stream_receipt t.Executor_state.bus
      (Msg.Server_start_result (Error "auto-start disabled (--no-auto-start)"))
  else
    Executor_state.fork_safe t (fun () ->
        let discovery =
          Eio_unix.run_in_systhread (fun () ->
              Masc_server_lifecycle.discover_server_binary
                ~tui_exe:Sys.executable_name
                ~file_exists:Executable_path.regular_file_is_executable
                ~path_lookup:Executable_path.absolute_on_path
                ~base_path:t.Executor_state.cli.base_path ~host:t.Executor_state.cli.host ~port:t.Executor_state.cli.port)
        in
        match discovery with
        | Masc_server_lifecycle.Not_found { manual_command } ->
            Ui_bus.publish_stream_receipt t.Executor_state.bus
              (Msg.Server_start_result
                 (Error
                    ("masc binary not found; start manually: " ^ manual_command)))
        | Masc_server_lifecycle.Sibling masc_bin
        | Masc_server_lifecycle.On_path masc_bin -> (
            let start_res =
              Eio_unix.run_in_systhread (fun () ->
                  Masc_server_lifecycle.start ~masc_bin ~flags:[]
                    ~base_path:t.Executor_state.cli.base_path ~host:t.Executor_state.cli.host
                    ~port:t.Executor_state.cli.port ~env:(Unix.environment ()))
            in
            match start_res with
            | Error err ->
                Ui_bus.publish_stream_receipt t.Executor_state.bus (Msg.Server_start_result (Error err))
            | Ok owned -> (
                (match Atomic.exchange t.Executor_state.owned_server (Some owned) with
                | Some prev -> stop_owned_server_async prev
                | None -> ());
                let health_ok () =
                  let ep =
                    Http_client.with_credential (Atomic.get t.Executor_state.endpoint)
                      Http_client.No_credential
                  in
                  match
                    Http_client.get_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec:1.0
                      ep ~path:Wire_common.health_path
                  with
                  | Ok body -> is_health_body_ready body
                  | Error _ -> false
                in
                let child_exit () =
                  Eio_unix.run_in_systhread (fun () ->
                      Masc_server_lifecycle.exit_report owned)
                in
                let sleep () = Eio.Time.sleep t.Executor_state.clock 0.25 in
                match
                  Masc_server_lifecycle.wait_healthy ~health_ok ~child_exit
                    ~attempts:40 ~sleep
                with
                | Masc_server_lifecycle.Ready ->
                    Ui_bus.publish_stream_receipt t.Executor_state.bus (Msg.Server_start_result (Ok ()))
                | Masc_server_lifecycle.Server_exited report ->
                    ignore (Atomic.exchange t.Executor_state.owned_server None : _ option);
                    let detail =
                      Printf.sprintf "%s (%s; %s)" report.status
                        (Masc_server_lifecycle.describe_last_line
                           report.last_line)
                        (Masc_server_lifecycle.describe_output report.output)
                    in
                    Ui_bus.publish_stream_receipt t.Executor_state.bus
                      (Msg.Server_start_result (Error detail))
                | Masc_server_lifecycle.Timed_out attempts ->
                    (match Atomic.exchange t.Executor_state.owned_server None with
                    | Some srv -> stop_owned_server_async srv
                    | None -> stop_owned_server_async owned);
                    let detail =
                      Printf.sprintf "server not healthy after %d probes (%s)"
                        attempts
                        (Masc_server_lifecycle.describe_output
                           (Masc_server_lifecycle.startup_output owned))
                    in
                    Ui_bus.publish_stream_receipt t.Executor_state.bus
                      (Msg.Server_start_result (Error detail)))))
