open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app
open Test_app_fixture

let test_observer_reconnect_after_session_change () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 10. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener = Eio.Net.listen ~sw ~backlog:2 env#net
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, p) -> p | `Unix _ -> Alcotest.fail "expected TCP" in
  let endpoint label =
    let raw_value = label ^ "." ^ String.make 64 'a' in
    let credential = Http_client.Session_cookie { raw_value; csrf_token = "fixture" } in
    Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port ~credential ()
  in
  let first = endpoint "first" and second = endpoint "second" in
  let io = Io_domain.start ~sw ~env in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint:first in
  let cold, on_cold = Eio.Promise.create () in
  let delivered = function
    | Sse_hub.Observer_handshake { needs_cold_resync = true; _ } ->
        if not (Eio.Promise.is_resolved cold) then Eio.Promise.resolve on_cold ()
    | Sse_hub.Observer_handshake _ | Sse_hub.Observer_delivery _ | Sse_hub.Freshness _
    | Sse_hub.Fleet_event _ | Sse_hub.Raw_frame _ -> ()
  in
  Fun.protect ~finally:(fun () -> Sse_hub.shutdown hub) (fun () ->
    (match Sse_hub.sync_streams hub ~on_event:delivered [ Sse_hub.Stream_spec.default_observer ] with
    | Ok _ -> () | Error reason -> Alcotest.fail reason);
    let rec accept_http_request () =
      let flow, _ = Eio.Net.accept ~sw listener in
      let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
      match Eio.Buf_read.peek_char reader with
      | None ->
          Eio.Flow.close flow;
          accept_http_request ()
      | Some _ -> flow, reader
    in
    let serve ~cookie ~cursor ~event_id ~rotate =
      let flow, reader = accept_http_request () in
      Fun.protect ~finally:(fun () -> Eio.Flow.close flow) (fun () ->
        let request = Eio.Buf_read.line reader in
        Alcotest.(check bool) "account Observer route" true
          (String.starts_with ~prefix:"GET /api/v1/auth/events " request);
        let headers = Eio.Buf_read.lines reader |> Seq.take_while (fun s -> s <> "")
          |> Seq.filter_map (fun line ->
            Option.map (fun i ->
              String.lowercase_ascii (String.sub line 0 i),
              String.trim (String.sub line (i + 1) (String.length line - i - 1)))
              (String.index_opt line ':'))
          |> List.of_seq in
        Alcotest.(check (option string)) "effective session" (Some cookie)
          (List.assoc_opt "cookie" headers);
        Alcotest.(check (option string)) "event ID belongs to the session"
          (Option.map string_of_int cursor) (List.assoc_opt "last-event-id" headers);
        Alcotest.(check (option string)) "instance always travels with its cursor"
          (Option.map (fun _ -> "workspace") cursor)
          (List.assoc_opt "x-masc-sse-instance-id" headers);
        if rotate then Sse_hub.update_endpoint hub second;
        let handshake, _ = Sse_wire.negotiate_observer ~instance_id:"workspace"
            ~current_event_id:event_id ~headers ~last_event_id:cursor in
        let response_headers = Sse_wire.observer_response_headers handshake
          |> List.map (fun (k,v) -> k ^ ": " ^ v ^ "\r\n") |> String.concat "" in
        let frame = Sse_wire.format_event ~id:event_id {|{"type":"board_changed"}|} in
        Eio.Flow.copy_string
          ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
           ^ response_headers ^ "Connection: close\r\n\r\n" ^ frame) flow)
    in
    let cookie label = Http_client.session_cookie_name ^ "=" ^ label ^ "." ^ String.make 64 'a' in
    serve ~cookie:(cookie "first") ~cursor:None ~event_id:7 ~rotate:false;
    serve ~cookie:(cookie "first") ~cursor:(Some 7) ~event_id:8 ~rotate:true;
    serve ~cookie:(cookie "second") ~cursor:None ~event_id:9 ~rotate:false;
    Eio.Promise.await cold)

let test_sse_disconnect_uses_the_subscription_owner () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let listener =
    Eio.Net.listen ~sw ~backlog:2 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  let cli = match Cli_args.parse ~env:empty_env ~cwd:"/tmp" ["--port"; string_of_int port] with
    | Cli_args.Run cli -> cli
    | _ -> Alcotest.fail "expected fixture endpoint"
  in
  let io = Io_domain.start ~sw ~env in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint:(Local_operator_login.endpoint_of_cli cli) in
  let older = Epoch.initial in
  let current = Epoch.next older in
  let disconnected = ref [] in
  let deliver epoch = function
    | Sse_hub.Freshness { freshness = Health.Disconnected _; _ } ->
        disconnected := Epoch.to_int epoch :: !disconnected
    | _ -> ()
  in
  let sync epoch specs =
    match Sse_hub.sync_streams hub ~on_event:(deliver epoch) specs with
    | Ok _ -> ()
    | Error message -> Alcotest.fail message
  in
  Fun.protect ~finally:(fun () -> Sse_hub.shutdown hub) (fun () ->
    let desired = [ Sse_hub.Stream_spec.logs () ] in
    sync older desired;
    sync current [];
    sync current desired;
    Sse_hub.shutdown hub;
    Alcotest.(check (list int)) "unsubscribe and shutdown report to their original owners"
      [ Epoch.to_int older; Epoch.to_int current ]
      (List.rev !disconnected))

let test_machine_stream_pins_view_scope () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener =
    Eio.Net.listen ~sw ~backlog:2 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port | `Unix _ -> Alcotest.fail "expected TCP listener" in
  let request_count = ref 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      Eio.Net.accept_fork ~sw listener
        ~on_error:(function End_of_file -> () | exn -> raise exn) (fun flow _ ->
        let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
        (match String.split_on_char ' ' (Eio.Buf_read.line reader) with
        | ["GET"; "/api/v1/machines/stream?machine=dos"; _] -> ()
        | _ -> Alcotest.fail "expected machine stream GET");
        let headers = Eio.Buf_read.lines reader
          |> Seq.take_while (fun line -> line <> "") |> List.of_seq in
        let instance_headers = headers |> List.filter_map (fun line ->
          match String.split_on_char ':' line with
          | [name; value] when String.lowercase_ascii name = Sse_wire.instance_header ->
              Some (String.trim value)
          | _ -> None) in
        incr request_count;
        let frame data = Sse_wire.format_event ~event_type:"machine_frame" data in
        let expected, status, content_type, instance, body = match !request_count with
          | 1 -> [], "200 OK", "text/event-stream", "server.old", frame "old"
          | 2 -> ["server.old"], "200 OK", "text/event-stream", "server.new", frame "rejected"
          | 3 -> [], "200 OK", "text/event-stream", "server.new", frame "new"
          | 4 -> ["server.new"], "409 Conflict", "application/json", "server.new",
                 {|{"code":"observer_instance_changed"}|}
          | 5 -> [], "409 Conflict", "application/json", "server.new",
                 {|{"code":"workspace_mismatch","expected_instance":"server","observed_instance":"other"}|}
          | _ -> Alcotest.fail "a stopped machine view attempted another request" in
        Alcotest.(check (list string)) "only reconnect sends the exact pinned instance"
          expected instance_headers;
        Eio.Flow.copy_string (Printf.sprintf
          "HTTP/1.1 %s\r\nContent-Type: %s\r\n%s: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
          status content_type Sse_wire.instance_header instance (String.length body) body) flow);
      accept () in
    accept ());
  let io = Io_domain.start ~sw ~env in
  let endpoint = Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port () in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint in
  let module Machine = Masc_tui_protocol.Wire_machine_stream in
  let frames = Atomic.make [] in
  let on_event stop = function
    | Sse_hub.Raw_frame { frame; _ } -> Atomic.set frames (frame.data :: Atomic.get frames)
    | Sse_hub.Freshness
        { freshness = (Health.Disconnected { reason = Health.Http_status 409; _ }
                     | Health.Workspace_mismatch _) as rejection; _ } ->
        Eio.Promise.resolve stop rejection
    | _ -> () in
  let sync ~on_event specs = match Sse_hub.sync_streams hub ~on_event specs with
    | Ok diff -> diff | Error message -> Alcotest.fail message in
  let desired id = [ Sse_hub.Stream_spec.machine { Machine.source = Machine.Dos; id } ] in
  let start id =
    let stopped, stop = Eio.Promise.create () in
    ignore (sync ~on_event:(on_event stop) (desired id) : Sse_hub.sync_diff);
    Eio.Promise.await stopped in
  let expect_scope_rejection = function
    | Health.Disconnected { reason = Health.Http_status 409; _ } -> ()
    | _ -> Alcotest.fail "expected terminal view scope rejection" in
  Fun.protect ~finally:(fun () -> Sse_hub.shutdown hub) (fun () ->
    expect_scope_rejection (start 1);
    Alcotest.(check (list string)) "a different instance delivered no frame"
      ["old"] (List.rev (Atomic.get frames));
    let diff = sync ~on_event:ignore (desired 1) in
    Alcotest.(check int) "sync leaves a rejected view stopped" 0 (List.length diff.to_start);
    ignore (sync ~on_event:ignore [] : Sse_hub.sync_diff);
    expect_scope_rejection (start 2);
    Alcotest.(check (list string)) "a reopened view pins the new scope and stops on 409"
      ["old"; "new"] (List.rev (Atomic.get frames));
    ignore (sync ~on_event:ignore [] : Sse_hub.sync_diff);
    match start 3 with
    | Health.Workspace_mismatch { expected_instance; observed_instance } ->
        Alcotest.(check (pair string string)) "workspace refusal retains the global receipt"
          ("server", "other") (expected_instance, observed_instance)
    | _ -> Alcotest.fail "expected workspace mismatch receipt")

let test_sse_hub_stops_on_permanent_4xx () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let listener =
    Eio.Net.listen ~sw ~backlog:2 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  let request_count = Atomic.make 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
      let rec accept () =
        Eio.Net.accept_fork ~sw listener
          ~on_error:(function End_of_file -> () | exn -> raise exn)
          (fun flow _ ->
            let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
            ignore (Eio.Buf_read.line reader : string);
            Eio.Buf_read.lines reader
            |> Seq.take_while (fun line -> line <> "")
            |> Seq.iter ignore;
            let n = Atomic.fetch_and_add request_count 1 + 1 in
            let status, body =
              match n with
              | 1 -> ("404 Not Found", {|{"error":"not_found"}|})
              | 2 -> ("403 Forbidden", {|{"error":"forbidden"}|})
              | _ -> Alcotest.fail "permanent 4xx stream must not reconnect"
            in
            Eio.Flow.copy_string
              (Printf.sprintf
                 "HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                 status (String.length body) body)
              flow);
        accept ()
      in
      accept ());
  let io = Io_domain.start ~sw ~env in
  let endpoint = Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port () in
  let hub = Sse_hub.create ~io ~clock:env#clock ~endpoint in
  let run_and_expect spec expected_status =
    let stopped, resolve_stopped = Eio.Promise.create () in
    let reconnecting = Atomic.make false in
    let on_event = function
      | Sse_hub.Freshness { freshness = Health.Reconnecting _; _ } ->
          Atomic.set reconnecting true
      | Sse_hub.Freshness { freshness = Health.Disconnected { reason; _ }; _ } ->
          if not (Eio.Promise.is_resolved stopped) then
            Eio.Promise.resolve resolve_stopped reason
      | Sse_hub.Freshness
          {
            freshness =
              ( Health.Connecting | Health.Live _ | Health.Stale _
              | Health.Workspace_mismatch _ );
            _;
          }
      | Sse_hub.Observer_handshake _ | Sse_hub.Observer_delivery _
      | Sse_hub.Fleet_event _ | Sse_hub.Raw_frame _ ->
          ()
    in
    (match Sse_hub.sync_streams hub ~on_event [ spec ] with
    | Ok _ -> ()
    | Error message -> Alcotest.fail message);
    let reason = Eio.Promise.await stopped in
    Alcotest.(check bool) "no Reconnecting emitted on permanent 4xx" false
      (Atomic.get reconnecting);
    (match reason with
    | Health.Http_status actual ->
        Alcotest.(check int) "terminal Disconnected carries HTTP status"
          expected_status actual
    | Health.Connect_refused | Health.Timeout | Health.Timeout_detail _
    | Health.Stream_eof | Health.Protocol_error _ | Health.Other_io _ ->
        Alcotest.fail "expected Health.Http_status disconnect reason");
    let diff =
      match Sse_hub.sync_streams hub ~on_event [ spec ] with
      | Ok d -> d
      | Error message -> Alcotest.fail message
    in
    Alcotest.(check int) "unchanged sync does not restart rejected stream" 0
      (List.length diff.to_start);
    ignore
      (Sse_hub.sync_streams hub ~on_event:ignore []
        : (Sse_hub.sync_diff, string) result)
  in
  Fun.protect
    ~finally:(fun () -> Sse_hub.shutdown hub)
    (fun () ->
      run_and_expect (Sse_hub.Stream_spec.logs ()) 404;
      run_and_expect Sse_hub.Stream_spec.model_metrics 403;
      Alcotest.(check int) "exactly 2 total HTTP attempts (zero retries)" 2
        (Atomic.get request_count))

let test_setup_login_stream_error_and_single_delivery () =
  let sse_frame event json = "event: " ^ event ^ "\ndata: " ^ json ^ "\n\n" in
  let running_json =
    {|{"login_id":"login-001","integration_id":"vibe_acp","status":"running","invocation_verified":false}|}
  in
  let complete_json =
    {|{"login_id":"login-001","integration_id":"vibe_acp","status":"complete","invocation_verified":false,"account":"linked","authentication":"login_completed"}|}
  in
  let failed_json =
    {|{"login_id":"login-001","integration_id":"vibe_acp","status":"failed","invocation_verified":false,"message":"Login failed"}|}
  in
  let collect ~stream =
    let emitted = ref [] in
    Cmd_streams.run_setup_login_stream ~integration_id:"vibe_acp"
      ~on_interrupted:(fun ~login_id:_ err -> emitted := Error err :: !emitted)
      ~publish:(fun res -> emitted := res :: !emitted)
      ~stream ();
    List.rev !emitted
  in
  (* 1. SSE error after non-terminal "running" receipt MUST propagate Error *)
  let err_after_running =
    collect ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame "started" running_json);
        Error (Msg.Transport (Health.Other_io "connection reset")))
  in
  Alcotest.(check int) "running + stream error emits 2 events" 2
    (List.length err_after_running);
  (match err_after_running with
  | [ Ok r; Error (Msg.Transport (Health.Other_io msg)) ] ->
      Alcotest.(check string) "first event is running receipt" "running" r.status;
      Alcotest.(check string) "second event propagates stream error"
        "connection reset" msg
  | _ ->
      Alcotest.fail
        "expected [Ok running; Error Transport] when SSE drops after running");
  (* 2. Normal "running" -> "complete" stream emits "complete" EXACTLY ONCE *)
  let normal =
    collect ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame "started" running_json);
        on_chunk (sse_frame "complete" complete_json);
        Ok ())
  in
  Alcotest.(check int) "running -> complete emits exactly 2 events (no duplicate complete)" 2
    (List.length normal);
  (match normal with
  | [ Ok r1; Ok r2 ] ->
      Alcotest.(check string) "first is running" "running" r1.status;
      Alcotest.(check string) "second is complete" "complete" r2.status
  | _ -> Alcotest.fail "expected [Ok running; Ok complete]");
  (* 3. Terminal receipt followed by post-terminal transport error preserves terminal receipt once *)
  let after_terminal_err =
    collect ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame "started" running_json);
        on_chunk (sse_frame "error" failed_json);
        Error (Msg.Transport Health.Stream_eof))
  in
  Alcotest.(check int) "terminal failed suppresses trailing EOF error" 2
    (List.length after_terminal_err);
  (match after_terminal_err with
  | [ Ok r1; Ok r2 ] ->
      Alcotest.(check string) "first is running" "running" r1.status;
      Alcotest.(check string) "second is terminal failed" "failed" r2.status
  | _ -> Alcotest.fail "expected [Ok running; Ok failed]");
  (* A malformed event cannot replace the login to recover, open a page,
     accept input or give a later completion authority. *)
  let wrong name data =
    let hints = ref 0 and inputs = ref 0 and interruptions = ref [] and states = ref [] in
    Cmd_streams.run_setup_login_stream ~integration_id:"vibe_acp"
      ~on_interrupted:(fun ~login_id err -> interruptions := (login_id, err) :: !interruptions)
      ~on_output:(fun ~text:_ ~auth_url:_ ~device_code:_ -> incr hints)
      ~on_input_ready:(fun ~login_id:_ -> incr inputs)
      ~publish:(fun reply -> states := reply :: !states)
      ~stream:(fun ~on_chunk ->
        on_chunk (sse_frame "started" running_json);
        on_chunk (sse_frame name data ^ sse_frame "complete" complete_json);
        Ok ()) ();
    Alcotest.(check bool) ("interrupted at " ^ name) true
      (!hints = 0 && !inputs = 0
       && match !states, !interruptions with
          | [ Ok { status = "running"; _ } ], [ "login-001", Msg.Decode_error _ ] -> true
          | _ -> false)
  in
  List.iter (fun (name, data) -> wrong name data)
    [ "started", running_json;
      "auth_url", {|{"login_id":"other","url":"https://example.test/"}|};
      "auth_url", {|{"login_id":"login-001","text":"Open https://example.test/"}|};
      "device_code", {|{"login_id":"login-001","text":"Enter code ABCD-1234"}|};
      "device_code", {|{"login_id":"other","code":"ABCD-1234"}|};
      "input_ready", "{";
      "input_ready", {|{"login_id":"older"}|};
      "input_ready", {|{"login_id":"login-001","login_id":"login-001"}|};
      "complete", {|{"login_id":"other","integration_id":"vibe_acp","status":"complete","account":"linked","invocation_verified":false,"authentication":"authenticated"}|};
      "complete", {|{"login_id":"login-001","integration_id":"other","status":"complete","account":"linked","invocation_verified":false,"authentication":"authenticated"}|};
      "complete", {|{"login_id":"login-001","integration_id":"vibe_acp","invocation_verified":false,"authentication":"authenticated"}|};
      "complete", failed_json;
      "complete", {|{"login_id":"login-001","integration_id":"vibe_acp","status":"complete","account":"linked","invocation_verified":false,"authentication":"verified"}|};
      "error", complete_json ];
  (* 4. Empty clean stream close emits Decode_error *)
  let empty_ok = collect ~stream:(fun ~on_chunk:_ -> Ok ()) in
  (match empty_ok with
  | [ Error (Msg.Decode_error _) ] -> ()
  | _ -> Alcotest.fail "expected single Decode_error on empty login stream")

let test_model_login_control () =
  let model = Model.initial ~auth_session:Rbac.admin_session () in
  let attempt = model.runtime.models.numbered in
  let control request = Cmd.Post_model_login { attempt; login = "one"; request } in
  let key = control (Write { input = Setup_login_text "a fixture"; sequence = 2 }) in
  let admit action =
    `Assoc [ "login_id", `String "one"; "accepted", `Bool true; "action", `String action ]
  in
  Test_app_writes.with_writes ~status:202 @@ fun post ->
  let reply, _, _ = post model key (admit "input") in
  Alcotest.(check bool) "input reply carries the submission, not the line" true
    (match reply with
     | Msg.Reply_model_login_input { login = "one"; sequence = 2; result = Ok (); _ } -> true
     | _ -> false);
  let reply, after, _ = post model (control Stop) (admit "input") in
  Alcotest.(check bool) "input admission cannot acknowledge a cancellation" true
    (match reply, after.toast with
     | Msg.Reply_model_login_stop { result = Error (Msg.Decode_error _); _ },
       Some { level = Model.Toast_warning; _ } -> true
     | _ -> false);
  let _, after, _ = post model (control Stop) (admit "cancel") in
  Alcotest.(check bool) "a stop is only a request" true
    (match after.toast with Some { level = Model.Toast_info; _ } -> true | _ -> false)

let test_login_control () =
  let open Masc_tui_protocol.Wire_setup_login in
  let accepted = "accepted", `Bool true in
  let id = "login_id", `String "one" in
  let input = "action", `String "input" in
  let cancel = "action", `String "cancel" in
  let read ?(status = 202) action fields =
    Result.is_ok (decode_control ~login_id:"one" action ~status (`Assoc fields))
  in
  Alcotest.(check bool) "input and cancel receipts are distinct" true
    (read Input [ accepted; id; input ] && read Cancel [ id; cancel; accepted ]
     && not (read Cancel [ accepted; input; id ]));
  Alcotest.(check bool) "only admission for this login counts" false
    (read ~status:200 Input [ id; input; accepted ] ||
     List.exists (read Input)
       [ []; [ accepted ]; [ accepted; id; cancel ]; [ id; input; "accepted", `Bool false ];
         [ accepted; input; "login_id", `String "other" ]; [ id; input; accepted; accepted ];
         [ accepted; id; input; "error", `String "contradiction" ] ])

let test_setup_login_interruption_closes_owned_input () =
  let now = Clock.Mono.zero in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let model = ref { initial with nav = { initial.nav with overlay = Some Nav.Account } } in
  let send msg = let next, _ = Update.step ~now !model msg in model := next in
  let reply msg = send (Msg.Http_reply { epoch = !model.epoch; reply = msg }) in
  let frames = ref [] in
  let interrupted ~login_id error =
    frames := (login_id, error) :: !frames;
    reply (Msg.Reply_setup_login_interrupted
             { attempt = !model.runtime.setup_login_attempt; login_id; error })
  in
  let on_input_ready ~login_id =
    send (Msg.Setup_login_input_ready
            { epoch = !model.epoch; attempt = !model.runtime.setup_login_attempt; login_id })
  in
  let input_is_open id =
    Option.equal Nav.equal_overlay !model.nav.overlay
      (Some (Nav.Inline_action (Nav.Setup_login_input_form { login_id = id })))
    && !model.runtime.setup_login_input_ready
  in
  let event name data = "event: " ^ name ^ "\ndata: " ^ data ^ "\n\n" in
  Cmd_streams.run_setup_login_stream ~integration_id:"codex_cli" ~on_interrupted:interrupted ~on_input_ready
    ~publish:(fun result ->
      reply
        (Msg.Reply_setup_login_receipt
           { origin = Msg.Login_stream { attempt = !model.runtime.setup_login_attempt };
             result }))
    ~stream:(fun ~on_chunk ->
      on_chunk (event "started" {|{"login_id":"one","integration_id":"codex_cli","status":"running","invocation_verified":false}|});
      on_chunk "event: input_";
      on_chunk "ready\r\ndata: {}\r\n\r\n";
      let open Masc_tui_keymap.Keymap.Input in
      send (Msg.Key_event { key = Char "e"; mods = { ctrl = false; alt = false; shift = false } });
      Alcotest.(check bool) "the live login owns the input form" true (input_is_open "one");
      interrupted ~login_id:"older" (Msg.Transport Health.Stream_eof);
      Alcotest.(check bool) "a late interruption preserves another login's input" true (input_is_open "one");
      Ok ()) ();
  Alcotest.(check bool) "clean EOF emits one interruption for the observed login" true
    (!frames = [ ("one", Msg.Transport Health.Stream_eof); ("older", Msg.Transport Health.Stream_eof) ]);
  Alcotest.(check bool) "EOF clears input readiness and the owned modal" true
    (not !model.runtime.setup_login_input_ready && !model.inline_modal = None
     && Option.equal Nav.equal_overlay !model.nav.overlay (Some Nav.Account));
  Alcotest.(check bool) "EOF preserves the last server receipt" true
    (Option.fold ~none:false ~some:(fun (r : Masc_tui_protocol.Wire_setup_login.setup_login_receipt) ->
      r.login_id = "one" && r.status = "running")
      !model.runtime.setup_login)

let test_setup_login_stream_output_auth_url_input_ready_and_oauth_tick_gate () =
  let sse_event name json = "event: " ^ name ^ "\ndata: " ^ json ^ "\n\n" in
  let started_json =
    {|{"login_id":"login-042","integration_id":"codex_cli","status":"running","invocation_verified":false}|}
  in
  let complete_json =
    {|{"login_id":"login-042","integration_id":"codex_cli","status":"complete","invocation_verified":false,"account":"linked","authentication":"login_completed"}|}
  in
  let receipts = ref [] in
  let outputs = ref [] in
  let inputs_ready = ref [] in
  Cmd_streams.run_setup_login_stream ~integration_id:"codex_cli"
    ~on_interrupted:(fun ~login_id:_ err -> receipts := Error err :: !receipts)
    ~on_output:(fun ~text ~auth_url ~device_code ->
      let auth_url = (auth_url : External_url.t option :> string option) in
      outputs := (text, auth_url, device_code) :: !outputs)
    ~on_input_ready:(fun ~login_id ->
      inputs_ready := login_id :: !inputs_ready)
    ~publish:(fun res -> receipts := res :: !receipts)
    ~stream:(fun ~on_chunk ->
      on_chunk (sse_event "started" started_json);
      on_chunk
        (sse_event "output"
           {|{"stream":"stdout","text":"\u001b[36mVisit https://auth.openai.com and enter code ABCD-1234 HTTP-4000 2026-1124\u001b[0m"}|});
      on_chunk
        (sse_event "auth_url"
           {|{"login_id":"login-042","url":"https://auth.example.com/authorize?state=abc"}|});
      on_chunk
        (sse_event "device_code"
           {|{"login_id":"login-042","code":"ABCD-1234","verification_uri":"https://auth.example.com/verify"}|});
      on_chunk (sse_event "screen" {|{"text":"Paste code below:"}|});
      on_chunk (sse_event "input_ready" "{}");
      on_chunk (sse_event "complete" complete_json);
      Ok ()) ();
  let outputs = List.rev !outputs in
  let inputs_ready = List.rev !inputs_ready in
  let receipts = List.rev !receipts in
  Alcotest.(check int) "started + complete emit 2 receipts" 2
    (List.length receipts);
  Alcotest.(check int) "4 output/auth_url/device_code/screen events delivered" 4
    (List.length outputs);
  (match outputs with
  | [ (_, u1, c1); (_, u2, c2); (_, u3, c3); (t4, u4, c4) ] ->
      Alcotest.(check (option string))
        "raw output chunk does not race structured auth hints with half-URL scrape"
        None u1;
      Alcotest.(check (option string))
        "raw output chunk does not scrape unguarded device code" None c1;
      Alcotest.(check (option string)) "typed auth_url frame"
        (Some "https://auth.example.com/authorize?state=abc") u2;
      Alcotest.(check (option string)) "auth_url has no code" None c2;
      Alcotest.(check (option string)) "typed device_code verification_uri"
        (Some "https://auth.example.com/verify") u3;
      Alcotest.(check (option string)) "typed device_code code"
        (Some "ABCD-1234") c3;
      Alcotest.(check string) "screen text forwarded" "Paste code below:" t4;
      Alcotest.(check (option string)) "screen has no URL" None u4;
      Alcotest.(check (option string)) "screen has no code" None c4
  | _ -> Alcotest.fail "expected 4 output events");
  Alcotest.(check (list (option string))) "input_ready carries login_id"
    [ Some "login-042" ] inputs_ready;
  (* App.should_emit_tick: idle stays 0 Hz; a pending OAuth read deadline wakes on time *)
  let t0 = 5_000_000_000L in
  let due_idle, dl_idle =
    App.should_emit_tick ~server_read_deadline_ns:None ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "idle oauth deadline emits no tick" false due_idle;
  Alcotest.(check (option int64)) "idle oauth deadline stays 0 Hz" None dl_idle;
  let future_dl = Int64.add t0 2_000_000_000L in
  let due_wait, dl_wait =
    App.should_emit_tick ~server_read_deadline_ns:(Some future_dl) ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "future oauth deadline does not emit immediately" false
    due_wait;
  Alcotest.(check (option int64)) "future oauth deadline scheduled"
    (Some future_dl) dl_wait;
  let due_now, dl_now =
    App.should_emit_tick ~server_read_deadline_ns:(Some t0) ~now_ns:t0
      ~last_voice_tick_ns:0L ~toast_expires_ns:None ~arm_expires_ns:None
      ~voice_recording:false
  in
  Alcotest.(check bool) "elapsed oauth deadline emits tick immediately" true
    due_now;
  Alcotest.(check (option int64)) "elapsed oauth deadline consumed" None dl_now

let test_local_file_upload_confirmation () =
  let headers = ref [] and posted = ref [] in
  let on_headers received = headers := received in
  let limits = ref (503, `Assoc []) and status = ref 201 in
  let exchange ~meth ~path ~request_body =
    match meth, path with
    | "GET", "/api/v1/attachments/limits" -> Some !limits
    | "POST", "/api/v1/attachments" ->
        let upload_id = Option.get (upload_header !headers) in
        (match Random_id.parse_uuid_v7 upload_id with
         | Error e -> Alcotest.fail e | Ok _ -> ());
        posted := (upload_id, request_body) :: !posted;
        Some (!status, Tui_upload_fixture.uploaded_file ~upload_id ~bytes:request_body)
    | _ -> Alcotest.fail "unexpected upload route"
  in
  let path = Filename.temp_file "masc-attachment" ".png" in
  Fun.protect ~finally:(fun () -> Sys.remove path) @@ fun () ->
  let bytes = "image\000bytes" in
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes);
  with_loopback_exchange ~on_headers ~exchange @@ fun clock _ exec ->
  let send () =
    Http_client.upload_attachment_file ~io:exec.io ~clock ~path
      (Executor_state.current_endpoint exec)
  in
  let set_limit limit ok =
    limits := (200, `Assoc ["ok", `Bool ok;
                            "data", `Assoc ["max_bytes", `Int limit; "max_video_bytes", `Int limit]])
  in
  let refused () =
    match send () with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "unverified upload was accepted"
  in
  refused ();
  set_limit (String.length bytes) false;
  refused ();
  set_limit (String.length bytes - 1) true;
  refused ();
  Alcotest.(check int) "unconfirmed or exceeded limits prevent any POST" 0 (List.length !posted);
  set_limit (String.length bytes) true;
  status := 202;
  refused ();
  status := 201;
  (match send () with
   | Ok item -> Alcotest.(check int) "all file bytes" (String.length bytes) item.bytes
   | Error err -> Alcotest.fail (Http_client.http_error_to_string err));
  match !posted with
  | [ (second, saved); (first, pending) ] ->
      Alcotest.(check bool) "each POST is independently identified" false (String.equal first second);
      Alcotest.(check (list string)) "exact bytes on both requests" [bytes; bytes] [pending; saved]
  | _ -> Alcotest.fail "only the two explicit attempts should be sent"

let test_suspended_chat_send () =
  let headers = ref [] in
  let on_headers received = headers := received in
  let posted = ref [] in
  let exchange ~meth ~path ~request_body =
    Alcotest.(check string) "attachment POST" "POST" meth;
    Alcotest.(check string) "upload path" "/api/v1/attachments" path;
    posted := request_body :: !posted;
    let upload_id = Option.get (upload_header !headers) in
    Some (201, Tui_upload_fixture.uploaded_file ~upload_id ~bytes:request_body)
  in
  with_loopback_exchange ~on_headers ~exchange @@ fun clock _ exec ->
  let token c = Cmd_executor.execute exec (Cmd.Set_bearer_token (Some (String.make 16 c))) in
  let workspace name =
    Cmd_executor.execute exec (Cmd.Update_workspace_guard
        { instance_id = Some "same-process"; workspace_sha256 = Some name })
  in
  let pause () =
    let sender = Executor_state.current_endpoint exec in
    let epoch = Atomic.get exec.Executor_state.stream_epoch in
    fun bytes ->
      Executor_state.with_sender exec ~epoch ~sender (fun endpoint ->
        Http_client.upload_attachment ~io:exec.io ~clock ~filename:"clipboard.png"
          ~bytes endpoint)
  in
  workspace "here";
  token 'a';
  let first = pause () in
  token 'b';
  Alcotest.(check bool) "no upload to the replacement login" true
    (Option.is_none (first "old picture"));
  let second = pause () in
  workspace "elsewhere";
  Alcotest.(check bool) "no upload to the replacement workspace" true
    (Option.is_none (second "other picture"));
  let third = pause () in
  Cmd_executor.execute exec
    (Cmd.Sync_streams { epoch = Epoch.next (Atomic.get exec.stream_epoch); streams = [] });
  Alcotest.(check bool) "an old connection cannot resume" true
    (Option.is_none (third "late picture"));
  (match pause () "my picture" with
   | Some (Ok item) -> Alcotest.(check string) "upload returned"
       ("att_" ^ Agent_core_sha256.hex "my picture") item.attachment_id
   | Some (Error err) -> Alcotest.fail (Http_client.http_error_to_string err)
   | None -> Alcotest.fail "the current sender could not upload");
  Alcotest.(check (list string)) "only the current sender reached the receiver"
    [ "my picture" ] (List.rev !posted)

let test_chat_reattach_decision () =
  let delay ?(acceptance = Some Keeper_chat_operation.State_name.Running)
      ?(terminal_seen = false) ?(reattaches = 0) result =
    Cmd_streams.chat_reattach_delay ~acceptance ~terminal_seen ~reattaches
      result
  in
  let dropped = Error (Msg.Transport Health.Stream_eof) in
  Alcotest.(check (option (float 0.0))) "accepted stream dropped mid-turn reattaches"
    (Some 1.0) (delay dropped);
  Alcotest.(check (option (float 0.0)))
    "clean close without a terminal reattaches for the missed terminal" (Some 1.0)
    (delay (Ok ()));
  Alcotest.(check (option (float 0.0))) "a refused connection after acceptance waits longer"
    (Some 15.0)
    (delay ~reattaches:4 (Error (Msg.Transport Health.Connect_refused)));
  Alcotest.(check (option (float 0.0))) "reattach budget is bounded" None
    (delay ~reattaches:5 dropped);
  Alcotest.(check (option (float 0.0))) "a failure before acceptance is the submit's error"
    None (delay ~acceptance:None dropped);
  Alcotest.(check (option (float 0.0))) "a queued operation reattaches" (Some 1.0)
    (delay ~acceptance:(Some Keeper_chat_operation.State_name.Queued) dropped);
  List.iter
    (fun state ->
       let acceptance = Some state in
       Alcotest.(check (option (float 0.0)))
         "a clean cut after settled acceptance reattaches for replay"
         (Some 1.0) (delay ~acceptance (Ok ()));
       Alcotest.(check (option (float 0.0)))
         "a transport cut after settled acceptance reattaches for replay"
         (Some 1.0) (delay ~acceptance dropped);
       Alcotest.(check (option (float 0.0)))
         "a settled operation's terminal prevents a reattach"
         None (delay ~acceptance ~terminal_seen:true (Ok ())))
    [ Keeper_chat_operation.State_name.Succeeded
    ; Keeper_chat_operation.State_name.Failed
    ; Keeper_chat_operation.State_name.Cancelled ];
  Alcotest.(check (option (float 0.0))) "a terminal frame ends the stream" None
    (delay ~terminal_seen:true (Ok ()));
  Alcotest.(check (option (float 0.0))) "a 4xx is final" None
    (delay
       (Error (Msg.Http_error { status = 400; body = "bad request"; api_error = None })));
  let guard instance : Http_client.workspace_guard =
    { Http_client.expected_instance = instance; expected_workspace = Some "ws-sha" }
  in
  let same ~submitted_to current =
    Cmd_streams.chat_reattach_same_instance ~submitted_to:(guard submitted_to)
      (guard current)
  in
  Alcotest.(check bool) "the instance that accepted the request still answers" true
    (same ~submitted_to:(Some "instance-1") (Some "instance-1"));
  Alcotest.(check bool) "a restarted server is another instance" false
    (same ~submitted_to:(Some "instance-1") (Some "instance-2"));
  Alcotest.(check bool) "a guard cleared for a handshake names no instance" false
    (same ~submitted_to:(Some "instance-1") None);
  Alcotest.(check bool) "a request sent before /health named an instance" false
    (same ~submitted_to:None (Some "instance-1"));
  (* Unexpected fiber exceptions become Transport errors for Chat_stream_done
     while Eio cancellation and Io_domain.Closed propagate unchanged. *)
  (match Cmd_streams.run_chat_stream_result (fun () -> Ok ()) with
  | Ok () -> ()
  | Error _ -> Alcotest.fail "expected Ok () pass-through");
  (match
     Cmd_streams.run_chat_stream_result (fun () -> failwith "stream_boom")
   with
  | Error (Msg.Transport (Health.Other_io detail)) ->
      Alcotest.(check bool) "exception detail preserved" true
        (contains_substring ~needle:"stream_boom" detail)
  | Ok () | Error _ ->
      Alcotest.fail "expected Transport Other_io from unexpected exception");
  let closed_propagated =
    try
      ignore (Cmd_streams.run_chat_stream_result (fun () -> raise Io_domain.Closed));
      false
    with Io_domain.Closed -> true
  in
  Alcotest.(check bool) "Io_domain.Closed propagates" true closed_propagated;
  let cancel_propagated =
    try
      ignore
        (Cmd_streams.run_chat_stream_result (fun () ->
             raise (Eio.Cancel.Cancelled (Failure "stop"))));
      false
    with Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "Eio.Cancel.Cancelled propagates" true cancel_propagated

let test_github_login_stream_exception_emits_done () =
  let keeper = "alpha" in
  let m_running =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      keeper_context =
        Keeper_context_store.start_github_login ~keeper base.keeper_context;
    }
  in
  Alcotest.(check bool) "github_login starts running = true" true
    (Keeper_context_store.get_keeper ~keeper m_running.keeper_context)
      .github_login.running;
  (* 1. Non-cancel exception inside stream emits Github_login_done with Error
     and clears running = false in the store. *)
  let done_evt = ref None in
  Cmd_streams.run_github_login_stream
    ~publish_chunk:(fun _ -> ())
    ~publish_done:(fun ~observation ~error ->
      done_evt := Some (observation, error))
    ~stream:(fun ~on_chunk:_ -> failwith "gh_stream_boom");
  (match !done_evt with
  | Some (None, Some err_msg) ->
      Alcotest.(check bool) "stream exception detail preserved" true
        (contains_substring ~needle:"gh_stream_boom" err_msg);
      let m_after, _ =
        Update.step ~now:Clock.Mono.zero m_running
          (Msg.Github_login_done
             {
               epoch = m_running.epoch;
               keeper;
               observation = None;
               error = Some err_msg;
             })
      in
      let gl =
        (Keeper_context_store.get_keeper ~keeper m_after.keeper_context)
          .github_login
      in
      Alcotest.(check bool) "Github_login_done clears running = false" false
        gl.running;
      Alcotest.(check bool) "Github_login_done records error" true
        (Option.is_some gl.error)
  | Some _ | None ->
      Alcotest.fail "expected publish_done with error on stream exception");
  (* 2. Non-cancel exception raised during on_chunk also emits Github_login_done
     so running cannot get stuck true. *)
  let done_chunk_evt = ref None in
  Cmd_streams.run_github_login_stream
    ~publish_chunk:(fun _ -> failwith "chunk_boom")
    ~publish_done:(fun ~observation ~error ->
      done_chunk_evt := Some (observation, error))
    ~stream:(fun ~on_chunk ->
      on_chunk "data: {\"text\":\"Enter code ABCD-1234\"}\n\n";
      Ok ());
  (match !done_chunk_evt with
  | Some (None, Some err_msg) ->
      Alcotest.(check bool) "on_chunk exception detail preserved" true
        (contains_substring ~needle:"chunk_boom" err_msg)
  | Some _ | None ->
      Alcotest.fail "expected publish_done with error on on_chunk exception");
  (* 3. Eio.Cancel.Cancelled and Io_domain.Closed propagate unchanged. *)
  let done_on_cancel = ref false in
  let cancel_propagated =
    try
      Cmd_streams.run_github_login_stream
        ~publish_chunk:(fun _ -> ())
        ~publish_done:(fun ~observation:_ ~error:_ -> done_on_cancel := true)
        ~stream:(fun ~on_chunk:_ ->
          raise (Eio.Cancel.Cancelled (Failure "cancelled")));
      false
    with Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "Eio.Cancel.Cancelled propagates in github login stream"
    true cancel_propagated;
  Alcotest.(check bool) "Cancelled does not emit fake Github_login_done" false
    !done_on_cancel;
  let closed_propagated =
    try
      Cmd_streams.run_github_login_stream
        ~publish_chunk:(fun _ -> ())
        ~publish_done:(fun ~observation:_ ~error:_ -> ())
        ~stream:(fun ~on_chunk:_ -> raise Io_domain.Closed);
      false
    with Io_domain.Closed -> true
  in
  Alcotest.(check bool) "Io_domain.Closed propagates in github login stream"
    true closed_propagated

let suites =
  [ ( "streams"
    , [ Alcotest.test_case "Observer resumes only within the same session"
            `Quick test_observer_reconnect_after_session_change
      ; Alcotest.test_case "SSE subscriptions disconnect through their own callbacks"
            `Quick test_sse_disconnect_uses_the_subscription_owner
      ; Alcotest.test_case "machine streams pin the view scope through reconnect"
            `Quick test_machine_stream_pins_view_scope
      ; Alcotest.test_case "SSE streams stop with Disconnected on permanent HTTP 4xx"
            `Quick test_sse_hub_stops_on_permanent_4xx
      ; Alcotest.test_case "setup login stream propagates non-terminal error & delivers terminal receipt once"
            `Quick test_setup_login_stream_error_and_single_delivery
      ; Alcotest.test_case "setup login EOF closes only the matching input form"
            `Quick test_setup_login_interruption_closes_owned_input
      ; Alcotest.test_case "host input and stop admissions" `Quick test_model_login_control
      ; Alcotest.test_case "match login control admission" `Quick test_login_control
      ; Alcotest.test_case "setup login stream output/auth_url/device_code/input_ready & OAuth tick gate"
            `Quick test_setup_login_stream_output_auth_url_input_ready_and_oauth_tick_gate
      ; Alcotest.test_case "only upload a bounded file with a matching receipt" `Quick
            test_local_file_upload_confirmation
      ; Alcotest.test_case "a suspended chat send stays with its sender" `Quick
            test_suspended_chat_send
      ; Alcotest.test_case "chat stream reattach decision" `Quick
            test_chat_reattach_decision
      ; Alcotest.test_case "github login stream catches non-cancel exceptions and emits done"
            `Quick test_github_login_stream_exception_emits_done
      ] )
  ]
