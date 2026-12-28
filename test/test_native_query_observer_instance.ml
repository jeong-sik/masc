open Alcotest
open Masc

let paths = [Server_model_metrics_stream.stream_path;
  Server_tool_metrics_series_stream.stream_path;
  Server_routes_http_routes_log_stream.stream_path]

let with_workspace f =
  Masc_test_deps.with_http_base_url (Some "http://127.0.0.1:8935") @@ fun () ->
  let bindings = ["MASC_HOST", "127.0.0.1"] in
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  List.iter (fun (name, value) -> Unix.putenv name value) bindings;
  Fun.protect ~finally:(fun () ->
    List.iter (fun (name, value) ->
      match value with
      | Some v -> Unix.putenv name v
      | None -> Unix.unsetenv name) previous;
    Server_auth.For_testing.restore_server_state previous_state;
    Server_startup_state.For_testing.restore previous_startup) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
        let base_path = Masc_test_deps.setup_test_workspace () in
        Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) (fun () ->
          Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:["connector-canary"] (fun fx ->
            Masc_test_deps.with_server_switch (fun sw ->
              let state = Mcp_server.For_testing.create_state ~base_path in
              Server_auth.publish_server_state state;
              Server_startup_state.mark_state_ready ();
              let clock = Eio.Stdenv.clock env in
              let router = Http_server_eio.Router.create ()
                |> Server_connector_changes.add_routes ~sw ~clock
                |> Server_model_metrics_stream.add_routes ~sw ~clock
                |> Server_tool_metrics_series_stream.add_routes ~sw ~clock
                |> Server_routes_http_routes_log_stream.add_routes ~sw ~clock
                |> Server_routes_http_routes_fleet_stream.add_routes ~sw ~clock in
              f ~state ~clock ~router ~fx))))))
;;

let request ?body ?(output = Buffer.create 2048) router path headers =
  let connection = Httpun.Server_connection.create (fun reqd ->
    Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
  let fields = List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") headers
    |> String.concat "" in
  let method_name, payload = match body with
    | None -> "GET", "\r\n"
    | Some text -> "POST", Printf.sprintf "Content-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
                            (String.length text) text in
  let wire = method_name ^ " " ^ path ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n" ^ fields ^ payload in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
  let authority = match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
    | Ok authority -> authority | Error _ -> fail "invalid test request authority" in
  Server_request_authority.with_current authority (fun () ->
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input)));
  let rec drain () = match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
        let length = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
          Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
          total + iov.len) 0 iovecs in
        Httpun.Server_connection.report_write_result connection (`Ok length);
        drain ()
    | `Yield -> false
    | `Close _ -> true in
  ignore (drain ());
  let lines = Buffer.contents output |> String.split_on_char '\n' in
  let status = match lines with
    | first :: _ -> (match String.split_on_char ' ' first with
      | _ :: value :: _ -> int_of_string value | _ -> fail "invalid status")
    | [] -> fail "missing response" in
  let header name = List.find_map (fun line -> match String.index_opt line ':' with
    | Some split when String.equal (String.lowercase_ascii (String.sub line 0 split)) name ->
        Some (String.trim (String.sub line (split + 1) (String.length line - split - 1)))
    | Some _ | None -> None) lines in
  status, header, drain
;;

let original = Server_observer_instance.id

let test_all_routes_require_original_instance () = with_workspace (fun ~state:_ ~clock:_ ~router ~fx ->
  let auth = Masc_test_rbac_fixture.admin_headers fx in
  List.iter (fun path ->
    let status, _, _ = request router path auth in
    check int (path ^ " requires the original instance") 400 status;
    let status, _, _ = request router path (auth @ [Sse_wire.instance_header, original;
      Sse_wire.instance_header, original]) in
    check int (path ^ " refuses a repeated instance") 400 status;
    let status, _, _ = request router path (auth @ [Sse_wire.instance_header, "foreign-instance"]) in
    check int (path ^ " refuses another run's instance") 409 status) paths)
;;

let test_admitted_streams_attest_and_release () =
  with_workspace (fun ~state:_ ~clock:_ ~router ~fx ->
  let headers =
    Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" fx
    @ [Sse_wire.instance_header, original]
  in
  List.iter (fun path ->
    let status, header, _ = request router path headers in
    check int (path ^ " admits the original instance") 200 status;
    check (option string) (path ^ " attests the original instance") (Some original) (header Sse_wire.instance_header);
    check (option string) (path ^ " preserves admitted browser origin")
      (Some "http://127.0.0.1:8935") (header "access-control-allow-origin");
    let exposed = Option.value ~default:"" (header "access-control-expose-headers")
      |> String.lowercase_ascii |> String.split_on_char ',' |> List.map String.trim in
    check bool (path ^ " exposes its attestation") true (List.mem Sse_wire.instance_header exposed);
    check bool (path ^ " exposes the advertised byte deadline") true
      (List.mem Server_mcp_transport_http_headers.observer_idle_timeout_header exposed)) paths);
  check int "an ended model query has no source subscription" 0
    (Sse.external_subscriber_count_with_prefix
       (Server_change_stream.subscription_prefix Server_model_metrics_stream.stream_path));
  check int "an ended tool query has no source subscription" 0
    (Sse.external_subscriber_count_with_prefix
       (Server_change_stream.subscription_prefix Server_tool_metrics_series_stream.stream_path))
;;

let test_a_metrics_stream_sends_each_changed_answer () =
  with_workspace (fun ~state ~clock ~router ~fx ->
    let config = Mcp_server.workspace_config state in
    let output = Buffer.create 2048 in
    let status, _, drain =
      request ~output router Server_tool_metrics_series_stream.stream_path
        (Masc_test_rbac_fixture.admin_headers fx @ [ Sse_wire.instance_header, original ])
    in
    check int "the stream is admitted" 200 status;
    let frames () =
      Buffer.contents output
      |> String.split_on_char '\n'
      |> List.filter (String.starts_with ~prefix:"data: ")
    in
    let rec wait_for count =
      ignore (drain () : bool);
      if List.length (frames ()) < count then (
        Eio.Fiber.yield ();
        wait_for count)
    in
    let calls frame =
      String.sub frame 6 (String.length frame - 6)
      |> Yojson.Safe.from_string
      |> Yojson.Safe.Util.member "total"
      |> Yojson.Safe.Util.member "call_count"
      |> Yojson.Safe.Util.to_int
    in
    Fun.protect ~finally:Tool_metrics_store.reset_for_testing (fun () ->
      Eio.Time.with_timeout_exn clock 10. (fun () -> wait_for 1);
      (match
         Tool_metrics_store.insert ~masc_root:(Workspace.masc_dir config) ~result_bytes:0
           ~failure_class:None
           { record_id = "one-call"; ts = Unix.gettimeofday () -. 1.0; tool_name = "read"
           ; disposition = "completed"; duration_ms = 2.0
           }
       with
       | Ok () -> ()
       | Error detail -> fail detail);
      Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace `Tool_metrics;
      Eio.Time.with_timeout_exn clock 10. (fun () -> wait_for 2);
      check (list int) "the first answer, then the answer with the new call" [ 0; 1 ]
        (List.map calls (frames ()))))
;;

(* The fleet stream names no Keeper, so it takes any member and asks for no
   original instance. *)
let test_the_fleet_stream_sends_a_scan () = with_workspace (fun ~state:_ ~clock ~router ~fx ->
  let path = Fleet_stream.stream_path in
  let status, _, _ = request router path [] in
  check int "an anonymous reader is refused" 401 status;
  let output = Buffer.create 2048 in
  let status, _, drain = request ~output router path (Masc_test_rbac_fixture.worker_headers fx) in
  check int "a member reads it" 200 status;
  let rec wait () =
    ignore (drain () : bool);
    if not (String_util.contains_substring (Buffer.contents output) {|"event":"snapshot"|})
    then (Eio.Fiber.yield (); wait ()) in
  Eio.Time.with_timeout_exn clock 10. wait)
;;

(* Removing a Keeper that has only a manifest writes no metadata, so no Owner
   says it left. An open stream still has to stop counting it. *)
let test_the_fleet_stream_follows_a_removed_manifest () = with_workspace (fun ~state ~clock ~router ~fx ->
  let config = Mcp_server.workspace_config state in
  (* A removal reads the backlog for Tasks the Keeper still holds. *)
  let (_ : string) = Workspace.init config ~agent_name:None in
  let base_path = config.Workspace.base_path in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers;
  Fs_compat.mkdir_p
    (Filename.dirname (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path));
  Out_channel.with_open_bin (Filename.concat keepers "declared-only.toml") (fun channel ->
    output_string channel
      "[keeper]\nactivation_mode = \"autonomous\"\ninstructions = \"answer\"\n");
  Eio.Switch.run @@ fun owners_sw ->
  (match
     Keeper_owner_registry.install_from_store ~sw:owners_sw ~operation_runner:None config
   with
   | Ok count -> check int "the declared Keeper has no Owner" 0 count
   | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
  let output = Buffer.create 2048 in
  let status, _, drain =
    request ~output router Fleet_stream.stream_path (Masc_test_rbac_fixture.worker_headers fx) in
  check int "a member reads it" 200 status;
  let sent text =
    let rec wait () =
      ignore (drain () : bool);
      if not (String_util.contains_substring (Buffer.contents output) text)
      then (Eio.Fiber.yield (); wait ())
    in
    Eio.Time.with_timeout_exn clock 10. wait
  in
  sent {|"event":"snapshot"|};
  sent {|"bootable_count":1|};
  (match
     Keeper_configuration_removal.submit ~config ~keeper_name:"declared-only" ~actor:"operator"
       ~cleanup:(fun _ -> Ok ())
   with
   | Ok receipt ->
       check bool "the manifest is removed" true
         (receipt.Keeper_configuration_removal.state = Keeper_configuration_removal.Removed)
   | Error error -> fail (Keeper_configuration_removal.error_to_string error));
  sent {|"event":"changed"|};
  sent {|"bootable_count":0|})
;;

let test_connector_instance () = with_workspace (fun ~state:_ ~clock:_ ~router ~fx ->
  let path = "/api/v1/connector-changes" in
  let query = path ^ "?keeper=connector-canary&provider=github" in
  let auth = Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx in
  let status, _, _ = request router query (Masc_test_rbac_fixture.worker_headers fx) in
  check int "reading an account selection requires an administrator" 403 status;
  let status, _, _ = request router (query ^ "&provider=slack") auth in
  check int "ambiguous selection refused" 400 status;
  let status, _, _ = request router query auth in
  check int "an operator entry alone cannot create a Keeper" 404 status;
  let post headers =
    let status, _, _ = request ~body:"{}" router path (auth @ headers) in status in
  check int "the selected instance is required" 400 (post []);
  let pinned = [Sse_wire.instance_header, original] in
  let status, _, _ = request router query (auth @ pinned @ pinned) in
  check int "an ambiguous picker instance is refused" 400 status;
  check int "a valid instance still needs a selection" 400 (post pinned);
  let earlier = [Sse_wire.instance_header, "an-earlier-run"] in
  let status, _, _ = request router query (auth @ earlier) in
  check int "an earlier run's instance is refused before listing accounts" 409 status;
  check int "an earlier run's instance is refused before parsing the selection" 409 (post earlier))
;;

let () = run "native query original observer instance" [Server_connector_change_cases.cases; "authority", [
  test_case "private catalog reader and workspace-bound POST" `Quick test_connector_instance;
  test_case "all three actual routes require the original instance" `Quick test_all_routes_require_original_instance;
  test_case "admitted streams attest and release" `Quick test_admitted_streams_attest_and_release;
  test_case "a metrics stream sends each changed answer" `Quick test_a_metrics_stream_sends_each_changed_answer;
  test_case "the fleet stream sends a scan" `Quick test_the_fleet_stream_sends_a_scan;
  test_case "the fleet stream follows a removed manifest" `Quick test_the_fleet_stream_follows_a_removed_manifest]]
