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

let start_owned_server ~base_path t =
  let cli = t.Executor_state.cli in
  let discovery =
    Eio_unix.run_in_systhread (fun () ->
        Masc_server_lifecycle.discover_server_binary
          ~tui_exe:Sys.executable_name
          ~file_exists:Executable_path.regular_file_is_executable
          ~path_lookup:Executable_path.absolute_on_path
          ~base_path ~host:cli.host ~port:cli.port)
  in
  match discovery with
  | Masc_server_lifecycle.Not_found { manual_command } ->
      Error ("masc binary not found; start manually: " ^ manual_command)
  | Masc_server_lifecycle.Sibling masc_bin
  | Masc_server_lifecycle.On_path masc_bin ->
      Eio_unix.run_in_systhread (fun () ->
          Masc_server_lifecycle.start ~masc_bin ~flags:[]
            ~base_path ~host:cli.host ~port:cli.port
            ~env:(Unix.environment ()))
      |> Result.map (fun owned ->
             (match Atomic.exchange t.Executor_state.owned_server (Some owned) with
             | Some prev ->
                 (* It has ended, but its group may hold what it started. *)
                 Eio.Cancel.protect (fun () ->
                     Eio_unix.run_in_systhread (fun () ->
                         Masc_server_lifecycle.stop prev))
             | None -> ());
             owned)

let await_ready t owned =
  let answer () =
    let ep =
      Http_client.with_credential (Executor_state.current_endpoint t)
        Http_client.No_credential
    in
    (* The pool turns a host away for seconds after one refused connect, and
       this one refuses until the server listens. *)
    Io_domain.run t.Executor_state.io (fun () ->
        Masc_http_client.forget_connect_failure
          ~url:(Http_client.build_url ep ~path:Wire_common.health_path));
    match
      Http_client.get_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec:1.0
        ep ~path:Wire_common.health_path
    with
    | Ok body -> if is_health_body_ready body then Some (Ok ()) else None
    | Error error ->
        (* A server that boots refuses the connection or answers 5xx. One that
           refuses the request itself refuses the next one too. *)
        let error = Executor_http.msg_error_of_http error in
        if Msg.http_error_retryable error then None
        else Some (Error (Msg.http_error_detail error))
  in
  let child_exit () =
    Eio_unix.run_in_systhread (fun () -> Masc_server_lifecycle.exit_report owned)
  in
  let sleep () = Eio.Time.sleep t.Executor_state.clock 0.25 in
  match Masc_server_lifecycle.wait_healthy ~answer ~child_exit ~sleep with
  | Masc_server_lifecycle.Answered answer -> answer
  | Masc_server_lifecycle.Server_exited report ->
      ignore (Atomic.exchange t.Executor_state.owned_server None : _ option);
      Error
        (Printf.sprintf "%s (%s; %s)" report.status
           (Masc_server_lifecycle.describe_last_line report.last_line)
           (Masc_server_lifecycle.describe_output report.output))

let execute_start_local_server t =
  let refuse reason =
    Ui_bus.publish_stream_receipt t.Executor_state.bus
      (Msg.Server_start_result (Error reason))
  in
  match t.Executor_state.cli.base_path with
  | Ok _ | Error _ when not t.Executor_state.cli.auto_start ->
    refuse "auto-start disabled (--no-auto-start)"
  | Error why -> refuse (Workspace_root.error_message why)
  | Ok base_path ->
    Executor_state.fork_safe t (fun () ->
        if
          Atomic.compare_and_set t.Executor_state.server_start_in_flight false true
        then
          let result =
            Fun.protect
              ~finally:(fun () ->
                Atomic.set t.Executor_state.server_start_in_flight false)
              (fun () ->
                let server =
                  match Atomic.get t.Executor_state.owned_server with
                  | Some owned when Masc_server_lifecycle.is_running owned ->
                      Ok owned
                  | Some _ | None -> start_owned_server ~base_path t
                in
                Result.bind server (await_ready t))
          in
          Ui_bus.publish_stream_receipt t.Executor_state.bus
            (Msg.Server_start_result result))
