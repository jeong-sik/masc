open Authz_types
open Test_server_login_http_fixture

module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

(* subscriptions/listen exists only in 2026-07-28, so the request names that
   revision in its headers and in params._meta. *)
let listen_revision = Mcp_transport_protocol.protocol_version_2026_07_28

let listen_routing =
  [ "MCP-Protocol-Version", listen_revision; "Mcp-Method", "subscriptions/listen" ]
;;

let listen ~id notifications =
  rpc
    ~id
    "subscriptions/listen"
    ~params:
      (`Assoc
          (notifications
           @ [ ( "_meta"
               , `Assoc
                   [ Mcp_transport_protocol.protocol_version_meta_key, `String listen_revision
                   ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc []
                   ] )
             ]))
;;

(* Opens a stream that hears when the list of tools changes. [wrote] is whether
   the stream wrote this text by now, and [until] waits for [met]. *)
let listen_for_tools (t : installation) router ~bearer =
  let output, drain =
    open_exchange
      ~authority
      router
      ~meth:"POST"
      ~path:Server_person_mcp.path
      ~headers:(mcp_headers @ bearer @ listen_routing)
      ~body:(listen ~id:8 [ "notifications", `Assoc [ "toolsListChanged", `Bool true ] ])
  in
  let wrote sub =
    ignore (drain () : bool);
    contains ~sub (Buffer.contents output)
  in
  let until what met =
    match
      Eio.Time.with_timeout (Eio.Stdenv.clock t.env) 5.0 (fun () ->
        while not (met ()) do
          Eio.Fiber.yield ()
        done;
        Ok ())
    with
    | Ok () -> ()
    | Error `Timeout -> Alcotest.failf "no %s within 5s; the stream wrote %S" what (Buffer.contents output)
  in
  until "acknowledgement" (fun () -> wrote "notifications/subscriptions/acknowledged");
  wrote, until
;;

(* #60566: while the engine starts, [POST /mcp] is answered by the person
   endpoint, whose tools are not the engine's. A client that connected then
   keeps a [subscriptions/listen] stream. When the engine is ready
   ([Server_runtime_bootstrap.start_engine] broadcasts) the stream carries
   [notifications/tools/list_changed], and the client lists the tools again
   without reconnecting. A listen request with no [notifications] object is
   answered with the error. *)
let a_listen_opened_while_the_engine_starts_hears_the_tools_change () =
  with_installation (fun t ->
    with_zone_published t @@ fun () ->
    Fun.protect ~finally:Mcp_subscriptions.reset_for_test (fun () ->
      let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
        ~observer_cursor:no_observer_position t.router in
      let admin = fresh_browser () in
      Alcotest.(check int)
        "the Admin joins"
        200
        (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
      let bearer = [ "Authorization", "Bearer " ^ pat_with router admin ~csrf:(csrf_of t admin) {|["read_state"]|} ] in
      let refused = mcp ~headers:(bearer @ listen_routing) (fresh_browser ()) router (listen ~id:7 []) in
      Alcotest.(check (pair int string))
        ("a listen with no notifications object: " ^ refused.body)
        (wire Masc.Mcp_error_code.Invalid_params, "notifications must be a unique object")
        ( error_code refused
        , match at [ "error"; "message" ] refused with
          | `String message -> message
          | _ -> Alcotest.failf "no error message in %S" refused.body );
      let before = Mcp_subscriptions.count () in
      let wrote, until = listen_for_tools t router ~bearer in
      Alcotest.(check int) "the stream is subscribed" (before + 1) (Mcp_subscriptions.count ());
      Masc.Mcp_server_eio_protocol.broadcast_tools_list_changed ();
      until "change of the tools" (fun () -> wrote "notifications/tools/list_changed");
      let ended = Mcp_subscriptions.shut_down ~reason:"test end" in
      Alcotest.(check int) "the stream took its closing messages" 1 ended.Mcp_subscriptions.closed;
      until "completion" (fun () -> wrote {|"resultType":"complete"|})))
;;

(* [POST /mcp] judges the token once, before the stream opens. A token revoked
   while the stream is open gets no further event, and the stream ends. *)
let a_listen_ends_once_its_token_is_revoked () =
  with_installation (fun t ->
    with_zone_published t @@ fun () ->
    Fun.protect ~finally:Mcp_subscriptions.reset_for_test (fun () ->
      let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
        ~observer_cursor:no_observer_position t.router in
      let admin = fresh_browser () in
      Alcotest.(check int)
        "the Admin joins"
        200
        (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
      let csrf = csrf_of t admin in
      let pat_id, token = issue_pat router admin ~csrf {|["read_state"]|} in
      let before = Mcp_subscriptions.count () in
      let wrote, until =
        listen_for_tools t router ~bearer:[ "Authorization", "Bearer " ^ token ]
      in
      let revoked =
        send admin router ~meth:"DELETE" ~path:("/api/v1/auth/pats/" ^ pat_id) ~headers:(changing ~csrf ())
      in
      Alcotest.(check int) ("revoked: " ^ revoked.body) 204 revoked.status;
      Masc.Mcp_server_eio_protocol.broadcast_tools_list_changed ();
      until "end of the subscription" (fun () -> Mcp_subscriptions.count () = before);
      Alcotest.(check bool)
        "the revoked token is not told of the change"
        false
        (wrote "notifications/tools/list_changed")))
;;

let account_observer_resumes_only_its_own_run () =
  with_installation (fun t ->
    Masc_test_deps.with_server_switch (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let clock = Eio.Stdenv.clock t.env in
      let router =
        Server_account_dashboard_bridge.add_routes
          ~sw ~clock ~login:t.routes
          ~engine_state:(fun () -> Some state) t.router
      in
      let admin = fresh_browser () in
      Alcotest.(check int) "Admin signs in" 200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:501).status;
      let open_observer ~headers =
        let headers = ("Origin", same_origin) :: cookie_headers admin @ headers in
        let output, drain =
          open_exchange ~authority router ~meth:"GET" ~path:"/api/v1/auth/events"
            ~headers ~body:""
        in
        Alcotest.(check bool) "observer stays open at admission" false (drain ());
        let reply = parse (Buffer.contents output) in
        Alcotest.(check int) "signed-in observer is admitted" 200 reply.status;
        let handshake =
          match Sse_wire.decode_observer_response reply.headers with
          | Ok handshake -> handshake
          | Error detail -> Alcotest.fail detail
        in
        Alcotest.(check bool)
          "non-empty observer instance_id"
          true
          (String.trim handshake.instance_id <> "");
        (match Sse_wire.decode_observer_identity reply.headers with
         | Ok (Some { Sse_wire.version; _ }) ->
           Alcotest.(check string)
             "observer identity advertises Build_version"
             Build_version.current
             version
         | Ok None -> Alcotest.fail "observer response missing identity headers"
         | Error detail -> Alcotest.failf "observer identity headers invalid: %s" detail);
        handshake, output, drain
      in
      let first, _, _ = open_observer ~headers:[] in
      Alcotest.(check bool) "new session starts fresh" true (first.replay = Sse_wire.Fresh);
      let cursor : Sse_wire.observer_cursor =
        { instance_id = first.instance_id; event_id = Masc.Sse.current_id () }
      in
      let marker = "account-observer-resumed-event" in
      Masc.Sse.broadcast_to ~about:Masc.Sse.About.Workspace Masc.Sse.Observers
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "goals"
           ; "marker", `String marker
           ]);
      let headers = Sse_wire.observer_cursor_headers (Some cursor) in
      let resumed, output, drain_resumed = open_observer ~headers in
      Alcotest.(check bool) "matching cursor resumes" true (resumed.replay = Sse_wire.Resumed);
      let await_frame output drain marker =
        Eio.Time.with_timeout_exn clock 2. (fun () ->
          let rec wait () =
            ignore (drain () : bool);
            if not (contains ~sub:marker (Buffer.contents output)) then
              (Eio.Fiber.yield (); wait ())
          in
          wait ())
      in
      await_frame output drain_resumed marker;
      let unscoped, reset_output, drain_unscoped =
        open_observer ~headers:[ "Last-Event-ID", string_of_int cursor.event_id ]
      in
      Alcotest.(check bool) "an event ID alone requires a refresh" true
        (unscoped.replay = Sse_wire.Reset Sse_wire.Unscoped_cursor);
      await_frame reset_output drain_unscoped "observer_resync_required";
      Alcotest.(check bool) "no unscoped replay" false
        (contains ~sub:marker (Buffer.contents reset_output));
      let changed, _, _ =
        open_observer
          ~headers:
            (Sse_wire.observer_cursor_headers
               (Some { cursor with instance_id = "an-earlier-run" }))
      in
      Alcotest.(check bool) "a cursor of another run resets" true
        (changed.replay = Sse_wire.Reset Sse_wire.Instance_changed)))
;;

(* The dashboard resumes its first observer stream from the position a
   signed-in who-am-I answer carries. A change published between that answer
   and the stream reaches the stream as a replay, so the reads the dashboard
   sends after the answer need not run again. *)
let whoami_carries_the_observer_position () =
  with_installation (fun t ->
    Masc_test_deps.with_server_switch (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let clock = Eio.Stdenv.clock t.env in
      let engine_state () = Some state in
      let router =
        t.router
        |> Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
             ~observer_cursor:(Server_account_dashboard_bridge.observer_cursor ~engine_state)
        |> Server_account_dashboard_bridge.add_routes ~sw ~clock ~login:t.routes ~engine_state
      in
      let header name (reply : reply) = List.assoc_opt name reply.headers in
      let refused = send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/auth/whoami" in
      Alcotest.(check int) "a signed-out who-am-I is refused" 401 refused.status;
      Alcotest.(check (option string)) "a refused answer carries no position" None
        (header Sse_wire.instance_header refused);
      let admin = fresh_browser () in
      Alcotest.(check int) "Admin signs in" 200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:503).status;
      let answer = send admin router ~meth:"GET" ~path:"/api/v1/auth/whoami" in
      Alcotest.(check int) "who-am-I" 200 answer.status;
      let cursor : Sse_wire.observer_cursor =
        match header Sse_wire.instance_header answer, header "last-event-id" answer with
        | Some instance_id, Some event_id ->
          (match int_of_string_opt event_id with
           | Some event_id -> { instance_id; event_id }
           | None -> Alcotest.failf "the event id %S is not a number" event_id)
        | None, (Some _ | None) | Some _, None ->
          Alcotest.failf "who-am-I carries no position: %S" answer.body
      in
      (* A token cannot open the stream, so its answer carries no position. *)
      let issued =
        send admin router ~meth:"POST" ~path:"/api/v1/auth/pats"
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:(csrf_of t admin) ())
          ~body:
            {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
      in
      Alcotest.(check int) ("issue a PAT: " ^ issued.body) 200 issued.status;
      let token =
        match member "token" issued with
        | Some (`String token) -> token
        | Some _ | None -> Alcotest.failf "no PAT token in %S" issued.body
      in
      let by_token =
        send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/auth/whoami"
          ~headers:[ "Authorization", "Bearer " ^ token ]
      in
      Alcotest.(check int) "who-am-I by token" 200 by_token.status;
      Alcotest.(check (option string)) "a token's answer carries no position" None
        (header Sse_wire.instance_header by_token);
      let marker = "whoami-position-replayed-event" in
      Masc.Sse.broadcast_to ~about:Masc.Sse.About.Workspace
        Masc.Sse.Observers
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "goals"
           ; "marker", `String marker
           ]);
      let headers =
        ("Origin", same_origin) :: cookie_headers admin
        @ Sse_wire.observer_cursor_headers (Some cursor)
      in
      let output, drain =
        open_exchange ~authority router ~meth:"GET" ~path:"/api/v1/auth/events" ~headers
          ~body:""
      in
      Alcotest.(check bool) "the stream stays open" false (drain ());
      let reply = parse (Buffer.contents output) in
      Alcotest.(check int) "the stream is admitted" 200 reply.status;
      (match Sse_wire.decode_observer_response reply.headers with
       | Ok handshake ->
         Alcotest.(check bool) "the stream resumes from the position" true
           (handshake.replay = Sse_wire.Resumed)
       | Error detail -> Alcotest.fail detail);
      Eio.Time.with_timeout_exn clock 2. (fun () ->
        let rec wait () =
          ignore (drain () : bool);
          if not (contains ~sub:marker (Buffer.contents output)) then
            (Eio.Fiber.yield (); wait ())
        in
        wait ())))
;;

(* The account observer stream carries a Keeper's events to that Keeper's
   readers, Operators events and run registry changes to Admins, live and
   again after a reconnect with the stream's cursor. Each event comes from the
   producer that sends it in production. *)
let account_observer_events_reach_only_their_readers () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_server_switch (fun sw ->
      let clock = Eio.Stdenv.clock t.env in
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      with_unified_router ~t ~sw ~state (fun router ->
        (* An Admin, the owner of a Person Keeper and another Member. *)
        let admin = fresh_browser () in
        Alcotest.(check int)
          "Admin signs in"
          200
          (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:1101).status;
        let admin_csrf = csrf_of t admin in
        let (_ : string) =
          registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":1102}|})
        in
        let (_ : string) =
          registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":1103}|})
        in
        let owner = fresh_browser () in
        Alcotest.(check int) "the owner joins" 200 (sign_in t owner ~user_id:1102).status;
        let other = fresh_browser () in
        Alcotest.(check int) "another Member joins" 200 (sign_in t other ~user_id:1103).status;
        let owned_name = "kp-observer-topic-owned" and fleet_name = "op-observer-topic-fleet" in
        let owner_uid = user_of t owner in
        (match
           Z.commit
             t.routes.R.zone
             { Z.author = Authz_records.Author.Authenticated (Principal.Human owner_uid)
             ; kind = Authz_record.Kind.Keeper
             ; body =
                 get_ok
                   (Authz_keeper_event.to_body
                      (Authz_keeper_event.Made
                         { keeper_id = get_ok (Keeper_id.of_string "observer-topic-owned")
                         ; user_id = owner_uid
                         ; engine_name = get_ok (Engine_name.of_string owned_name)
                         ; policy_id = get_ok (Policy_id.of_string "observer-topic-policy")
                         ; turn_scope = Authorization_scope.all
                         }))
             }
         with
         | Ok (_ : Z.committed) -> ()
         | Error err -> Alcotest.failf "keeper commit failed: %s" (Z.error_detail err));
        (match
           Authz_keeper.register_operator
             t.routes.R.zone
             ~author:Authz_records.Author.Local_operator
             (get_ok (Engine_name.of_string fleet_name))
         with
         | Ok () -> ()
         | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
        let open_observer ~label ?(headers = []) browser =
          let output, drain =
            open_exchange
              ~authority
              router
              ~meth:"GET"
              ~path:Server_account_dashboard_bridge.observer_events_path
              ~headers:((("Origin", same_origin) :: cookie_headers browser) @ headers)
              ~body:""
          in
          Alcotest.(check bool) (label ^ " stays open") false (drain ());
          let reply = parse (Buffer.contents output) in
          Alcotest.(check int) (label ^ " is admitted") 200 reply.status;
          match Sse_wire.decode_observer_response reply.headers with
          | Ok (handshake : Sse_wire.observer_handshake) -> label, handshake, output, drain
          | Error detail -> Alcotest.failf "%s handshake: %s" label detail
        in
        let streams =
          [ `Owner, owner, open_observer ~label:"owner" owner
          ; `Other, other, open_observer ~label:"other Member" other
          ; `Admin, admin, open_observer ~label:"Admin" admin
          ]
        in
        let await (label, _, output, drain) marker =
          match
            Eio.Time.with_timeout clock 10.0 (fun () ->
              let rec wait () =
                ignore (drain () : bool);
                if contains ~sub:marker (Buffer.contents output) then Ok ()
                else (
                  Eio.Fiber.yield ();
                  wait ())
              in
              wait ())
          with
          | Ok () -> ()
          | Error `Timeout -> Alcotest.failf "%s never received %s" label marker
        in
        let rec frames text =
          match split_once ~on:"\n\n" text with
          | None -> [ text ]
          | Some (frame, rest) -> frame :: frames rest
        in
        let saw (_, _, output, _) parts =
          List.exists
            (fun frame -> List.for_all (fun sub -> contains ~sub frame) parts)
            (frames (Buffer.contents output))
        in
        (* The events, each from the producer that sends it in production. *)
        let cursor_id = Masc.Sse.current_id () in
        Masc.Workspace_dataset_event.announce_dashboard_observation ~scope:`Workspace `Memory_curator;
        Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:owned_name ();
        Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:fleet_name ();
        (* A run registry announces a change through the observers boot
           installs; registering a run raises it. Only the run list's reader,
           an Admin, receives it (Quotas RFC D13). *)
        let previous_run_observers =
          ( Atomic.get Masc.Verification_run_registry.change_observer_fn
          , Atomic.get Masc.Goal_verification_run_registry.change_observer_fn
          , Atomic.get Masc.Exact_lane_run_registry.change_observer_fn )
        in
        Fun.protect
          ~finally:(fun () ->
            let verification, goal, exact = previous_run_observers in
            Atomic.set Masc.Verification_run_registry.change_observer_fn verification;
            Atomic.set Masc.Goal_verification_run_registry.change_observer_fn goal;
            Atomic.set Masc.Exact_lane_run_registry.change_observer_fn exact)
          (fun () ->
            Server_runtime_bootstrap.install_run_change_broadcasts ();
            Masc.Exact_lane_run_registry.register_running
              (Masc.Exact_lane_run_registry.create ())
              ~run_id:"observer-topic-librarian-run"
              ~lane:Masc.Exact_lane_run_registry.Librarian
              ~actor:owned_name
              ~started_at:1_700_000_000.
              ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [])));
        let after_events = "account-observer-topic-after-events" in
        Masc.Sse.broadcast_to
          ~about:Masc.Sse.About.Workspace
          Masc.Sse.Observers
          (`Assoc
             [ "type", `String "workspace_dataset_changed"
             ; "dataset", `String "goals"
             ; "marker", `String after_events
             ]);
        let check_reads who ((label, _, _, _) as stream) =
          await stream after_events;
          let reads event parts ~expected =
            Alcotest.(check bool) (Printf.sprintf "%s: %s" label event) expected (saw stream parts)
          in
          reads "the workspace Curator notice"
            [ "dashboard_observation"; "memory_curator" ] ~expected:true;
          reads
            "the owner's Keeper chat row"
            [ "keeper_chat_appended"; owned_name ]
            ~expected:
              (match who with
               | `Owner -> true
               | `Other | `Admin -> false);
          reads
            "the Operator Keeper's chat row"
            [ "keeper_chat_appended"; fleet_name ]
            ~expected:
              (match who with
               | `Admin -> true
               | `Owner | `Other -> false);
          reads
            "the Exact lane run change"
            [ "internal_agent_runs_changed"; "exact_lane" ]
            ~expected:
              (match who with
               | `Admin -> true
               | `Owner | `Other -> false)
        in
        List.iter (fun (who, _, stream) -> check_reads who stream) streams;
        (* Each reader comes back with its cursor and reads the same again. *)
        List.iter
          (fun (who, browser, (label, (handshake : Sse_wire.observer_handshake), _, _)) ->
            let cursor : Sse_wire.observer_cursor =
              { instance_id = handshake.instance_id; event_id = cursor_id }
            in
            let ((_, (resumed : Sse_wire.observer_handshake), _, _) as stream) =
              open_observer
                ~label:(label ^ " after reconnecting")
                ~headers:(Sse_wire.observer_cursor_headers (Some cursor))
                browser
            in
            Alcotest.(check bool)
              (label ^ " resumes from its cursor")
              true
              (resumed.replay = Sse_wire.Resumed);
            check_reads who stream)
          streams)))
;;

let browser_operator_confirmations () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      let config = Masc.Mcp_server.workspace_config state in
      ignore (Masc.Workspace.init config ~agent_name:None);
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:503).status;
      let actor = User_id.to_string (user_of t admin) in
      let csrf = csrf_of t admin in
      let post ?(expected = 200) path json =
        let reply =
          send admin router ~meth:"POST" ~path
            ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
            ~body:(Yojson.Safe.to_string json)
        in
        Alcotest.(check int) (path ^ ": " ^ reply.body) expected reply.status;
        reply
      in
      let stage_action action_type payload =
        let reply =
          post "/api/v1/operator/action"
            (`Assoc [ "action_type", `String action_type; "payload", `Assoc payload ])
        in
        match member "confirm_token" reply with
        | Some (`String token) -> token
        | _ -> Alcotest.failf "no confirm token in %S" reply.body
      in
      let stage content = stage_action "broadcast" [ "message", `String content ] in
      let pending token =
        Operator_pending_confirm.raw_pending_confirms config
        |> List.find_opt (fun (entry : Operator_pending_confirm.pending_confirm) ->
          String.equal entry.confirm_token token)
      in
      let waiting token =
        match pending token with
        | Some entry -> entry
        | None -> Alcotest.fail "missing pending operator action"
      in
      let confirm_args token = `Assoc [ "confirm_token", `String token ] in
      let assert_origin content expected_origin (result : Yojson.Safe.t) =
        let open Yojson.Safe.Util in
        let request_id = result |> member "result" |> member "result" |> member "request_id" |> to_string in
        match Workspace_broadcast.find_broadcast ~request_id config ~from_agent:actor ~content with
        | Ok (Some delivery) ->
          Alcotest.(check bool) "admitted actor origin survives durable readback" true
            (delivery.sender_origin = Some expected_origin)
        | Ok None -> Alcotest.fail "no committed broadcast for the authenticated operator"
        | Error error -> Alcotest.fail (Masc.Workspace.broadcast_error_to_string error)
      in
      let confirm_in_browser token =
        post "/api/v1/operator/confirm" (confirm_args token)
        |> fun reply -> Yojson.Safe.from_string reply.body
      in
      let current = "confirmed from a signed-in administration session" in
      let token = stage current in
      (* No decision confirms, so a misspelled denial must not be read as none.
         Refused, it leaves the confirmation to be answered. *)
      ignore (post ~expected:400 "/api/v1/operator/confirm"
                (`Assoc [ "confirm_token", `String token; "decison", `String "deny" ]));
      let staged = waiting token in
      let sent = confirm_in_browser token in
      let () =
        let open Yojson.Safe.Util in
        let action = member "executed_action" sent in
        let saved = member "result" sent |> member "result" in
        Alcotest.(check string) "trace survives confirmation" staged.trace_id (member "trace_id" sent |> to_string);
        Alcotest.(check string) "execution trace" staged.trace_id (member "trace_id" action |> to_string);
        Alcotest.(check string) "consumed the requested preview" token (member "confirm_token" action |> to_string);
        Alcotest.(check string) "previewed text" current (member "payload" action |> member "message" |> to_string);
        Alcotest.(check string) "stored text" current (member "content" saved |> to_string);
        Alcotest.(check string) "stored actor" actor (member "from_agent" saved |> to_string);
        Alcotest.(check bool) "a numbered message was saved" true (to_int (member "seq" saved) > 0);
        Alcotest.(check bool) "passive delivery" true (member "ok" saved |> to_bool);
        Alcotest.(check string) "no mention" "passive"
          (member "mention_delivery" saved |> member "kind" |> to_string)
      in
      assert_origin current Masc_domain.Authenticated_operator sent;
      ignore (post ~expected:400 "/api/v1/operator/confirm" (confirm_args token));
      let legacy = "old staging row with no authenticated person evidence" in
      let token = stage legacy in
      Operator_pending_confirm.upsert_pending_confirm config
        { (waiting token) with actor_source = Workspace_hooks.Other_actor }
      |> get_ok;
      assert_origin legacy Masc_domain.External_request (confirm_in_browser token);
      (* Before the upgrade an invalid priority could reach the pending store.
         Confirming must leave that same token available for an explicit denial. *)
      let title = "title", `String "Do not inject this task" in
      let token = stage_action "task_inject" [ title ] in
      let payload = `Assoc [ title; "priority", `String "high" ] in
      Operator_pending_confirm.upsert_pending_confirm config { (waiting token) with payload }
      |> get_ok;
      let task_count () = List.length (Masc.Workspace.get_tasks_raw config) in
      let before = task_count () in
      let decide ~expected decision =
        post ~expected "/api/v1/operator/confirm"
          (`Assoc [ "confirm_token", `String token; "decision", `String decision ])
      in
      ignore (decide ~expected:400 "confirm");
      Alcotest.(check bool) "the rejected confirmation leaves its payload pending" true
        (Yojson.Safe.equal payload (waiting token).payload);
      Alcotest.(check int) "no task after a refused confirmation" before (task_count ());
      let denied = decide ~expected:200 "deny" in
      Alcotest.(check bool) "the operator denied the old action" true
        (member "decision" denied = Some (`String "deny"));
      Alcotest.(check bool) "denial removes the pending action" true (Option.is_none (pending token));
      Alcotest.(check int) "denial creates no task" before (task_count ()))))
;;

(* Regression for Play SSE (/api/v1/play/events) binding re-validation and expiry:
   Session, PAT, Service_credential, and Player_credential bindings must all
   be re-validated against the live authorization zone (closing the stream on
   revocation, principal disable, or missing Use_tool PAT scope) and must
   report accurate expiry deadlines for Session, bounded PAT, and Player_credential. *)
let play_events_sse_binding_revocation_and_expiry () =
  let module Play_events = Server_routes_http_routes_play_events.For_testing in
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock t.env in
      let mono_clock = Eio.Stdenv.mono_clock t.env in
      let net = Eio.Stdenv.net t.env in
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
        let state =
          Masc.Mcp_server_eio.create_state_eio
            ~sw
            ~proc_mgr:(Eio.Stdenv.process_mgr t.env)
            ~fs:(Eio.Stdenv.fs t.env)
            ~clock
            ~mono_clock
            ~net
            ~base_path:t.base
        in
      ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
      with_unified_router ~t ~sw ~state (fun router ->
        let admin = fresh_browser () in
        Alcotest.(check int)
          "Admin signs in"
          200
          (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:851).status;
        let admin_csrf = csrf_of t admin in
        let (_ : string) =
          registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":852}|})
        in
        let worker1 = fresh_browser () in
        Alcotest.(check int) "Worker1 joins" 200 (sign_in t worker1 ~user_id:852).status;
        let worker1_csrf = csrf_of t worker1 in
        let worker1_uid = user_of t worker1 in
        let admin_uid = user_of t admin in
        let pat_expiry_ms = start_ms + 3_600_000 in
        let issue_pat browser csrf ~effects ~expires_at_ms =
          let body =
            Yojson.Safe.to_string
              (`Assoc
                 [ "name", `String "a test"
                 ; ( "scope"
                   , `Assoc
                       [ "runtimes", `String "all"
                       ; "channels", `List [ `String "direct" ]
                       ; "allowed_effects", `List (List.map (fun e -> `String e) effects)
                       ] )
                 ; ( "expires_at_ms"
                   , match expires_at_ms with
                     | None -> `Null
                     | Some ms -> `Int ms )
                 ])
          in
          let reply =
            send
              browser
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/pats"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
              ~body
          in
          Alcotest.(check int) ("issue PAT: " ^ reply.body) 200 reply.status;
          match member "pat_id" reply, member "token" reply with
          | Some (`String pid), Some (`String tok) -> get_ok (Pat_id.of_string pid), tok
          | _ -> Alcotest.failf "missing pat_id/token in %S" reply.body
        in
        let admin_pat_id, _admin_pat_tok =
          issue_pat admin admin_csrf ~effects:[ "read_state"; "use_tool" ] ~expires_at_ms:(Some pat_expiry_ms)
        in
        let ro_pat_id, _ro_pat_tok =
          issue_pat admin admin_csrf ~effects:[ "read_state" ] ~expires_at_ms:None
        in
        let worker_pat_id, _worker_pat_tok =
          issue_pat worker1 worker1_csrf ~effects:[ "read_state"; "use_tool" ] ~expires_at_ms:None
        in
        let svc_id = get_ok (Service_id.of_string "svc-play-sse") in
        let svc_cred_id =
          match
            Authz_service_credential.issue
              t.routes.R.zone
              ~service_id:svc_id
              ~draw:(fun () -> "cred-play-sse-1")
          with
          | Ok token -> Authz_credential_token.Service_credential.id token
          | Error err -> Alcotest.fail (Authz_write.error_to_string err)
        in
        let invite_reply =
          send
            admin
            router
            ~meth:"POST"
            ~path:"/api/v1/play/invites"
            ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
            ~body:{|{"name":"sseguest","hours":1}|}
        in
        Alcotest.(check int) ("Admin issues play invite: " ^ invite_reply.body) 201 invite_reply.status;
        let trusted_snap =
          match Authz_zone.read t.routes.R.zone with
          | Error _ -> Alcotest.fail "zone unreadable"
          | Ok trusted -> trusted
        in
        let authz_state = (trusted_snap :> Authz_zone.snapshot).Authz_zone.state in
        let session_caller_of_browser browser =
          match List.assoc_opt Q.session_cookie browser.cookies with
          | None -> Alcotest.fail "browser has no session cookie"
          | Some raw ->
            let req =
              { Masc.Auth_gate.credentials =
                  { Authz_credential_presentation.authorization = []
                  ; internal_token = []
                  ; session_cookies = [ raw ]
                  ; query_credential = false
                  }
              ; method_ = Q.Safe
              ; origin = Q.No_origin
              ; csrf = None
              }
            in
            (match
               Server_account_dashboard_bridge.authorize
                 trusted_snap
                 ~now_ms:start_ms
                 Server_account_dashboard_bridge.Workspace_read
                 req
             with
             | Error answer -> Alcotest.failf "session authorize failed: %s" answer.R.body
             | Ok auth -> auth.Server_account_dashboard_bridge.caller)
        in
        let admin_sess_caller = session_caller_of_browser admin in
        let worker_sess_caller = session_caller_of_browser worker1 in
        let admin_sid =
          match admin_sess_caller.Masc.Auth_gate.binding with
          | Masc.Auth_gate.Session sid -> sid
          | Masc.Auth_gate.Pat _ | Masc.Auth_gate.Service_credential _ | Masc.Auth_gate.Player_credential _ ->
            Alcotest.fail "expected Session binding for admin"
        in
        let worker_sid =
          match worker_sess_caller.Masc.Auth_gate.binding with
          | Masc.Auth_gate.Session sid -> sid
          | Masc.Auth_gate.Pat _ | Masc.Auth_gate.Service_credential _ | Masc.Auth_gate.Player_credential _ ->
            Alcotest.fail "expected Session binding for worker1"
        in
        let player_cred_id =
          match Authz_player_credential_state.bindings authz_state.Authz_state.player_credentials with
          | (cid, _) :: _ -> cid
          | [] -> Alcotest.fail "no player credential in authz state"
        in
        let make_caller ~principal ~role ~pat_binding binding : Masc.Auth_gate.authenticated =
          { Masc.Auth_gate.principal; role; pat_binding; binding; narrowing = Auth.Unnarrowed }
        in
        let admin_pat_caller =
          make_caller
            ~principal:(Principal.Human admin_uid)
            ~role:Masc_domain.Admin
            ~pat_binding:Pat_binding.Not_pat
            (Masc.Auth_gate.Pat admin_pat_id)
        in
        let svc_caller =
          make_caller
            ~principal:(Principal.Service svc_id)
            ~role:Masc_domain.Worker
            ~pat_binding:Pat_binding.Not_pat
            (Masc.Auth_gate.Service_credential svc_cred_id)
        in
        let player_caller =
          make_caller
            ~principal:(Principal.Human admin_uid)
            ~role:Masc_domain.Player
            ~pat_binding:Pat_binding.Not_pat
            (Masc.Auth_gate.Player_credential player_cred_id)
        in
        (* Verify real expiry deadlines for Session, bounded PAT, Service_credential, and Player_credential. *)
        let expected_session_exp =
          match Authz_session_state.find authz_state.Authz_state.sessions admin_sid with
          | Some s ->
            Some
              (float_of_int (s.Authz_session_state.issued_at_ms + Authz_session_state.lifetime_ms)
               /. 1000.0)
          | None -> Alcotest.fail "admin session not found in authz state"
        in
        Alcotest.(check (option (float 0.001)))
          "Session reports real issued_at + lifetime expiry"
          expected_session_exp
          (Play_events.expires_at_of_multi_account ~authz_state admin_sess_caller);
        Alcotest.(check (option (float 0.001)))
          "Bounded PAT reports real expires_at_ms expiry"
          (Some (float_of_int pat_expiry_ms /. 1000.0))
          (Play_events.expires_at_of_multi_account ~authz_state admin_pat_caller);
        Alcotest.(check (option (float 0.001)))
          "Service_credential has no fixed expiry (revocation-only)"
          None
          (Play_events.expires_at_of_multi_account ~authz_state svc_caller);
        Alcotest.(check bool)
          "Player_credential reports real expiry"
          true
          (Option.is_some (Play_events.expires_at_of_multi_account ~authz_state player_caller));
        (* Active bindings are admitted; read-only PAT lacking Use_tool is refused;
           Admin PAT never holds CanAdmin. *)
        Alcotest.(check bool)
          "active Admin Session admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session admin_sid));
        Alcotest.(check bool)
          "active Worker Session admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session worker_sid));
        Alcotest.(check bool)
          "active Admin PAT with Use_tool admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat admin_pat_id));
        Alcotest.(check bool)
          "active Worker PAT with Use_tool admitted"
          true
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat worker_pat_id));
        Alcotest.(check bool)
          "read-only PAT without Use_tool refused"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat ro_pat_id));
        Alcotest.(check bool)
          "Admin PAT never satisfies CanAdmin"
          false
          (Server_auth_context.multi_account_binding_active
             ~permission:Masc_domain.CanAdmin
             (Masc.Auth_gate.Pat admin_pat_id));
        Alcotest.(check bool)
          "active Service_credential admitted"
          true
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Service_credential svc_cred_id));
        Alcotest.(check bool)
          "active Player_credential admitted"
          true
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Player_credential player_cred_id));
        (* Revoking each binding immediately closes the Play SSE guard. *)
        let revoke_play =
          send
            admin
            router
            ~meth:"DELETE"
            ~path:"/api/v1/play/invites/sseguest"
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("revoke play invite: " ^ revoke_play.body) 200 revoke_play.status;
        Alcotest.(check bool)
          "revoked Player_credential closes Play SSE"
          false
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Player_credential player_cred_id));
        (match Authz_service_credential.revoke t.routes.R.zone svc_cred_id with
         | Ok () -> ()
         | Error err -> Alcotest.fail (Authz_write.error_to_string err));
        Alcotest.(check bool)
          "revoked Service_credential closes Play SSE"
          false
          (Play_events.multi_account_binding_active
             ~binding:(Masc.Auth_gate.Service_credential svc_cred_id));
        let revoke_pat =
          send
            admin
            router
            ~meth:"DELETE"
            ~path:("/api/v1/auth/pats/" ^ Pat_id.to_string admin_pat_id)
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("revoke PAT: " ^ revoke_pat.body) 204 revoke_pat.status;
        Alcotest.(check bool)
          "revoked PAT closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat admin_pat_id));
        (* Disabling a Human principal immediately invalidates both its Session and its PAT. *)
        let disable_worker =
          send
            admin
            router
            ~meth:"POST"
            ~path:("/api/v1/auth/members/" ^ User_id.to_string worker1_uid ^ "/disable")
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("disable worker1: " ^ disable_worker.body) 200 disable_worker.status;
        Alcotest.(check bool)
          "disabled principal's Session closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session worker_sid));
        Alcotest.(check bool)
          "disabled principal's PAT closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Pat worker_pat_id));
        (* Signing out revokes the Admin Session. *)
        let logout =
          send
            admin
            router
            ~meth:"POST"
            ~path:"/auth/logout"
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) ("admin logout: " ^ logout.body) 204 logout.status;
        Alcotest.(check bool)
          "revoked Admin Session closes Play SSE"
          false
          (Play_events.multi_account_binding_active ~binding:(Masc.Auth_gate.Session admin_sid))))))
;;

(* RFC keeper-events-reach-their-readers §8, HTTP. Admin, a Member who owns a
   Person Keeper, and another Member each open the hub's observer streams
   (/mcp?sse_kind=observer with and without an MCP session, /ag-ui/events)
   and /events/presence. Every Keeper event is sent through the producer that
   sends it in production, so the topic it carries is the one that producer
   chooses. A session reads a Person Keeper's events only if it is the owner,
   an Operator Keeper's events and operator_snapshot only if it is an Admin
   browser session, and the same holds for replay and after the Admin is
   lowered while connected. A Workspace sentinel sent after the events bounds
   each negative check: the hub keeps one queue per session in send order. *)
let hub_keeper_events_reach_only_their_readers () =
  with_installation (fun t ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous_fs with
        | Some fs -> Fs_compat.set_fs fs
        | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Masc_test_deps.with_server_switch (fun sw ->
      let clock = Eio.Stdenv.clock t.env in
      let mono_clock = Eio.Stdenv.mono_clock t.env in
      let net = Eio.Stdenv.net t.env in
      let proc_mgr = Eio.Stdenv.process_mgr t.env in
      let fs = Eio.Stdenv.fs t.env in
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
        let state =
          Masc.Mcp_server_eio.create_state_eio
            ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~base_path:t.base
        in
        ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
        with_unified_router ~t ~sw ~state (fun router ->
          (* Admin (lowered later), a second Admin, the owner and another Member. *)
          let admin = fresh_browser () in
          Alcotest.(check int)
            "Admin signs in"
            200
            (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:901).status;
          let admin_csrf = csrf_of t admin in
          let admin_id = User_id.to_string (user_of t admin) in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":902}|})
          in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":903}|})
          in
          let owner = fresh_browser () in
          Alcotest.(check int) "the owner joins" 200 (sign_in t owner ~user_id:902).status;
          let owner_csrf = csrf_of t owner in
          let other = fresh_browser () in
          Alcotest.(check int) "another Member joins" 200 (sign_in t other ~user_id:903).status;
          let other_csrf = csrf_of t other in
          let invite_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/invites"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:{|{"role":"admin"}|}
          in
          Alcotest.(check int) ("issue a second Admin invite: " ^ invite_reply.body) 200 invite_reply.status;
          let second_invite =
            match member "link" invite_reply with
            | Some (`String link) ->
              (match String.split_on_char '#' link with
               | [ _; token ] -> token
               | _ -> Alcotest.failf "unexpected invite link %S" link)
            | _ -> Alcotest.failf "no link in %S" invite_reply.body
          in
          let second_admin = fresh_browser () in
          Alcotest.(check int)
            "a second Admin joins"
            200
            (sign_in ~fields:[ "invite", second_invite ] t second_admin ~user_id:904).status;
          let second_admin_csrf = csrf_of t second_admin in
          let pat_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/pats"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:
                {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state","use_tool"]},"expires_at_ms":null}|}
          in
          Alcotest.(check int) ("issue an Admin PAT: " ^ pat_reply.body) 200 pat_reply.status;
          let admin_pat =
            match member "token" pat_reply with
            | Some (`String token) -> token
            | _ -> Alcotest.failf "no PAT token in %S" pat_reply.body
          in
          (* The owner's Person Keeper and an Operator Keeper. *)
          let owned_name = "kp-hub-topic-owned" and fleet_name = "op-hub-topic-fleet" in
          let owner_uid = user_of t owner in
          (match
             Z.commit
               t.routes.R.zone
               { Z.author = Authz_records.Author.Authenticated (Principal.Human owner_uid)
               ; kind = Authz_record.Kind.Keeper
               ; body =
                   get_ok
                     (Authz_keeper_event.to_body
                        (Authz_keeper_event.Made
                           { keeper_id = get_ok (Keeper_id.of_string "hub-topic-owned")
                           ; user_id = owner_uid
                           ; engine_name = get_ok (Engine_name.of_string owned_name)
                           ; policy_id = get_ok (Policy_id.of_string "hub-topic-policy")
                           ; turn_scope = Authorization_scope.all
                           }))
               }
           with
           | Ok (_ : Z.committed) -> ()
           | Error err -> Alcotest.failf "keeper commit failed: %s" (Z.error_detail err));
          (match
             Authz_keeper.register_operator
               t.routes.R.zone
               ~author:Authz_records.Author.Local_operator
               (get_ok (Engine_name.of_string fleet_name))
           with
           | Ok () -> ()
           | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
          (* Streams. *)
          let sse_accept = [ "Accept", "text/event-stream" ] in
          let as_browser browser = ("Origin", same_origin) :: sse_accept @ cookie_headers browser in
          let as_pat = ("Authorization", "Bearer " ^ admin_pat) :: sse_accept in
          let open_stream ~label ~headers path =
            let output, drain = open_exchange ~authority router ~meth:"GET" ~path ~headers ~body:"" in
            Alcotest.(check bool) (label ^ " stays open") false (drain ());
            let reply = parse (Buffer.contents output) in
            Alcotest.(check int) (label ^ " is admitted") 200 reply.status;
            label, reply, output, drain
          in
          let observer label headers = open_stream ~label:(label ^ " observer") ~headers "/mcp?sse_kind=observer" in
          let mcp_session browser csrf client =
            let init =
              send_async
                ~clock
                browser
                router
                ~meth:"POST"
                ~path:"/mcp"
                ~headers:
                  ([ "Content-Type", "application/json"
                   ; "Accept", "application/json, text/event-stream"
                   ]
                   @ changing ~csrf ())
                ~body:
                  (rpc
                     ~id:1
                     "initialize"
                     ~params:
                       (`Assoc
                          [ "protocolVersion", `String "2025-06-18"
                          ; "capabilities", `Assoc []
                          ; "clientInfo", `Assoc [ "name", `String client; "version", `String "1" ]
                          ]))
                ()
            in
            Alcotest.(check int) (client ^ " initializes MCP: " ^ init.body) 200 init.status;
            match all "mcp-session-id" init with
            | [ session_id ] -> session_id
            | [] | _ :: _ :: _ -> Alcotest.failf "%s got no single MCP session id" client
          in
          let session_observer label browser csrf =
            let session_id = mcp_session browser csrf label in
            open_stream
              ~label:(label ^ " session observer")
              ~headers:(("Mcp-Session-Id", session_id) :: as_browser browser)
              "/mcp?sse_kind=observer"
          in
          (* /ag-ui/events and /events/presence back a hub session only for a
             known MCP session, so each stream rides on its own initialized one;
             sharing one with the session observer would replace that client. *)
          let on_own_session ~label browser csrf path =
            let session_id = mcp_session browser csrf label in
            open_stream ~label ~headers:(("Mcp-Session-Id", session_id) :: as_browser browser) path
          in
          let agui label browser csrf = on_own_session ~label:(label ^ " AG-UI") browser csrf "/ag-ui/events" in
          let presence label browser csrf =
            on_own_session ~label:(label ^ " presence") browser csrf "/events/presence"
          in
          let owner_observer = observer "owner" (as_browser owner) in
          let other_observer = observer "other Member" (as_browser other) in
          let admin_observer = observer "Admin" (as_browser admin) in
          let pat_observer = observer "Admin PAT" as_pat in
          let observers =
            [ `Owner, owner_observer
            ; `Owner, session_observer "owner" owner owner_csrf
            ; `Owner, agui "owner" owner owner_csrf
            ; `Other, other_observer
            ; `Other, session_observer "other Member" other other_csrf
            ; `Other, agui "other Member" other other_csrf
            ; `Admin, admin_observer
            ; `Admin, agui "Admin" admin admin_csrf
            ; `Admin_pat, pat_observer
            ]
          in
          let presences =
            [ `Owner, presence "owner" owner owner_csrf
            ; `Other, presence "other Member" other other_csrf
            ; `Admin, presence "Admin" admin admin_csrf
            ]
          in
          let await (label, _, output, drain) marker =
            match
              Eio.Time.with_timeout clock 10.0 (fun () ->
                let rec wait () =
                  ignore (drain () : bool);
                  if contains ~sub:marker (Buffer.contents output) then Ok ()
                  else (
                    Eio.Fiber.yield ();
                    wait ())
                in
                wait ())
            with
            | Ok () -> ()
            | Error `Timeout -> Alcotest.failf "%s never received %s" label marker
          in
          let rec frames text =
            match split_once ~on:"\n\n" text with
            | None -> [ text ]
            | Some (frame, rest) -> frame :: frames rest
          in
          let frames_with (_, _, output, _) parts =
            List.filter
              (fun frame -> List.for_all (fun sub -> contains ~sub frame) parts)
              (frames (Buffer.contents output))
          in
          let saw stream parts = frames_with stream parts <> [] in
          let sentinel marker =
            Masc.Sse.broadcast_to
              ~about:Masc.Sse.About.Workspace
              Masc.Sse.Observers
              (`Assoc
                 [ "type", `String "workspace_dataset_changed"
                 ; "dataset", `String "goals"
                 ; "marker", `String marker
                 ])
          in
          (* The events, each from the producer that sends it in production. *)
          let cursor_id = Masc.Sse.current_id () in
          Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:owned_name ();
          Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:fleet_name ();
          ignore
            (Masc.Keeper_approval_queue_projection.record_pending
               ~call_summary:None
               { Keeper_approval_queue_rules_types.id = "hub-topic-approval"
               ; keeper_name = owned_name
               ; tool_name = "hub_topic_tool"
               ; input_hash = "hub-topic-input"
               ; input = `Assoc []
               ; sequence = 1
               ; requested_at = 1.0
               ; turn_id = None
               ; origin = Keeper_approval_origin.unavailable
               ; request_context = None
               ; observation = None
               ; cable_handover = None
               ; task_id = None
               ; goal_id = None
               ; continuation_channel = Keeper_continuation_channel.unrouted "hub topic test"
               ; audit_base_path = t.base
               ; summary_status = Keeper_approval_queue_rules_types.Summary_not_requested
               ; exact_attempt = Keeper_approval_queue_rules_types.Exact_unbound
               ; summary_attempt_disposition = Keeper_approval_queue_rules_types.Summary_attempt_ready
               });
          Masc.Workspace_dataset_event.announce
            (Masc.Workspace_dataset_event.Keeper_metrics { keeper = owned_name });
          Masc.Keeper_registry_broadcast.composite_changed ~name:owned_name ~ts_unix:1.0;
          let after_events = "hub-topic-after-events" in
          sentinel after_events;
          let presence_marker = "hub-topic-presence-sentinel" in
          Masc.Sse.broadcast_presence
            ~about:Masc.Sse.About.Workspace
            (`Assoc [ "type", `String presence_marker ]);
          let owned_events =
            [ "the owner's Keeper chat row", [ "keeper_chat_appended"; owned_name ]
            ; "the owner's Keeper approval", [ "approval:pending"; owned_name ]
            ; "the owner's Keeper metrics dataset", [ "workspace_dataset_changed"; owned_name ]
            ; "the owner's Keeper composite", [ "keeper_composite_changed"; owned_name ]
            ]
          in
          let fleet_chat = [ "keeper_chat_appended"; fleet_name ] in
          List.iter
            (fun (who, ((label, _, _, _) as stream)) ->
              await stream after_events;
              List.iter
                (fun (event, parts) ->
                  Alcotest.(check bool)
                    (Printf.sprintf "%s: %s" label event)
                    (match who with
                     | `Owner -> true
                     | `Other | `Admin | `Admin_pat -> false)
                    (saw stream parts))
                owned_events;
              Alcotest.(check bool)
                (label ^ ": the Operator Keeper's chat row")
                (match who with
                 | `Admin -> true
                 | `Owner | `Other | `Admin_pat -> false)
                (saw stream fleet_chat))
            observers;
          List.iter
            (fun (who, ((label, _, _, _) as stream)) ->
              await stream presence_marker;
              Alcotest.(check bool)
                (label ^ ": the owner's Keeper composite")
                (match who with
                 | `Owner -> true
                 | `Other | `Admin -> false)
                (saw stream [ "keeper_composite_changed"; owned_name ]))
            presences;
          (* An event about the Operator Keepers, sent to the observers:
             the Admin browser session reads it, a Member and an Admin PAT do not. *)
          let fork_event = "keeper_forks_changed" in
          Masc.Sse.broadcast_to
            ~about:Masc.Sse.About.Operators
            Masc.Sse.Observers
            (`Assoc [ "type", `String fork_event; "name", `String fleet_name ]);
          await admin_observer fork_event;
          let after_operators = "hub-topic-after-operators" in
          sentinel after_operators;
          List.iter
            (fun ((label, _, _, _) as stream) ->
              await stream after_operators;
              Alcotest.(check bool) (label ^ ": " ^ fork_event) false (saw stream [ fork_event ]))
            [ owner_observer; other_observer; pat_observer ];
          (* Replay: a session that comes back with its cursor reads the same. *)
          let cursor_of (label, (reply : reply), _, _) =
            match Sse_wire.decode_observer_response reply.headers with
            | Ok (handshake : Sse_wire.observer_handshake) ->
              ({ instance_id = handshake.instance_id; event_id = cursor_id } : Sse_wire.observer_cursor)
            | Error detail -> Alcotest.failf "%s handshake: %s" label detail
          in
          List.iter
            (fun (who, browser, ((label, _, _, _) as stream)) ->
              let resumed =
                open_stream
                  ~label:(label ^ " resumed")
                  ~headers:(Sse_wire.observer_cursor_headers (Some (cursor_of stream)) @ as_browser browser)
                  "/mcp?sse_kind=observer"
              in
              await resumed after_events;
              Alcotest.(check bool)
                (label ^ " resumed: the owner's Keeper chat row")
                (match who with
                 | `Owner -> true
                 | `Other -> false)
                (saw resumed [ "keeper_chat_appended"; owned_name ]);
              Alcotest.(check bool)
                (label ^ " resumed: the owner's Keeper approval")
                (match who with
                 | `Owner -> true
                 | `Other -> false)
                (saw resumed [ "approval:pending"; owned_name ]))
            [ `Owner, owner, owner_observer; `Other, other, other_observer ];
          (* Lowered while connected: the next Operator Keeper event does not reach
             the first Admin's session. *)
          let lowered =
            send
              second_admin
              router
              ~meth:"POST"
              ~path:("/api/v1/auth/members/" ^ admin_id ^ "/revoke-admin")
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:second_admin_csrf ())
              ~body:{|{"cause":"operational"}|}
          in
          Alcotest.(check int) ("the second Admin lowers the first: " ^ lowered.body) 200 lowered.status;
          Masc.Keeper_chat_broadcast.chat_appended ~keeper_name:fleet_name ();
          let after_lowering = "hub-topic-after-lowering" in
          sentinel after_lowering;
          await admin_observer after_lowering;
          Alcotest.(check int)
            "the lowered Admin read only the Operator Keeper row sent before it was lowered"
            1
            (List.length (frames_with admin_observer fleet_chat))))))
;;

(* A shared Keeper's records leave the pool when the owner stops acting
   even though the list still says Shared_pool. A repeated make and an
   unrelated registration must not interrupt readers. *)
let a_change_of_a_persons_keepers_is_heard () =
  with_installation (fun t ->
    let router = Server_login_http.add_person_routes t.routes ~sw:t.sw ~env:t.env ~base_path:t.base
      ~observer_cursor:no_observer_position t.router in
    let admin = fresh_browser () in
    Alcotest.(check int)
      "the Admin joins"
      200
      (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:583231).status;
    let admin_csrf = csrf_of t admin in
    let (_ : string) =
      registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":583232}|})
    in
    let owner = fresh_browser () in
    Alcotest.(check int) "the owner joins" 200 (sign_in t owner ~user_id:583232).status;
    let csrf = csrf_of t owner in
    let user_id = user_of t owner in
    let listed () =
      let state = (Authz_zone.snapshot t.routes.R.zone).Authz_zone.state in
      Masc.Personal_keepers_view.load state user_id
      |> List.map (fun (keeper : Masc.Personal_keepers_view.keeper) ->
        ( keeper.keeper_id
        , Authz_keeper_event.readers_to_string keeper.readers
        , Masc.Keeper_access.check ~state ~caller:Operator_keeper_turn ~scope:Private_read
            ~keeper:keeper.engine_name ))
    in
    let heard = ref [] in
    let unsubscribe =
      Masc.Personal_keepers_view.subscribe_changed (fun () -> heard := listed () :: !heard)
    in
    Fun.protect ~finally:unsubscribe (fun () ->
      let post path body =
        let reply =
          send
            owner
            router
            ~meth:"POST"
            ~path
            ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
            ~body
        in
        Alcotest.(check int) (path ^ ": " ^ reply.body) 200 reply.status
      in
      let make () = post Masc.Auth_preview_keeper.keepers_path {|{"keeper_id":"keeper-1"}|} in
      make ();
      make ();
      let (_ : string) = registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":7}|}) in
      post
        Masc.Auth_preview_keeper.readers_path
        {|{"keeper_id":"keeper-1","readers":"shared_pool"}|};
      let change_owner action =
        let reply =
          send admin router ~meth:"POST"
            ~path:("/api/v1/auth/members/" ^ User_id.to_string user_id ^ "/" ^ action)
            ~headers:(changing ~csrf:admin_csrf ())
        in
        Alcotest.(check int) (action ^ ": " ^ reply.body) 200 reply.status
      in
      change_owner "disable";
      change_owner "enable";
      Alcotest.(check (list (list (triple string string bool))))
        "each change is heard with the visibility already in force"
        [ [ "keeper-1", "owner_only", false ]
        ; [ "keeper-1", "shared_pool", true ]
        ; [ "keeper-1", "shared_pool", false ]
        ; [ "keeper-1", "shared_pool", true ]
        ]
        (List.rev !heard)))
;;

let suites =
  [ ( "observers"
    , [ Alcotest.test_case
            "a listen opened while the engine starts hears the tools change"
            `Quick
            a_listen_opened_while_the_engine_starts_hears_the_tools_change
      ; Alcotest.test_case
            "a listen ends once its token is revoked"
            `Quick
            a_listen_ends_once_its_token_is_revoked
      ; Alcotest.test_case "a change of a person's Keepers is heard" `Quick
            a_change_of_a_persons_keepers_is_heard
      ; Alcotest.test_case
            "browser confirmations preserve broadcast origins and reject invalid stored actions"
            `Quick browser_operator_confirmations
      ; Alcotest.test_case "account observer closes on same-path replacement" `Quick
            account_observer_resumes_only_its_own_run
      ; Alcotest.test_case "who-am-I carries the observer position" `Quick
            whoami_carries_the_observer_position
      ; Alcotest.test_case
            "account observer events reach only the people who may read them"
            `Quick
            account_observer_events_reach_only_their_readers
      ; Alcotest.test_case
            "play events SSE re-validates and expires Session, PAT, Service, and Player bindings"
            `Quick
            play_events_sse_binding_revocation_and_expiry
      ; Alcotest.test_case
            "hub Keeper events reach only the people who may read that Keeper"
            `Quick
            hub_keeper_events_reach_only_their_readers
      ] )
  ]
