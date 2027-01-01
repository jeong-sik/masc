open Alcotest

let with_gateway run =
  let base_path = Filename.temp_dir "h2-play-room-" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect ~finally:(fun () ->
    Server_auth.For_testing.restore_server_state previous_state;
    Fs_compat.remove_tree base_path) (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 @@ fun () ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
      (fun () ->
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
          let token =
            Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"guest"
            |> Authz_credential_token.Player_credential.to_string
          in
          Server_auth.For_testing.restore_server_state (Some state);
          let trust_policy = match Server_request_authority.make_trust_policy
            ~bind_host:"localhost" ~bind_port:8935 ~https_port:None ~explicit_base_url:None with
            | Ok policy -> policy
            | Error error -> fail (Server_request_authority.trust_policy_error_to_string error) in
          let handler = Server_h2_gateway.make_request_handler ~routes:(Server_routes_http.make_routes ~sw ~clock:(Eio.Stdenv.clock env)) ~trust_policy in
          let server_flow, client_flow = Eio_unix.Net.socketpair_stream ~sw () in
          let server = Eio.Fiber.fork_promise ~sw (fun () ->
            Eio.Switch.run @@ fun conn_sw ->
            Server_bootstrap_http.serve_h2_connection ~clock:(Eio.Stdenv.clock env) ~sw:conn_sw
              ~h2_request_handler:handler
              ~h2_error_handler:(Server_h2_gateway.make_error_handler ())
              (`Tcp (Eio.Net.Ipaddr.V4.loopback, 54321)) server_flow) in
          let closing = ref false in
          let client = H2_eio.Client.create_connection ~sw
            ~error_handler:(fun _ -> if not !closing then fail "H2 connection error") client_flow in
          Fun.protect ~finally:(fun () ->
            closing := true;
            Eio.Flow.shutdown client_flow `All) (fun () -> run ~base_path ~token client);
          Eio.Promise.await_exn server)))

let request ?token ?(body = "") ~meth client path =
  let result, resolve = Eio.Promise.create () in
  let headers = [":authority", "localhost:8935"; "content-type", "application/json"]
    @ (match token with None -> [] | Some token -> ["authorization", "Bearer " ^ token]) in
  let req = H2.Request.create ~scheme:"http" meth path ~headers:(H2.Headers.of_list headers) in
  let writer = H2_eio.Client.request client ~flush_headers_immediately:true req
    ~error_handler:(fun _ -> if not (Eio.Promise.is_resolved result) then
      Eio.Promise.resolve resolve (Error "stream failed"))
    ~response_handler:(fun response reader ->
      let bytes = Buffer.create 256 in
      let rec read () = H2.Body.Reader.schedule_read reader
        ~on_eof:(fun () -> Eio.Promise.resolve resolve
          (Ok (H2.Status.to_code response.status, Yojson.Safe.from_string (Buffer.contents bytes))))
        ~on_read:(fun chunk ~off ~len ->
          Buffer.add_string bytes (Bigstringaf.substring chunk ~off ~len); read ()) in
      read ()) in
  H2.Body.Writer.write_string writer body;
  H2.Body.Writer.close writer;
  match Eio.Promise.await result with Ok response -> response | Error detail -> fail detail

let member_count json =
  List.length Yojson.Safe.Util.(json |> member "members" |> to_list)

let test_room_routes () = with_gateway (fun ~base_path ~token client ->
  let path = Server_routes_http_routes_play_room.path in
  List.iter (fun meth ->
    let status, _ = request ~meth ~body:"{}" client path in
    check int "room requires a credential on H2" 401 status) [`GET; `POST];
  let status, json = request ~token ~meth:`GET client path in
  check int "room read reaches H2 handler" 200 status;
  let expected = Server_routes_http_routes_play_room.read ~base_path
    (Httpun.Request.create `GET path)
    |> Server_routes_http_routes_play_room.response ~viewer:"guest" |> snd in
  check string "H2 uses the shared viewer projection"
    (Yojson.Safe.to_string expected) (Yojson.Safe.to_string json);
  let body = {|{"action":"say","client_id":"tab-a","machine":"dos","message_id":"once","text":"hello from H2"}|} in
  let foreign = match Yojson.Safe.from_string body with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc (("expected_workspace",
        `Assoc ["base_path", `String "/foreign"; "masc_root", `String "/foreign/.masc"]) :: fields))
    | _ -> fail "fixture body" in
  let refused, _ = request ~token ~meth:`POST ~body:foreign client path in
  check int "H2 refuses foreign workspace before writing" 409 refused;
  let status, first = request ~token ~meth:`POST ~body client path in
  check int "room write reaches H2 handler" 200 status;
  let status, replay = request ~token ~meth:`POST ~body client path in
  check int "retry keeps same idempotent receipt" 200 status;
  let snapshot = match Masc.Play_room.read ~base_path ~now:(Time_compat.now ()) ~before:None with
    | Ok snapshot -> snapshot | Error error -> fail (Masc.Play_room.error_message error) in
  check int "one durable message after retry" 1 (List.length snapshot.messages);
  let message = List.hd snapshot.messages in
  check string "authenticated actor owns message" "guest" message.who;
  check string "body preserved" "hello from H2" message.text;
  let module U = Yojson.Safe.Util in
  List.iter (fun page ->
    let sent = U.member "posted" page in
    check string "sender" message.who (U.member "who" sent |> U.to_string);
    check string "sender tab" "tab-a" (U.member "client_id" sent |> U.to_string);
    check string "sent message" "once" (U.member "message_id" sent |> U.to_string);
    check int "points to stored row" message.id (U.member "row_id" sent |> U.to_int);
    check string "stored text" message.text (U.member "text" sent |> U.to_string);
    check string "stored machine" "dos" (U.member "machine" sent |> U.to_string))
    [first; replay];
  let _, page = request ~token ~meth:`GET client path in
  check bool "no client address on a history read" true (U.member "posted" page = `Null);
  let scope = { Server_play_room_events.play_client = "tab-a"; machine = Masc.Machine_lane.Dos } in
  (match Server_play_room_events.connect ~base_path ~agent_name:"guest" ~role:Masc_domain.Player
    ~narrowing:Auth.Unnarrowed ~scope ~sse_client_id:91 with
   | Ok _ -> ()
   | Error error -> fail (Masc.Play_room.error_message error));
  let join_body = {|{"action":"join","client_id":"tab-a","machine":"dos"}|} in
  let status, json = request ~token ~meth:`POST ~body:join_body client path in
  check int "active lease ignores HTTP Join" 200 status;
  check int "HTTP Join cannot replace Observer presence" 1
    (member_count json);
  let leave_body = {|{"action":"leave","client_id":"tab-a","machine":"dos"}|} in
  let status, json = request ~token ~meth:`POST ~body:leave_body client path in
  check int "active lease ignores HTTP Leave" 200 status;
  check int "HTTP Leave cannot remove Observer presence" 1
    (member_count json);
  (match Server_play_room_events.disconnect ~base_path ~agent_name:"guest" ~role:Masc_domain.Player
    ~narrowing:Auth.Unnarrowed ~scope ~sse_client_id:91 with
   | Ok _ -> ()
   | Error error -> fail (Masc.Play_room.error_message error));
  let status, json = request ~token ~meth:`POST ~body:leave_body client path in
  check int "Leave is allowed after exact disconnect" 200 status;
  check int "the final HTTP Leave removes membership" 0
    (member_count json);
  let status, _ = request ~token ~meth:`GET client (path ^ "?before=0") in
  check int "shared query validation" 400 status;
  let status, _ = request ~token ~meth:`POST ~body:"not json" client path in
  check int "shared body validation" 400 status)

let () = run "H2 Play room" ["routes", [test_case "read, write, auth and validation" `Quick test_room_routes]]
