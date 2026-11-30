(** WebSocket Transport Unit Tests

    Tests session registry management, outbound delivery, and cleanup
    logic.
    HTTP upgrade integration is tested separately (E2E). *)

module Ws = Server_mcp_transport_ws

let test_initial_session_count () =
  Eio_main.run (fun _env ->
    let count = Ws.session_count () in
    Alcotest.(check bool) "count is non-negative" true (count >= 0))

let test_close_all_empty () =
  Eio_main.run (fun _env ->
    let closed = Ws.close_all () in
    Alcotest.(check int) "close_all on empty returns 0" 0 closed)

let test_sha1_produces_20_bytes () =
  let result = Agent_core_sha1.raw_digest_string "test" in
  Alcotest.(check int) "SHA1 raw length" 20 (String.length result)

let test_sha1_deterministic () =
  let r1 = Agent_core_sha1.raw_digest_string "hello" in
  let r2 = Agent_core_sha1.raw_digest_string "hello" in
  Alcotest.(check string) "SHA1 deterministic" r1 r2

let test_sha1_different_inputs () =
  let r1 = Agent_core_sha1.raw_digest_string "a" in
  let r2 = Agent_core_sha1.raw_digest_string "b" in
  Alcotest.(check bool) "different inputs different hashes" true (r1 <> r2)

(* ====== WebSocket handshake accept (RFC 6455 §1.3 / §4.2.1) ====== *)

(* The canonical example from RFC 6455 §1.3: the masc-local accept computation
   (GUID + sha1 + base64) must reproduce it, or the handshake silently breaks. *)
let test_sec_websocket_accept_canonical () =
  Alcotest.(check string)
    "RFC 6455 §1.3 canonical accept token"
    "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    (Ws.sec_websocket_accept "dGhlIHNhbXBsZSBub25jZQ==")

let ws_upgrade_request ?(meth = `GET) ?(version = "13") ~key () =
  let headers =
    Httpun.Headers.of_list
      [ "Host", "localhost"
      ; "Upgrade", "websocket"
      ; "Connection", "Upgrade"
      ; "Sec-WebSocket-Key", key
      ; "Sec-WebSocket-Version", version
      ]
  in
  Httpun.Request.create ~headers meth "/"

(* A 16-byte key (the §1.3 nonce decodes to "the sample nonce") is accepted and
   yields the matching accept token. *)
let test_ws_upgrade_accept_valid () =
  match Ws.ws_upgrade_accept (ws_upgrade_request ~key:"dGhlIHNhbXBsZSBub25jZQ==" ()) with
  | Ok accept ->
    Alcotest.(check string) "accept matches canonical" "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" accept
  | Error e -> Alcotest.failf "expected Ok, got Error %S" e

(* RFC 6455 §4.1 requires a 16-byte key; a shorter one must be rejected. *)
let test_ws_upgrade_accept_rejects_short_key () =
  let short_key = Base64.encode_string "short" (* 5 bytes, not 16 *) in
  match Ws.ws_upgrade_accept (ws_upgrade_request ~key:short_key ()) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected a non-16-byte key to be rejected"

let test_ws_upgrade_accept_rejects_wrong_version () =
  match
    Ws.ws_upgrade_accept
      (ws_upgrade_request ~version:"8" ~key:"dGhlIHNhbXBsZSBub25jZQ==" ())
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected a non-13 Sec-WebSocket-Version to be rejected"

let with_env_var key value f =
  let prev = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match prev with
      | Some v -> Unix.putenv key v
      | None -> Unix.putenv key "")
    f

let test_inbound_size_env_defaults () =
  with_env_var "MASC_WS_MAX_INBOUND_FRAME_BYTES" "" (fun () ->
    Alcotest.(check int) "default frame cap is 1 MiB"
      1048576 (Ws.max_inbound_frame_bytes ()));
  with_env_var "MASC_WS_MAX_INBOUND_MESSAGE_BYTES" "" (fun () ->
    Alcotest.(check int) "default message cap is 2 MiB"
      2097152 (Ws.max_inbound_message_bytes ()))

(* ====== Inbound dispatch admission ====== *)

let with_registered_test_session sid f =
  let session = Ws.new_session ~id:sid () in
  Ws.with_sessions_rw (fun () -> Hashtbl.replace Ws.sessions sid session);
  Fun.protect
    ~finally:(fun () ->
      Ws.with_sessions_rw (fun () -> Hashtbl.remove Ws.sessions sid))
    (fun () -> f session)

(* The MCP session of one connection whose scope is [scope], attached to a
   real endpoint that no socket drives: what the session writes stays in the
   endpoint's writer, where [pending_output] reads it. *)
let attach_session ~scope =
  let session_ids () =
    Ws.with_sessions_rw (fun () -> Hashtbl.fold (fun id _ ids -> id :: ids) Ws.sessions [])
  in
  let before = session_ids () in
  let endpoint =
    Ws_direct_core.Endpoint.create
      Ws_direct_core.Endpoint.Server
      (Ws.mcp_websocket_handler
         ~scope
         ~on_message:(fun _session_id _text -> ())
         ~origin_label:"test")
  in
  match List.filter (fun id -> not (List.mem id before)) (session_ids ()) with
  | [ id ] -> endpoint, id
  | ids -> Alcotest.failf "expected one new session, got %d" (List.length ids)
;;

let pending_output endpoint =
  match Ws_direct_core.Endpoint.next_write_operation endpoint with
  | `Write iovecs ->
    String.concat
      ""
      (List.map
         (fun { Faraday.buffer; off; len } -> Bigstringaf.substring buffer ~off ~len)
         iovecs)
  | `Yield | `Close _ -> ""
;;

let index_of ~sub s =
  let n = String.length sub in
  let rec find i =
    if i + n > String.length s
    then None
    else if String.equal (String.sub s i n) sub
    then Some i
    else find (i + 1)
  in
  find 0
;;

let test_frames_from_another_domain_are_written_on_the_connection_domain () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun scope ->
      let endpoint, id = attach_session ~scope in
      (* The endpoint calls this from the fiber that writes the first frame. *)
      let written_on = Atomic.make None in
      Ws_direct_core.Endpoint.yield_writer endpoint (fun () ->
        Atomic.set written_on (Some (Domain.self ())));
      let frames = List.init 50 (Printf.sprintf "{\"frame\":%d}") in
      let outcomes =
        Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
          List.map (Ws.send_to_session_result id) frames)
      in
      Alcotest.(check bool)
        "every send from the other domain is accepted"
        true
        (List.for_all (fun outcome -> outcome = Ws.Sent) outcomes);
      let last = List.nth frames 49 in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5.0 (fun () ->
        while Option.is_none (index_of ~sub:last (pending_output endpoint)) do
          Eio.Fiber.yield ()
        done);
      Alcotest.(check bool)
        "the connection's domain wrote the first frame"
        true
        (Atomic.get written_on = Some (Domain.self ()));
      let output = pending_output endpoint in
      let positions = List.filter_map (fun frame -> index_of ~sub:frame output) frames in
      Alcotest.(check int) "every frame reached the writer" 50 (List.length positions);
      Alcotest.(check bool)
        "in the order they were sent"
        true
        (List.sort compare positions = positions)))
;;

let test_session_ends_with_the_scope_of_its_connection () =
  Eio_main.run (fun _env ->
    let id =
      Eio.Switch.run (fun scope ->
        let _endpoint, id = attach_session ~scope in
        Alcotest.(check bool)
          "registered while the connection lives"
          true
          (Ws.with_sessions_rw (fun () -> Hashtbl.mem Ws.sessions id));
        id)
    in
    Alcotest.(check bool)
      "a send after the connection's scope ended finds no session"
      true
      (Ws.send_to_session_result id "{}" = Ws.Session_gone))
;;

let resource_subscription_json ~meth ~id ~uri =
  Yojson.Safe.to_string
    (`Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", `Int id
      ; "method", `String meth
      ; "params", `Assoc [ "uri", `String uri ]
      ])
;;

let jsonrpc_has_result = function
  | `Assoc fields -> List.mem_assoc "result" fields
  | _ -> false
;;

let test_ws_close_clears_resource_subscriptions () =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base = Masc_test_deps.setup_test_workspace () in
    let sid_ref = ref None in
    Fun.protect
      ~finally:(fun () ->
        Option.iter Masc.Mcp_server_eio_protocol.clear_resource_subscriptions_for_session !sid_ref;
        Masc_test_deps.cleanup_test_workspace base)
      (fun () ->
        let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path:base () in
        let id =
          Eio.Switch.run (fun scope ->
            let _endpoint, id = attach_session ~scope in
            sid_ref := Some id;
            let reply =
              Masc.Mcp_server_eio.handle_request
                ~sender:Masc.Mcp_server_eio.Unadmitted
                ~clock:(Eio.Stdenv.clock env)
                ~sw:scope
                ~mcp_session_id:id
                state
                (resource_subscription_json ~meth:"resources/subscribe" ~id:1 ~uri:"masc://status")
            in
            Alcotest.(check bool) "ws subscribe succeeded" true (jsonrpc_has_result reply);
            Alcotest.(check bool)
              "subscription recorded while ws session lives"
              true
              (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
                 ~session_id:id ~uri:"masc://status");
            id)
        in
        Alcotest.(check bool)
          "ws connection teardown clears resource subscriptions"
          false
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:id ~uri:"masc://status")))
;;

let test_http_reap_clears_resource_subscriptions () =
  let module Http_session = Server_mcp_transport_http_session in
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base = Masc_test_deps.setup_test_workspace () in
    let sid = "http-reap-clears-resource-sub" in
    Fun.protect
      ~finally:(fun () ->
        Http_session.forget_mcp_session sid;
        Masc.Mcp_server_eio_protocol.clear_resource_subscriptions_for_session sid;
        Masc_test_deps.cleanup_test_workspace base)
      (fun () ->
        let snapshot_path = Http_session.sessions_file_path ~base_path:base () in
        Fs_compat.mkdir_p (Filename.dirname snapshot_path);
        let snapshot =
          Yojson.Safe.to_string
            (`Assoc
              [ "sessions",
                `Assoc
                  [ sid,
                    `Assoc
                      [ "protocol_version", `String Http_session.mcp_protocol_version_default
                      ; "profile", `String "operator_remote"
                      ; "last_active_sse", `Float 1.0
                      ]
                  ]
              ])
        in
        Out_channel.with_open_bin snapshot_path (fun oc -> output_string oc snapshot);
        Http_session.load_sessions_from_file ~base_path:base ();
        Alcotest.(check bool) "expired session restored before reap" true
          (Http_session.is_known_session sid);
        let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path:base () in
        let reply =
          Masc.Mcp_server_eio.handle_request
            ~sender:Masc.Mcp_server_eio.Unadmitted
            ~clock:(Eio.Stdenv.clock env)
            ~sw
            ~mcp_session_id:sid
            state
            (resource_subscription_json ~meth:"resources/subscribe" ~id:2 ~uri:"masc://status")
        in
        Alcotest.(check bool) "http subscribe succeeded" true (jsonrpc_has_result reply);
        Alcotest.(check bool)
          "subscription recorded before reap"
          true
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:sid ~uri:"masc://status");
        let reaped =
          Http_session.reap_stale_sessions
            ~base_path:base
            ~is_active_session:(fun _ -> false)
        in
        Alcotest.(check bool) "reap removed at least the expired session" true (reaped >= 1);
        Alcotest.(check bool) "reaped session no longer known" false
          (Http_session.is_known_session sid);
        Alcotest.(check bool)
          "reaping stale HTTP session clears resource subscriptions"
          false
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:sid ~uri:"masc://status")))
;;

let test_trimmed_uri_unsubscribe_clears_subscription () =
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base = Masc_test_deps.setup_test_workspace () in
    let sid = "trimmed-uri-unsub-session" in
    Fun.protect
      ~finally:(fun () ->
        Masc.Mcp_server_eio_protocol.clear_resource_subscriptions_for_session sid;
        Masc_test_deps.cleanup_test_workspace base)
      (fun () ->
        let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path:base () in
        let sub_reply =
          Masc.Mcp_server_eio.handle_request
            ~sender:Masc.Mcp_server_eio.Unadmitted
            ~clock:(Eio.Stdenv.clock env)
            ~sw
            ~mcp_session_id:sid
            state
            (resource_subscription_json ~meth:"resources/subscribe" ~id:3 ~uri:"  masc://status  ")
        in
        Alcotest.(check bool) "padded subscribe succeeded" true (jsonrpc_has_result sub_reply);
        Alcotest.(check bool)
          "padded subscribe stored canonical trimmed URI"
          true
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:sid ~uri:"masc://status");
        let unsub_reply =
          Masc.Mcp_server_eio.handle_request
            ~sender:Masc.Mcp_server_eio.Unadmitted
            ~clock:(Eio.Stdenv.clock env)
            ~sw
            ~mcp_session_id:sid
            state
            (resource_subscription_json ~meth:"resources/unsubscribe" ~id:4 ~uri:"  masc://status  ")
        in
        Alcotest.(check bool) "padded unsubscribe succeeded" true (jsonrpc_has_result unsub_reply);
        Alcotest.(check bool)
          "padded unsubscribe clears trimmed URI entry"
          false
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:sid ~uri:"masc://status")))
;;

(* The writer fiber cannot start under a scope that has finished: Eio refuses
   the fork. The session must not stay registered then, because nothing
   would take its frames and every broadcast would queue one more. *)
let test_scope_that_cannot_start_the_writer_leaves_no_session () =
  Eio_main.run (fun _env ->
    let count () = Ws.with_sessions_rw (fun () -> Hashtbl.length Ws.sessions) in
    let before = count () in
    let finished = Eio.Switch.run (fun scope -> scope) in
    let refused =
      match
        Ws_direct_core.Endpoint.create
          Ws_direct_core.Endpoint.Server
          (Ws.mcp_websocket_handler
             ~scope:finished
             ~on_message:(fun _session_id _text -> ())
             ~origin_label:"test")
      with
      | (_ : Ws_direct_core.Endpoint.t) -> false
      | exception Invalid_argument _ -> true
    in
    Alcotest.(check bool) "the fork under a finished scope is refused" true refused;
    Alcotest.(check int) "no session is left registered" before (count ()))
;;

let test_inbound_dispatch_default_limit () =
  with_env_var "MASC_WS_MAX_INBOUND_DISPATCHES_PER_SESSION" "" (fun () ->
    Alcotest.(check int) "default concurrent dispatch cap"
      32 (Ws.max_inbound_dispatches_per_session ()))

let test_inbound_dispatch_rejects_at_session_limit () =
  with_env_var "MASC_WS_MAX_INBOUND_DISPATCHES_PER_SESSION" "2" (fun () ->
    with_registered_test_session "ws-dispatch-limit" (fun session ->
      let first =
        match Ws.try_begin_inbound_dispatch session.id with
        | Ws.Inbound_dispatch_admitted s -> s
        | _ -> Alcotest.fail "first dispatch should be admitted"
      in
      let second =
        match Ws.try_begin_inbound_dispatch session.id with
        | Ws.Inbound_dispatch_admitted s -> s
        | _ -> Alcotest.fail "second dispatch should be admitted"
      in
      (match Ws.try_begin_inbound_dispatch session.id with
       | Ws.Inbound_dispatch_rejected r ->
           Alcotest.(check string) "reason"
             "too_many_inbound_dispatches" r.reason;
           Alcotest.(check int) "limit" 2 r.limit;
           Alcotest.(check int) "in_flight" 2 r.in_flight
       | _ -> Alcotest.fail "third dispatch should be rejected");
      Ws.finish_inbound_dispatch first;
      let third =
        match Ws.try_begin_inbound_dispatch session.id with
        | Ws.Inbound_dispatch_admitted s -> s
        | _ -> Alcotest.fail "slot released after finish"
      in
      Ws.finish_inbound_dispatch second;
      Ws.finish_inbound_dispatch third;
      Alcotest.(check int) "all slots released"
        0 (Atomic.get session.inbound_dispatches)))

let test_inbound_dispatch_zero_limit_disables_gate () =
  with_env_var "MASC_WS_MAX_INBOUND_DISPATCHES_PER_SESSION" "0" (fun () ->
    with_registered_test_session "ws-dispatch-disabled" (fun session ->
      for _ = 1 to 5 do
        match Ws.try_begin_inbound_dispatch session.id with
        | Ws.Inbound_dispatch_admitted _ -> ()
        | _ -> Alcotest.fail "zero limit should admit every dispatch"
      done;
      Alcotest.(check int) "all five admitted"
        5 (Atomic.get session.inbound_dispatches)))

let test_inbound_dispatch_rejects_gone_or_closed_session () =
  (match Ws.try_begin_inbound_dispatch "ws-dispatch-missing" with
   | Ws.Inbound_dispatch_session_gone -> ()
   | _ -> Alcotest.fail "missing session should be gone");
  with_registered_test_session "ws-dispatch-closed" (fun session ->
    Atomic.set session.closed true;
    match Ws.try_begin_inbound_dispatch session.id with
    | Ws.Inbound_dispatch_session_gone -> ()
    | _ -> Alcotest.fail "closed session should be gone")

(* ====== Cross-fiber scalar state (Atomic.t) ====== *)

let test_new_session_initializes_pong_state () =
  let session = Ws.new_session ~id:"pong-state-init" () in
  Alcotest.(check bool) "closed starts false" false (Atomic.get session.closed);
  Alcotest.(check bool) "last_pong_at is in the recent past"
    true
    (Atomic.get session.last_pong_at <= Unix.gettimeofday ());
  Alcotest.(check int) "inbound dispatch count starts empty"
    0 (Atomic.get session.inbound_dispatches);
  Alcotest.(check int) "outbound queue count starts empty"
    0 (Atomic.get session.outbound_queued)

let test_session_mcp_auth_and_outbound_cap () =
  let id = "ws-auth-and-cap-test" in
  let session =
    Ws.new_session
      ~mcp_auth_token:"tok-worker-1"
      ~mcp_internal_keeper:true
      ~id ()
  in
  Ws.with_sessions_rw (fun () -> Hashtbl.replace Ws.sessions id session);
  Fun.protect
    ~finally:(fun () -> Ws.with_sessions_rw (fun () -> Hashtbl.remove Ws.sessions id))
    (fun () ->
      Alcotest.(check (option (pair (option string) bool)))
        "session_mcp_auth returns upgrade credentials"
        (Some (Some "tok-worker-1", true))
        (Ws.session_mcp_auth id);
      Atomic.set session.outbound_queued Ws.max_outbound_frames_per_session;
      Alcotest.(check bool)
        "send past outbound cap closes slow session"
        false
        (Ws.send_to_session_result id "{\"jsonrpc\":\"2.0\"}" = Ws.Sent);
      Alcotest.(check bool)
        "session marked closed on outbound saturation"
        true
        (Atomic.get session.closed))

let test_record_pong_refreshes_last_pong_at () =
  let session = Ws.new_session ~id:"pong-refresh" () in
  let before = Atomic.get session.last_pong_at in
  Unix.sleepf 0.005;
  Ws.record_pong session;
  Alcotest.(check bool) "last_pong_at advanced on pong"
    true
    (Atomic.get session.last_pong_at > before)

(* #21509 regression: liveness is keyed on the last answered pong, not a tick
   counter, so a client that just answered must never be closed — even at the
   most aggressive threshold=1.  Before the fix the per-tick missed counter sat
   one short of the threshold every interval and closed responsive clients. *)
let test_heartbeat_responsive_client_not_closed () =
  let now = 1_000.0 in
  Alcotest.(check bool) "answered 1s ago at threshold=1 stays open"
    false
    (Ws.heartbeat_should_close ~now ~last_pong_at:(now -. 1.0) ~threshold:1
       ~interval_s:30.0)

let test_heartbeat_silent_client_closed () =
  let now = 1_000.0 in
  Alcotest.(check bool) "no pong for >3 intervals closes"
    true
    (Ws.heartbeat_should_close ~now ~last_pong_at:(now -. 100.0) ~threshold:3
       ~interval_s:30.0);
  Alcotest.(check bool) "within 3 intervals stays open"
    false
    (Ws.heartbeat_should_close ~now ~last_pong_at:(now -. 80.0) ~threshold:3
       ~interval_s:30.0)

let test_heartbeat_threshold_zero_disables () =
  Alcotest.(check bool) "threshold=0 never closes"
    false
    (Ws.heartbeat_should_close ~now:1e9 ~last_pong_at:0.0 ~threshold:0
       ~interval_s:30.0)

let test_missed_pong_threshold_default () =
  (* Clear any inherited value so the default (3) is exercised. *)
  Unix.putenv "MASC_WS_MISSED_PONG_THRESHOLD" "";
  Alcotest.(check int) "default threshold is 3" 3 (Ws.__test_missed_pong_threshold ())

let test_missed_pong_threshold_reads_env () =
  with_env_var "MASC_WS_MISSED_PONG_THRESHOLD" "5" (fun () ->
    Alcotest.(check int) "env=5 → threshold 5" 5 (Ws.__test_missed_pong_threshold ()));
  with_env_var "MASC_WS_MISSED_PONG_THRESHOLD" "0" (fun () ->
    Alcotest.(check int) "env=0 disables threshold" 0 (Ws.__test_missed_pong_threshold ()));
  with_env_var "MASC_WS_MISSED_PONG_THRESHOLD" "-2" (fun () ->
    Alcotest.(check int) "negative values clamp to 0" 0 (Ws.__test_missed_pong_threshold ()))

let () =
  Alcotest.run "WebSocket Transport" [
	    ("session_registry", [
	      Alcotest.test_case "initial count" `Quick test_initial_session_count;
	      Alcotest.test_case "close_all empty" `Quick test_close_all_empty;
	    ]);
    ("sha1", [
      Alcotest.test_case "produces 20 bytes" `Quick test_sha1_produces_20_bytes;
      Alcotest.test_case "deterministic" `Quick test_sha1_deterministic;
      Alcotest.test_case "different inputs" `Quick test_sha1_different_inputs;
    ]);
    ("handshake accept", [
      Alcotest.test_case "RFC 6455 §1.3 canonical accept" `Quick
        test_sec_websocket_accept_canonical;
      Alcotest.test_case "valid upgrade request accepted" `Quick
        test_ws_upgrade_accept_valid;
      Alcotest.test_case "non-16-byte key rejected" `Quick
        test_ws_upgrade_accept_rejects_short_key;
      Alcotest.test_case "wrong Sec-WebSocket-Version rejected" `Quick
        test_ws_upgrade_accept_rejects_wrong_version;
    ]);
    (* The frame/message reassembly + size-classify unit tests were
       removed with the manual reassembler; ws-direct's Connection owns that
       logic and is covered by its own test suite. The env-default knob test
       stays — masc still reads the caps and feeds them to Endpoint.create. *)
    ("inbound_size_gate", [
      Alcotest.test_case "size cap env defaults" `Quick
        test_inbound_size_env_defaults;
    ]);
    ("inbound_dispatch_admission", [
      Alcotest.test_case "default concurrent dispatch cap is bounded" `Quick
        test_inbound_dispatch_default_limit;
      Alcotest.test_case "session cap rejects excess dispatches" `Quick
        test_inbound_dispatch_rejects_at_session_limit;
      Alcotest.test_case "zero cap disables admission gate" `Quick
        test_inbound_dispatch_zero_limit_disables_gate;
      Alcotest.test_case "missing or closed sessions are rejected" `Quick
        test_inbound_dispatch_rejects_gone_or_closed_session;
    ]);
    ("connection_domain", [
      Alcotest.test_case "frames sent from another domain are written on the connection's domain" `Quick
        test_frames_from_another_domain_are_written_on_the_connection_domain;
      Alcotest.test_case "a session ends with the scope of its connection" `Quick
        test_session_ends_with_the_scope_of_its_connection;
      Alcotest.test_case "ws connection teardown clears resource subscriptions" `Quick
        test_ws_close_clears_resource_subscriptions;
      Alcotest.test_case "http stale session reap clears resource subscriptions" `Quick
        test_http_reap_clears_resource_subscriptions;
      Alcotest.test_case "trimmed URI unsubscribe clears subscription" `Quick
        test_trimmed_uri_unsubscribe_clears_subscription;
      Alcotest.test_case "a scope that cannot start the writer leaves no session" `Quick
        test_scope_that_cannot_start_the_writer_leaves_no_session;
    ]);
    ("pong_state", [
      Alcotest.test_case "new session initializes pong atomics" `Quick
        test_new_session_initializes_pong_state;
      Alcotest.test_case "session_mcp_auth and outbound queue cap" `Quick
        test_session_mcp_auth_and_outbound_cap;
      Alcotest.test_case "record_pong refreshes last_pong_at" `Quick
        test_record_pong_refreshes_last_pong_at;
    ]);
    ("heartbeat_liveness", [
      Alcotest.test_case "responsive client not closed (#21509)" `Quick
        test_heartbeat_responsive_client_not_closed;
      Alcotest.test_case "silent client closed past threshold" `Quick
        test_heartbeat_silent_client_closed;
      Alcotest.test_case "threshold=0 disables guard" `Quick
        test_heartbeat_threshold_zero_disables;
    ]);
    ("pong_threshold", [
      Alcotest.test_case "default missed-pong threshold is 3" `Quick
        test_missed_pong_threshold_default;
      Alcotest.test_case "threshold reads env and clamps negatives" `Quick
        test_missed_pong_threshold_reads_env;
    ]);
  ]
