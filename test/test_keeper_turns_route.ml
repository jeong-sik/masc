open Masc

(* Interrupt and run-next, the two commands on a Keeper's running turn, and the
   waiting read every [Query.keeperTurns] shares. *)

(* Drive the handler the way an HTTP server would: hand its request to a
   Server_connection and collect the response bytes it writes. The write
   result is reported for the full iovec length, not 0 bytes — reporting
   zero would stall the connection's writer and hang the test. *)
let request_response ~handle ~request =
  let output = Buffer.create 512 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
        handle (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length request) request in
  ignore
    (Httpun.Server_connection.read_eof connection input ~off:0
       ~len:(Bigstringaf.length input));
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let written =
        List.fold_left
          (fun acc (iov : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string output
               (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
             acc + iov.len)
          0 iovecs
      in
      Httpun.Server_connection.report_write_result connection (`Ok written);
      drain ()
    | `Yield | `Close _ -> ()
  in
  drain ();
  Buffer.contents output
;;

let post_response ~handle body =
  request_response ~handle
    ~request:(Printf.sprintf "POST / HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
      (String.length body) body)
;;

let with_pending_confirm_reader read f =
  let previous = Atomic.get Workspace_hooks.operator_pending_confirm_read_result_fn in
  Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn read;
  Fun.protect ~finally:(fun () ->
    Atomic.set Workspace_hooks.operator_pending_confirm_read_result_fn previous) f
;;

let with_pending_confirm_read_result value =
  with_pending_confirm_reader (fun _ -> value)
;;

let with_session_caller (fx : Masc_test_rbac_fixture.t) cookie f =
  let trusted =
    match Authz_zone.read fx.zone with
    | Ok snapshot -> snapshot
    | Error _ -> Alcotest.fail "fixture zone uncertain"
  in
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let gate_req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value cookie ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth gate_req with
  | Ok (Auth_gate.Authenticated caller) ->
    Server_auth_context.with_caller ~caller ~state:authz_state f
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
    Alcotest.fail "fixture session refused by Auth_gate"
;;

let with_admin_caller (fx : Masc_test_rbac_fixture.t) f =
  with_session_caller fx fx.admin_session f
;;

let with_test_state_fx f =
  let dir = Filename.temp_file "keeper-turns" ".dir" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config dir in
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
      let request_authority =
        match
          Server_request_authority.of_host_port ~host:"localhost" ~port:8935
        with
        | Ok authority -> authority
        | Error `Malformed -> Alcotest.fail "test authority must be valid"
      in
      Server_request_authority.with_current request_authority (fun () ->
        Masc_test_rbac_fixture.with_fixture
          ~base_path:dir
          ~operator_keepers:
            [ "priority-route"
            ; "alpha"
            ]
          (fun fx ->
            with_admin_caller fx (fun () ->
              ignore (Workspace.init config ~agent_name:None);
              let state = Mcp_server_eio.For_testing.create_state ~base_path:dir () in
              with_pending_confirm_read_result (Ok []) (fun () -> f ~sw ~fx ~config ~state)))))
;;

let with_test_state f =
  with_test_state_fx (fun ~sw ~fx:_ ~config ~state -> f ~sw ~config ~state)
;;

(* A scan is the same whoever reads. What a reader may not see is left out of
   their own answer afterwards, so an administrator and a member share one. *)
let test_overlapping_reads_share_one_fresh_waiting_scan () =
  with_test_state (fun ~sw ~config ~state:_ ->
    let started, mark_started = Eio.Promise.create () in
    let release, release_first = Eio.Promise.create () in
    let scans = ref 0 in
    let read_pending _ =
      incr scans;
      if !scans = 1 then (
        Eio.Promise.resolve mark_started ();
        Eio.Promise.await release;
        Error "first observation failed")
      else Ok []
    in
    let read role () =
      Server_keeper_waiting_inventory.keeper_turns_by_name
        ~caller:
          (Keeper_access.Caller
             { (Masc_test_deps.operator_caller ()) with Auth_gate.role })
        config
    in
    let administrator = read Masc_domain.Admin and member = read Masc_domain.Worker in
    with_pending_confirm_reader read_pending (fun () ->
      let first = Eio.Fiber.fork_promise ~sw administrator in
      Eio.Promise.await started;
      let second = Eio.Fiber.fork_promise ~sw administrator in
      let third = Eio.Fiber.fork_promise ~sw member in
      Alcotest.(check int) "overlapping reads wait for the scan in progress" 1 !scans;
      Eio.Promise.resolve release_first ();
      (match Eio.Promise.await_exn first with
       | Ok (Waiting_unavailable { errors = _ :: _; _ }) -> ()
       | Ok (Waiting_unavailable _ | Waiting_by_name _) | Error _ ->
         Alcotest.fail "the first reader must see its own read failure");
      List.iter
        (fun answer ->
          match Eio.Promise.await_exn answer with
          | Ok (Server_keeper_waiting_inventory.Waiting_by_name []) -> ()
          | Ok (Waiting_by_name _ | Waiting_unavailable _) | Error _ ->
            Alcotest.fail "later readers must see the fresh observation")
        [ second; third ];
      Alcotest.(check int) "later readers shared one scan" 2 !scans;
      ignore (member () : (Server_keeper_waiting_inventory.turns_waiting, string) result);
      Alcotest.(check int) "a completed scan is not kept" 3 !scans))
;;

let test_interrupt_rejects_invalid_or_conflicting_identity () =
  with_test_state (fun ~sw:_ ~config:_ ~state ->
    List.iter (fun body ->
      let response = post_response
        ~handle:(Server_routes_http_keeper_control.handle_keeper_turn_interrupt ~actor:"turns-route-test" state) body in
      Alcotest.(check bool) "bad identity is rejected before any cancellation" true
        (String_util.contains_substring response "400 Bad Request"))
      [ "{"; {|{"name":"alpha","interrupt_token":null}|}
      ; {|{"name":"alpha","interrupt_token":""}|}
      ; {|{"name":"alpha","interrupt_token":4}|}
      ; {|{"name":"alpha","request_id":"operation-1","interrupt_token":"bd985f83-b447-45ee-a638-2e2a71f4e144"}|} ])
;;

let test_run_next_ownership_and_started_boundary () =
  with_test_state (fun ~sw ~config ~state ->
    let name = "priority-route" in
    let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String name;"trace_id",`String "trace-priority-route";"activation_mode",`String "manual"]) with
      | Ok meta -> meta | Error detail -> Alcotest.fail detail in
    (match Keeper_meta_store.replace_snapshot config meta with Ok () -> () | Error e -> Alcotest.fail e);
    (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
     | Ok _ -> () | Error e -> Alcotest.fail (Keeper_owner_registry.install_error_to_string e));
    let operation_id raw = match Keeper_chat_operation.Operation_id.of_string raw with
      | Ok id -> id | Error e -> Alcotest.fail e in
    let submit actor raw =
      let source = `Assoc
        ["schema",`String "masc.keeper_chat_operation.source.v5";"submitted_by",`String actor
        ;"thread_id",`String ("keeper:" ^ name)
        ;"continuation_channel",`Assoc ["kind",`String "dashboard";"thread_id",`String ("keeper:" ^ name)]
        ;"surface",`Assoc ["kind",`String "dashboard"]
        ;"channel",`String "";"channel_user_id",`String "";"channel_user_name",`String "";"channel_workspace_id",`String ""
        ;"conversation_id",`Null;"external_message_id",`Null;"workspace_id",`Null;"extra_mentions",`List []
        ;"sender_keeper",`Null;"user_row_origin",`String "needs_append";"person_caller",`Null
        ;"dashboard_sender",`Null] in
      let input = Keeper_chat_operation_payload.input_to_json ~message:raw ~user_blocks:[]
        ~turn_instructions:None ~surface_context:None ~attachments:[] in
      match Keeper_owner_registry.submit_operation ~base_path:config.base_path ~keeper_name:name
        ~operation_id:(operation_id raw) ~source ~input with
      | Ok _ -> () | Error e -> Alcotest.fail (Keeper_owner_registry.command_error_to_string e) in
    submit "other-keeper" "other-first";
    submit "masc-tui" "mine";
    let owner = match Keeper_owner_registry.get ~base_path:config.base_path ~keeper_name:name with
      | Ok owner -> owner | Error e -> Alcotest.fail (Keeper_owner_registry.lookup_error_to_string e) in
    let order () = match Keeper_owner.list_queued_operations owner ~after_sequence:None ~limit:10 with
      | Ok rows -> List.map (fun (row:Keeper_chat_operation.t) -> Keeper_chat_operation.Operation_id.to_string row.operation_id) rows
      | Error e -> Alcotest.fail (Keeper_owner_error.error_to_string e) in
    let request ?predecessors id = Yojson.Safe.to_string (`Assoc
      (["name",`String name;"request_id",`String id;"interrupt_token",`Null]
       @ match predecessors with
         | None -> []
         | Some ids -> ["priority_predecessors",`List (List.map (fun id -> `String id) ids)])) in
    let post ?predecessors id = post_response
      ~handle:(Server_routes_http_keeper_control.handle_keeper_run_next state ~actor:"masc-tui")
      (request ?predecessors id) in
    Alcotest.(check bool) "other producer is forbidden" true (String_util.contains_substring (post "other-first") "403 Forbidden");
    Alcotest.(check (list string)) "forbidden action changes nothing" ["other-first";"mine"] (order ());
    Alcotest.(check bool) "own queued input is prioritized" true (String_util.contains_substring (post "mine") "200 OK");
    Alcotest.(check (list string)) "only own input moves" ["mine";"other-first"] (order ());
    ignore (post "mine");
    Alcotest.(check (list string)) "replayed command has no duplicate" ["mine";"other-first"] (order ());
    (match Keeper_owner.claim_next_operation owner with Ok (Some _) -> () | _ -> Alcotest.fail "claim failed");
    (* Claiming the promoted [mine] leaves [other-first] queued. It must
       survive both the rejected predecessor and the later FIFO cohort. *)
    Alcotest.(check bool) "running input is not replayed or interrupted" true
      (String_util.contains_substring (post "mine") "409 Conflict");
    submit "other-keeper" "outsider";
    List.iter (submit "masc-tui") ["mine-a"; "mine-b"; "mine-c"];
    Alcotest.(check bool) "foreign predecessor is rejected" true
      (String_util.contains_substring
         (post ~predecessors:["outsider"] "mine-b") "409 Conflict");
    Alcotest.(check (list string)) "foreign predecessor changes no order"
      ["other-first";"outsider";"mine-a";"mine-b";"mine-c"] (order ());
    Alcotest.(check bool) "first automatic priority accepted" true
      (String_util.contains_substring (post ~predecessors:[] "mine-a") "200 OK");
    Alcotest.(check bool) "second automatic priority accepted" true
      (String_util.contains_substring
         (post ~predecessors:["mine-a"] "mine-b") "200 OK");
    Alcotest.(check bool) "third automatic priority accepted" true
      (String_util.contains_substring
         (post ~predecessors:["mine-a";"mine-b"] "mine-c") "200 OK");
    Alcotest.(check (list string)) "HTTP automatic priority persists accepted FIFO"
      ["mine-a";"mine-b";"mine-c";"other-first";"outsider"] (order ()))
;;

let test_run_next_enforces_d4_person_keeper_isolation () =
  with_test_state_fx (fun ~sw ~fx ~config ~state ->
    let person_keeper = "member-b-keeper" in
    Masc_test_rbac_fixture.create_person_keeper
      fx
      ~owner:fx.worker_user_id
      ~keeper_id:"keeper-member-b"
      ~engine_name:person_keeper;
    let install_keeper name =
      let meta =
        match
          Masc_test_deps.meta_of_json_fixture
            (`Assoc
               [ "name", `String name
               ; "trace_id", `String ("trace-" ^ name)
               ; "activation_mode", `String "manual"
               ])
        with
        | Ok meta -> meta
        | Error detail -> Alcotest.fail detail
      in
      match Keeper_meta_store.replace_snapshot config meta with
      | Ok () -> ()
      | Error e -> Alcotest.fail e
    in
    install_keeper person_keeper;
    install_keeper "priority-route";
    (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Keeper_owner_registry.install_error_to_string e));
    let operation_id raw =
      match Keeper_chat_operation.Operation_id.of_string raw with
      | Ok id -> id
      | Error e -> Alcotest.fail e
    in
    let submit ~keeper_name actor raw =
      let source =
        `Assoc
          [ "schema", `String "masc.keeper_chat_operation.source.v5"
          ; "submitted_by", `String actor
          ; "thread_id", `String ("keeper:" ^ keeper_name)
          ; ( "continuation_channel"
            , `Assoc [ "kind", `String "dashboard"; "thread_id", `String ("keeper:" ^ keeper_name) ] )
          ; "surface", `Assoc [ "kind", `String "dashboard" ]
          ; "channel", `String ""
          ; "channel_user_id", `String ""
          ; "channel_user_name", `String ""
          ; "channel_workspace_id", `String ""
          ; "conversation_id", `Null
          ; "external_message_id", `Null
          ; "workspace_id", `Null
          ; "extra_mentions", `List []
          ; "sender_keeper", `Null
          ; "user_row_origin", `String "needs_append"
          ; "person_caller", `Null
          ; "dashboard_sender", `Null
          ]
      in
      let input =
        Keeper_chat_operation_payload.input_to_json
          ~message:raw
          ~user_blocks:[]
          ~turn_instructions:None
          ~surface_context:None
          ~attachments:[]
      in
      match
        Keeper_owner_registry.submit_operation
          ~base_path:config.base_path
          ~keeper_name
          ~operation_id:(operation_id raw)
          ~source
          ~input
      with
      | Ok _ -> ()
      | Error e -> Alcotest.fail (Keeper_owner_registry.command_error_to_string e)
    in
    let admin_actor = Masc_test_rbac_fixture.admin_actor fx in
    let worker_actor = Masc_test_rbac_fixture.worker_actor fx in
    submit ~keeper_name:person_keeper worker_actor "member-first";
    submit ~keeper_name:person_keeper admin_actor "admin-submitted";
    submit ~keeper_name:person_keeper worker_actor "member-second";
    submit ~keeper_name:"priority-route" admin_actor "op-first";
    submit ~keeper_name:"priority-route" admin_actor "op-second";
    let person_owner =
      match Keeper_owner_registry.get ~base_path:config.base_path ~keeper_name:person_keeper with
      | Ok owner -> owner
      | Error e -> Alcotest.fail (Keeper_owner_registry.lookup_error_to_string e)
    in
    let op_owner =
      match Keeper_owner_registry.get ~base_path:config.base_path ~keeper_name:"priority-route" with
      | Ok owner -> owner
      | Error e -> Alcotest.fail (Keeper_owner_registry.lookup_error_to_string e)
    in
    let order owner =
      match Keeper_owner.list_queued_operations owner ~after_sequence:None ~limit:10 with
      | Ok rows ->
        List.map
          (fun (row : Keeper_chat_operation.t) ->
            Keeper_chat_operation.Operation_id.to_string row.operation_id)
          rows
      | Error e -> Alcotest.fail (Keeper_owner_error.error_to_string e)
    in
    let response_body response =
      let len = String.length response in
      let rec find i =
        if i + 4 > len
        then Alcotest.failf "malformed HTTP response: %S" response
        else if String.sub response i 4 = "\r\n\r\n"
        then String.sub response (i + 4) (len - i - 4)
        else find (i + 1)
      in
      find 0
    in
    let saved_state = Server_auth.For_testing.snapshot_server_state () in
    Fun.protect
      ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved_state)
      (fun () ->
        Server_auth.For_testing.restore_server_state (Some state);
        let router =
          Http_server_eio.Router.create ()
          |> Server_route.post
               (Server_route.Token_permission Masc_domain.CanAdmin)
               "/api/v1/keepers/turn/run-next"
               (fun st actor req reqd ->
                 Server_routes_http_keeper_control.handle_keeper_run_next st ~actor req reqd)
        in
        let dispatch_route ~auth_headers body =
          let all_headers =
            ("Host", "localhost:8935")
            :: ("Content-Type", "application/json")
            :: ("Content-Length", string_of_int (String.length body))
            :: auth_headers
          in
          let header_block =
            String.concat "\r\n" (List.map (fun (k, v) -> Printf.sprintf "%s: %s" k v) all_headers)
          in
          let raw_request =
            Printf.sprintf "POST /api/v1/keepers/turn/run-next HTTP/1.1\r\n%s\r\n\r\n%s" header_block body
          in
          request_response ~handle:(Http_server_eio.Router.dispatch router) ~request:raw_request
        in
        let admin_http =
          Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
        in
        let req_json ~name ~request_id =
          Yojson.Safe.to_string (`Assoc [ "name", `String name; "request_id", `String request_id ])
        in
        (* Admin targeting Member B's Person Keeper gets uniform 403 for existing
           (even when submitted_by = admin) and absent request_id, and for
           whitespace-padded keeper names and unregistered keepers. *)
        let r_existing_admin_sub =
          dispatch_route ~auth_headers:admin_http
            (req_json ~name:person_keeper ~request_id:"admin-submitted")
        in
        let r_existing_member_sub =
          dispatch_route ~auth_headers:admin_http
            (req_json ~name:person_keeper ~request_id:"member-first")
        in
        let r_absent =
          dispatch_route ~auth_headers:admin_http
            (req_json ~name:person_keeper ~request_id:"missing-operation")
        in
        let r_padded =
          dispatch_route ~auth_headers:admin_http
            (req_json ~name:("  " ^ person_keeper ^ "  ") ~request_id:"admin-submitted")
        in
        let r_unregistered =
          dispatch_route ~auth_headers:admin_http
            (req_json ~name:"no-such-keeper" ~request_id:"missing-operation")
        in
        List.iter
          (fun (label, resp) ->
            Alcotest.(check bool) (label ^ " returns 403") true
              (String_util.contains_substring resp "403 Forbidden");
            Alcotest.(check string) (label ^ " matches uniform D4 refusal body")
              (response_body r_existing_admin_sub)
              (response_body resp))
          [ "existing admin-submitted", r_existing_admin_sub
          ; "existing member-submitted", r_existing_member_sub
          ; "absent request_id", r_absent
          ; "padded keeper name", r_padded
          ; "unregistered keeper", r_unregistered
          ];
        Alcotest.(check (list string))
          "Admin D4 denials do not mutate Person Keeper queue order"
          [ "member-first"; "admin-submitted"; "member-second" ]
          (order person_owner);
        (* Closed JSON field check rejects unknown, duplicate, and blank-name bodies. *)
        List.iter
          (fun (label, body) ->
            let resp = dispatch_route ~auth_headers:admin_http body in
            Alcotest.(check bool) (label ^ " returns 400") true
              (String_util.contains_substring resp "400 Bad Request"))
          [ "unknown field", {|{"name":"priority-route","request_id":"op-second","extra":1}|}
          ; "duplicate name", {|{"name":"priority-route","name":"member-b-keeper","request_id":"op-second"}|}
          ; "blank name", {|{"name":"   ","request_id":"op-second"}|}
          ];
        (* Authorized Operator (Admin on Operator Keeper, even with padded name) succeeds. *)
        let r_op =
          dispatch_route ~auth_headers:admin_http
            (req_json ~name:"  priority-route  " ~request_id:"op-second")
        in
        Alcotest.(check bool) "Admin prioritizes own queued op on Operator Keeper 200" true
          (String_util.contains_substring r_op "200 OK");
        let op_json = Yojson.Safe.from_string (response_body r_op) in
        Alcotest.(check string) "response echoes trimmed keeper_name" "priority-route"
          Yojson.Safe.Util.(op_json |> member "keeper_name" |> to_string);
        Alcotest.(check (list string)) "Operator Keeper queue updated"
          [ "op-second"; "op-first" ]
          (order op_owner);
        (* Authorized Person Keeper owner passes with_keeper_access Private_mutate cleanly. *)
        with_session_caller fx fx.worker_session (fun () ->
          let r_owner =
            post_response
              ~handle:(Server_routes_http_keeper_control.handle_keeper_run_next state ~actor:worker_actor)
              (req_json ~name:(" " ^ person_keeper ^ " ") ~request_id:"member-second")
          in
          Alcotest.(check bool) "Person Keeper owner prioritizes own queued op 200" true
            (String_util.contains_substring r_owner "200 OK");
          let owner_json = Yojson.Safe.from_string (response_body r_owner) in
          Alcotest.(check string) "owner response echoes trimmed keeper_name" person_keeper
            Yojson.Safe.Util.(owner_json |> member "keeper_name" |> to_string);
          Alcotest.(check (list string)) "Person Keeper queue updated by owner"
            [ "member-second"; "member-first"; "admin-submitted" ]
            (order person_owner))))
;;

let test_preview_does_not_invalidate_dashboard_turn_slots () =
  let has_turns_topic input =
    Server_dashboard_observation_broadcast.observations input
    |> List.exists (fun observation ->
      observation.Sse_event.Types.topic = `Keeper_turns)
  in
  let keeper = "fixture-keeper" in
  Alcotest.(check bool) "preview writes do not reload the Dashboard's owner slots"
    false (has_turns_topic (Keeper { keeper; change = Turn_preview }));
  Alcotest.(check bool) "owner slot changes still reload the Dashboard"
    true (has_turns_topic (Keeper { keeper; change = Turn }))
;;

let () =
  Alcotest.run "keeper_turns_route"
    [ ( "keeper-turns-route"
      , [ Alcotest.test_case "invalid or conflicting interrupt identity" `Quick test_interrupt_rejects_invalid_or_conflicting_identity
        ; Alcotest.test_case "run-next ownership, idempotency, and started boundary" `Quick test_run_next_ownership_and_started_boundary
        ; Alcotest.test_case "run-next enforces D4 Person Keeper isolation and closed fields" `Quick test_run_next_enforces_d4_person_keeper_isolation
        ; Alcotest.test_case "overlapping reads share one fresh waiting scan" `Quick
            test_overlapping_reads_share_one_fresh_waiting_scan
        ; Alcotest.test_case "preview writes preserve the Dashboard owner-slot subscription"
            `Quick test_preview_does_not_invalidate_dashboard_turn_slots
        ] )
    ]
;;
