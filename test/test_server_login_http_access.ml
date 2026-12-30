open Authz_types
open Test_server_login_http_fixture

module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

(* Record a held visit through the capture scope. A different
   producer using the same counter name may not supply arbitrary columns or
   label values to the full health response. *)
let memory_usage_check () =
  let module Store = Masc.Otel_metric_store in
  let visits = Keeper_metrics.(to_string MemoryModelVisits) in
  let tokens = Keeper_metrics.(to_string MemoryModelTokens) in
  let refusals = Keeper_metrics.(to_string MemoryModelHttpRefusals) in
  let base = [ "lane", "librarian_memory"; "operation", "read_range" ] in
  let held =
    base @ [ "transport", "cli"; "outcome", "held"; "coverage", "not_dispatched" ]
  in
  let spent =
    base @ [ "transport", "http"; "outcome", "output_limit"; "field", "output" ]
  in
  let breakdown status = base @ [ "coverage", "unreported"; "status_group", status ] in
  let limited = breakdown "429" in
  let initial = Store.metric_value_or_zero refusals ~labels:limited () in
  let held_before = Store.metric_value_or_zero visits ~labels:held () in
  let previous = Store.metric_value_or_zero tokens ~labels:spent () in
  Masc.Memory_lane_usage.observe Read_range (fun () ->
    Masc.Exact_lane_slot_capture.cli_not_run
      (Masc.Keeper_lane_cli_oneshot.Held { runtime_id = "private-slot"; until = 40. }));
  Store.inc_counter tokens ~labels:spent ~delta:17. ();
  Store.inc_counter visits ~labels:(held @ [ "owner", "private-owner" ]) ();
  Store.inc_counter refusals ~labels:limited ();
  Store.inc_counter refusals ~labels:(breakdown "private-code") ();
  Store.inc_counter refusals ~labels:(base @ [ "coverage", "not_dispatched"; "status_group", "429" ]) ();
  Store.inc_counter refusals ~labels:(limited @ [ "account", "private-account" ]) ();
  Store.inc_counter refusals ~labels:held ();
  Store.inc_counter tokens
    ~labels:(base @ [ "transport", "http"; "outcome", "private-outcome"; "field", "output" ]) ();
  fun reply ->
    let usage =
      match member "memory_model_usage" reply with
      | Some section -> section
      | None -> Alcotest.fail "full health has no memory model usage"
    in
    let check_series key labels expected =
      let module Json = Yojson.Safe.Util in
      let rows = usage |> Json.member key |> Json.to_list in
      let matches row =
        List.for_all (fun (name, label) -> Json.member name row = `String label) labels
      in
      let counts =
        List.filter_map
          (fun row -> if matches row then Some (Json.to_number (Json.member "count" row)) else None)
          rows
      in
      Alcotest.(check (list (float 0.))) ("the admin reads the process " ^ key) [ expected ] counts;
      List.iter (fun row ->
        let names = List.map fst (Json.to_assoc row) in
        Alcotest.(check (list string)) "only the declared dimensions of this counter"
          (List.sort String.compare ("count" :: List.map fst labels))
          (List.sort String.compare names);
        Alcotest.(check bool) "a foreign label value stays outside the projection" false
          (Json.member "outcome" row = `String "private-outcome");
        if key = "http_refusals" then (
          Alcotest.(check bool) "a refusal needs a dispatched request" true
            (List.mem (Json.member "coverage" row) [ `String "reported"; `String "unreported" ]);
          Alcotest.(check bool) "invalid status groups stay private" true
            (List.mem (Json.member "status_group" row) [ `String "429"; `String "other" ])))
        rows
    in
    check_series "visits" held (held_before +. 1.);
    check_series "tokens" spent (previous +. 17.);
    check_series "http_refusals" limited (initial +. 1.)
;;

let dashboard_bridge_rbac_and_sse_matrix () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      with_unified_router ~t ~sw (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:401).status;
      let admin_csrf = csrf_of t admin in
      let (_ : string) =
        registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":402}|})
      in
      let a_member = fresh_browser () in
      Alcotest.(check int) "Worker joins" 200 (sign_in t a_member ~user_id:402).status;
      let member_csrf = csrf_of t a_member in
      let pat_reply =
        send
          admin
          router
          ~meth:"POST"
          ~path:"/api/v1/auth/pats"
          ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
          ~body:
            {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state"]},"expires_at_ms":null}|}
      in
      Alcotest.(check int) ("issue read-only PAT: " ^ pat_reply.body) 200 pat_reply.status;
      let read_pat =
        match member "token" pat_reply with
        | Some (`String tok) -> tok
        | _ -> Alcotest.failf "no PAT token in %S" pat_reply.body
      in
      let pat_headers = [ "Authorization", "Bearer " ^ read_pat ] in
      (* Workspace_read route (/api/v1/status):
         Anonymous -> 401; Worker/Admin/Read-PAT -> passes Auth_gate and hits 503 engine_starting. *)
      Alcotest.(check int)
        "anonymous GET /api/v1/status is 401"
        401
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/status").status;
      let booting = send a_member router ~meth:"GET" ~path:"/api/v1/status" in
      Alcotest.(check int)
        "Worker GET /api/v1/status passes auth (503 engine_starting)"
        503
        booting.status;
      Alcotest.(check (option string))
        "the 503 carries the typed server_booting code"
        (Some "server_booting")
        (match member "code" booting with
         | Some (`String code) -> Some code
         | _ -> None);
      Alcotest.(check bool)
        "the 503 names the boot step"
        true
        (match member "step" booting with
         | Some (`String (_ : string)) -> true
         | _ -> false);
      Alcotest.(check int)
        "Admin GET /api/v1/status passes auth (503 engine_starting)"
        503
        (send admin router ~meth:"GET" ~path:"/api/v1/status").status;
      Alcotest.(check int)
        "Read-state PAT GET /api/v1/status passes auth (503 engine_starting)"
        503
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/status" ~headers:pat_headers)
          .status;
      Alcotest.(check int)
        "cross-origin Admin GET /api/v1/status is 403"
        403
        (send
           admin
           router
           ~meth:"GET"
           ~path:"/api/v1/status"
           ~headers:(changing ~origin:(Some "https://evil.example") ()))
          .status;
      (* Admin_only read route (/api/v1/config/schema):
         Anonymous -> 401; Worker -> 403; Admin PAT -> 403; Admin session -> 503 engine_starting. *)
      Alcotest.(check int)
        "anonymous GET /api/v1/config/schema is 401"
        401
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/config/schema").status;
      Alcotest.(check int)
        "Worker GET /api/v1/config/schema is 403"
        403
        (send a_member router ~meth:"GET" ~path:"/api/v1/config/schema").status;
      Alcotest.(check int)
        "Admin PAT GET /api/v1/config/schema is 403 (PATs never get CanAdmin)"
        403
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/config/schema" ~headers:pat_headers)
          .status;
      Alcotest.(check int)
        "Admin session GET /api/v1/config/schema passes RBAC (503 engine_starting)"
        503
        (send admin router ~meth:"GET" ~path:"/api/v1/config/schema").status;
      (* Admin_only mutation route (POST /api/v1/config/patch):
         Worker -> 403; Admin no CSRF -> 403; Admin cross-origin -> 403; Admin + CSRF -> 503. *)
      Alcotest.(check int)
        "Worker POST /api/v1/config/patch is 403"
        403
        (send
           a_member
           router
           ~meth:"POST"
           ~path:"/api/v1/config/patch"
           ~headers:(changing ~csrf:member_csrf ()))
          .status;
      Alcotest.(check int)
        "Admin POST /api/v1/config/patch without CSRF is 403"
        403
        (send admin router ~meth:"POST" ~path:"/api/v1/config/patch" ~headers:(changing ())).status;
      Alcotest.(check int)
        "Admin POST /api/v1/config/patch cross-origin is 403"
        403
        (send
           admin
           router
           ~meth:"POST"
           ~path:"/api/v1/config/patch"
           ~headers:(changing ~origin:(Some "https://evil.example") ~csrf:admin_csrf ()))
          .status;
      Alcotest.(check int)
        "Admin POST /api/v1/config/patch with CSRF passes RBAC (503 engine_starting)"
        503
        (send
           admin
           router
           ~meth:"POST"
           ~path:"/api/v1/config/patch"
           ~headers:(changing ~csrf:admin_csrf ()))
          .status;
      (* Browser_observer_sse (GET /api/v1/auth/events):
         Anonymous -> 401; Query token even with valid cookie -> 401 with Several_credentials
         error (the cookie and the query token are two credentials);
         PAT -> 403; Service credential -> 403; Cross-origin -> 403;
         Malformed Last-Event-ID with valid cookie -> 400 (proves auth passed!). *)
      Alcotest.(check int)
        "anonymous GET /api/v1/auth/events is 401"
        401
        (send (fresh_browser ()) router ~meth:"GET" ~path:Server_account_dashboard_bridge.observer_events_path)
          .status;
      let expected_several_credentials_error =
        Some (`String (Masc.Auth_gate.reason_to_string Masc.Auth_gate.Several_credentials))
      in
      let query_token_reply =
        send
          admin
          router
          ~meth:"GET"
          ~path:(Server_account_dashboard_bridge.observer_events_path ^ "?token=secret-must-reject")
      in
      Alcotest.(check int)
        "query-string ?token= on /api/v1/auth/events is 401 even with valid Admin cookie"
        401
        query_token_reply.status;
      Alcotest.(check bool)
        "query-string ?token= error body names Several_credentials reason"
        true
        (Option.equal
           Yojson.Safe.equal
           expected_several_credentials_error
           (member "error" query_token_reply));
      let query_access_token_reply =
        send
          admin
          router
          ~meth:"GET"
          ~path:(Server_account_dashboard_bridge.observer_events_path ^ "?access_token=secret-must-reject")
      in
      Alcotest.(check int)
        "query-string ?access_token= on /api/v1/auth/events is 401 even with valid Admin cookie"
        401
        query_access_token_reply.status;
      Alcotest.(check bool)
        "query-string ?access_token= error body names Several_credentials reason"
        true
        (Option.equal
           Yojson.Safe.equal
           expected_several_credentials_error
           (member "error" query_access_token_reply));
      Alcotest.(check int)
        "PAT bearer on /api/v1/auth/events is 403 (browser session cookie required)"
        403
        (send
           (fresh_browser ())
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:pat_headers)
          .status;
      let svc_token =
        match
          Authz_service_credential.issue
            t.routes.R.zone
            ~service_id:(get_ok (Service_id.of_string "svc-dashboard-reader"))
            ~draw:(fun () -> "cred-svc-dashboard-1")
        with
        | Ok tok -> Authz_credential_token.Service_credential.to_string tok
        | Error err -> Alcotest.fail (Authz_write.error_to_string err)
      in
      let svc_headers = [ "Authorization", "Bearer " ^ svc_token ] in
      Alcotest.(check int)
        "service credential on /api/v1/auth/events is 403 (browser session cookie required)"
        403
        (send
           (fresh_browser ())
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:svc_headers)
          .status;
      Alcotest.(check int)
        "service credential on Admin_only /api/v1/config/schema is 403"
        403
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/config/schema" ~headers:svc_headers)
          .status;
      Alcotest.(check int)
        "service credential on Workspace_read /api/v1/status passes auth (503 engine_starting)"
        503
        (send (fresh_browser ()) router ~meth:"GET" ~path:"/api/v1/status" ~headers:svc_headers)
          .status;
      Alcotest.(check int)
        "cross-origin GET /api/v1/auth/events is 403"
        403
        (send
           admin
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:(changing ~origin:(Some "https://evil.example") ()))
          .status;
      (* A startup refusal carries the boot step before an observer can bind
         to the live engine's instance. *)
      List.iter
        (fun (label, browser) ->
          let reply =
            send
              browser
              router
              ~meth:"GET"
              ~path:Server_account_dashboard_bridge.observer_events_path
          in
          Alcotest.(check int) (label ^ " GET /api/v1/auth/events while engine_state=None is 503") 503 reply.status;
          let string_field name =
            match member name reply with
            | Some (`String value) -> Some value
            | _ -> None
          in
          Alcotest.(check (option string))
            (label ^ " observer startup refusal code")
            (Some "server_booting")
            (string_field "code");
          Alcotest.(check (option string))
            (label ^ " observer startup step")
            (Some (Masc.Startup_progress.step_to_string (Masc.Startup_progress.current_step ())))
            (string_field "step"))
        [ "Worker", a_member; "Admin", admin ];
      (* Admin_only RBAC tightening: logs and the operator digest
         are strictly Admin_only (Worker, PAT, and service credentials all receive 403). *)
      List.iter
        (fun path ->
          Alcotest.(check int)
            ("Worker GET " ^ path ^ " is 403")
            403
            (send a_member router ~meth:"GET" ~path).status;
          Alcotest.(check int)
            ("PAT GET " ^ path ^ " is 403")
            403
            (send (fresh_browser ()) router ~meth:"GET" ~path ~headers:pat_headers).status;
          Alcotest.(check int)
            ("service credential GET " ^ path ^ " is 403")
            403
            (send (fresh_browser ()) router ~meth:"GET" ~path ~headers:svc_headers).status;
          Alcotest.(check int)
            ("Admin GET " ^ path ^ " passes RBAC (503 engine_starting)")
            503
            (send admin router ~meth:"GET" ~path).status)
        [ "/api/v1/dashboard/logs"
        ; "/api/v1/operator/digest"
        ];
      (* Commit a Keeper owned by a_member to test ownership-scoped memory diff,
         sandbox telemetry, board_reader, and SSE event visibility filtering. *)
      let member_uid = user_of t a_member in
      (match
         Z.commit
           t.routes.R.zone
           { Z.author = Authz_records.Author.Authenticated (Principal.Human member_uid)
           ; kind = Authz_record.Kind.Keeper
           ; body =
               get_ok
                 (Authz_keeper_event.to_body
                    (Authz_keeper_event.Made
                       { keeper_id = get_ok (Keeper_id.of_string "keeper-1")
                       ; user_id = member_uid
                       ; engine_name = get_ok (Engine_name.of_string "member-owned-keeper")
                       ; policy_id = get_ok (Policy_id.of_string "policy-1")
                       ; turn_scope = Authorization_scope.all
                       }))
           }
       with
       | Ok (_ : Z.committed) -> ()
       | Error err -> Alcotest.failf "keeper commit failed: %s" (Z.error_detail err));
      (* A Keeper's memory diff opens only to its owner: an Admin who does not own
         it is refused too. Publish a live engine state for these checks, so that a
         request reaches the Keeper judge rather than 503 engine_starting. *)
      let previous_fs = Fs_compat.get_fs_opt () in
      let previous_state = Server_auth.For_testing.snapshot_server_state () in
      let previous_startup = Masc.Server_startup_state.snapshot () in
      Fun.protect
        ~finally:(fun () ->
          Server_auth.For_testing.restore_server_state previous_state;
          Masc.Server_startup_state.For_testing.restore previous_startup;
          match previous_fs with
          | Some fs -> Fs_compat.set_fs fs
          | None -> Fs_compat.clear_fs ())
        (fun () ->
          Fs_compat.set_fs (Eio.Stdenv.fs t.env);
          let clock = Eio.Stdenv.clock t.env in
          let mono_clock = Eio.Stdenv.mono_clock t.env in
          let net = Eio.Stdenv.net t.env in
          let proc_mgr = Eio.Stdenv.process_mgr t.env in
          let fs = Eio.Stdenv.fs t.env in
          Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
            let live_state =
              Masc.Mcp_server_eio.create_state_eio
                ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~base_path:t.base
            in
            ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config live_state) ~agent_name:None);
            Server_auth.publish_server_state live_state;
            Masc.Server_startup_state.For_testing.restore
              { previous_startup with
                state_ready = true
              };
            let memory_diff browser keeper =
              let query =
                Printf.sprintf {|{ keeperMemoryDiff(keeper: %S) { __typename } }|} keeper
              in
              let reply =
                send browser router ~meth:"GET"
                  ~path:("/graphql?query=" ^ Uri.pct_encode ~component:`Query_value query)
              in
              Alcotest.(check int) ("the graph answers: " ^ reply.body) 200 reply.status;
              let open Yojson.Safe.Util in
              let answer = Yojson.Safe.from_string reply.body in
              match answer |> member "errors" with
              | `Null ->
                answer
                |> member "data"
                |> member "keeperMemoryDiff"
                |> member "__typename"
                |> to_string
              | errors ->
                errors |> index 0 |> member "extensions" |> member "code" |> to_string
            in
            List.iter
              (fun (label, browser, keeper, expected) ->
                 Alcotest.(check string) label expected (memory_diff browser keeper))
              [ "Worker reading an unowned Keeper", a_member, "other-keeper", "FORBIDDEN"
              ; "Admin reading a Worker's Keeper", admin, "member-owned-keeper", "FORBIDDEN"
              ; ( "Worker reading their own Keeper"
                , a_member
                , "member-owned-keeper"
                , "KeeperMemoryDiff" )
              ];
            (* The Keeper a chat-operations path names is the Keeper judged,
               whatever the shape of the path. A blank or escaped-blank first
               segment once left the judge with no Keeper, so the caller's role
               alone decided and a non-owner Admin read and changed another
               member's queued operations. *)
            let chat_reads =
              [ "/chat/operations"
              ; "/chat/operations/op-1"
              ; "/chat/direct-requests"
              ; "/chat/events"
              ]
            in
            let chat_mutations =
              List.map
                (fun action -> "/chat/operations/op-1/" ^ action)
                [ "edit"; "move-to-end"; "cancel"; "retry-preparation" ]
            in
            let refused_for_keeper label (reply : reply) =
              Alcotest.(check int) (label ^ " is 403") 403 reply.status;
              Alcotest.(check bool)
                (label ^ " is refused by the Keeper judge")
                true
                (contains ~sub:"caller is not authorized for this Keeper" reply.body)
            in
            List.iter
              (fun (caller, csrf, who, keeper) ->
                 List.iter
                   (fun lead ->
                      let path_of suffix = "/api/v1/keepers/" ^ lead ^ keeper ^ suffix in
                      List.iter
                        (fun suffix ->
                           let path = path_of suffix in
                           refused_for_keeper
                             (who ^ " GET " ^ path)
                             (send caller router ~meth:"GET" ~path))
                        chat_reads;
                      List.iter
                        (fun suffix ->
                           let path = path_of suffix in
                           refused_for_keeper
                             (who ^ " POST " ^ path)
                             (send
                                caller
                                router
                                ~meth:"POST"
                                ~path
                                ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
                                ~body:"{}"))
                        chat_mutations)
                   [ ""; "/"; "%20/"; "%0A/" ])
              [ admin, admin_csrf, "non-owner Admin", "member-owned-keeper"
              ; a_member, member_csrf, "non-owner Worker", "other-keeper"
              ]));
      (* Direct unit checks: authorize, board_reader, observer_event_visible_to,
         strip_single_user_auth_headers, and live revocation on principal disable. *)
      let trusted =
        match Z.read t.routes.R.zone with
        | Ok trusted -> trusted
        | Error uncertain -> Alcotest.fail (Z.uncertain_detail uncertain)
      in
      let sse_req_of browser =
        { Masc.Auth_gate.credentials =
            { Authz_credential_presentation.authorization = []
            ; internal_token = []
            ; session_cookies = [ List.assoc Q.session_cookie browser.cookies ]
            ; query_credential = false
            }
        ; method_ = Q.Safe
        ; origin = Q.No_origin
        ; csrf = None
        }
      in
      let admin_auth =
        match
          Server_account_dashboard_bridge.authorize
            trusted
            ~now_ms:start_ms
            Server_account_dashboard_bridge.Browser_observer_sse
            (sse_req_of admin)
        with
        | Error answer -> Alcotest.failf "Admin browser EventSource refused: %s" answer.R.body
        | Ok auth -> auth
      in
      let member_auth =
        match
          Server_account_dashboard_bridge.authorize
            trusted
            ~now_ms:start_ms
            Server_account_dashboard_bridge.Browser_observer_sse
            (sse_req_of a_member)
        with
        | Error answer -> Alcotest.failf "Worker browser EventSource refused: %s" answer.R.body
        | Ok auth -> auth
      in
      (match
         Masc.Keeper_access.board_reader
           ~state:admin_auth.Server_account_dashboard_bridge.state
           admin_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id; owned_keeper_ids } ->
         Alcotest.(check string)
           "board reader actor matches Admin user_id"
           (User_id.to_string (user_of t admin))
           actor_id;
         Alcotest.(check (list string)) "Admin owns no keepers" [] owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "multi-account Admin must never get Operator board access");
      (match
         Masc.Keeper_access.board_reader
           ~state:member_auth.Server_account_dashboard_bridge.state
           member_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id; owned_keeper_ids } ->
         Alcotest.(check string) "Worker board actor matches" (User_id.to_string member_uid) actor_id;
         Alcotest.(check (list string))
           "Worker owns member-owned-keeper"
           [ "member-owned-keeper" ]
           owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "multi-account Worker must get Workspace_member board access");
      (* Per-principal SSE visibility filtering (P1-2) *)
      let keeper_about name =
        match Engine_name.of_string name with
        | Ok engine_name -> Masc.Sse.About.Keeper engine_name
        | Error err -> Alcotest.fail (Authz_id.error_to_string err)
      in
      let check_sse label ~about ~admin_sees ~worker_sees payload =
        Alcotest.(check bool)
          (label ^ " (Admin)")
          admin_sees
          (Server_account_dashboard_bridge.observer_event_visible_to
             ~state:admin_auth.Server_account_dashboard_bridge.state
             admin_auth.Server_account_dashboard_bridge.caller
             ~about
             payload);
        Alcotest.(check bool)
          (label ^ " (Worker owner)")
          worker_sees
          (Server_account_dashboard_bridge.observer_event_visible_to
             ~state:member_auth.Server_account_dashboard_bridge.state
             member_auth.Server_account_dashboard_bridge.caller
             ~about
             payload)
      in
      check_sse
        "private keeper_chat_operation_event"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "keeper_chat_operation_event"
           ; "name", `String "member-owned-keeper"
           ]);
      check_sse
        "private keeper_chat_appended"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc [ "type", `String "keeper_chat_appended"; "name", `String "member-owned-keeper" ]);
      check_sse
        "private keeper_turn_preview_changed"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "keeper_turn_preview_changed"
           ; "name", `String "member-owned-keeper"
           ; "observation", `Assoc
               [ "owner_key", `String "observation-key"
               ; "preview", `Assoc [ "text_tail", `String "private preview" ]
               ]
           ]);
      check_sse
        "a person's Keeper turn progress is owner-only"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String Server_preview_keeper_turn_progress.changed_event
           ; "name", `String "member-owned-keeper"
           ; "activity", `String "streaming"
           ; "text_tail", `String "private answer"
           ]);
      check_sse
        "operator_snapshot is Admin-only"
        ~about:Masc.Sse.About.Operators
        ~admin_sees:true
        ~worker_sees:false
        (`Assoc [ "type", `String "operator_snapshot" ]);
      check_sse
        "lane_addons operator visibility"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:false
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "lane_addons"
           ; "visibility", `Assoc [ "kind", `String "operator" ]
           ]);
      check_sse
        "lane_addons shared visibility"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:true
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "lane_addons"
           ; "visibility", `Assoc [ "kind", `String "shared" ]
           ]);
      check_sse
        "patchbay dataset reaches every reader"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:true
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "patchbay"
           ; "ts_unix", `Float 1_700_000_200.0
           ]);
      check_sse
        "shared tui_v2_dataset_changed"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:true
        ~worker_sees:true
        (`Assoc [ "type", `String "tui_v2_dataset_changed"; "dataset", `String "wiki" ]);
      check_sse
        "approval:pending reaches the Keeper's readers"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "approval:pending"
           ; "keeper_name", `String "member-owned-keeper"
           ; "input", `Assoc [ "secret", `String "hidden" ]
           ]);
      check_sse
        "keeper_tool_call is owner-only"
        ~about:(keeper_about "member-owned-keeper")
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "keeper_tool_call"
           ; "keeper_name", `String "member-owned-keeper"
           ]);
      (* RFC keeper-events-reach-their-readers §6-2: the owner now reads the
         Keeper's state events and agent_core events the name lists left out. *)
      List.iter
        (fun (label, payload) ->
          check_sse label ~about:(keeper_about "member-owned-keeper") ~admin_sees:false
            ~worker_sees:true payload)
        [ ( "keeper_row_changed reaches the Keeper's readers"
          , `Assoc [ "type", `String "keeper_row_changed"; "name", `String "member-owned-keeper" ] )
        ; ( "a Keeper-scoped dataset change reaches the Keeper's readers"
          , `Assoc
              [ "type", `String "workspace_dataset_changed"
              ; "dataset", `String "keeper_metrics"
              ; "keeper", `String "member-owned-keeper"
              ] )
        ; ( "an agent_core event reaches the Keeper's readers"
          , `Assoc
              [ "type", `String "agent_core:tool_called"
              ; "agent_name", `String "member-owned-keeper"
              ] )
        ];
      (* D4 / #55931: lane_addons keeper visibility for a Person Keeper is Owner-only (Admin denied). *)
      check_sse
        "lane_addons Person keeper visibility is Owner-only"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:false
        ~worker_sees:true
        (`Assoc
           [ "type", `String "workspace_dataset_changed"
           ; "dataset", `String "lane_addons"
           ; "visibility", `Assoc [ "kind", `String "keeper"; "keeper", `String "member-owned-keeper" ]
           ]);
      (* Register an Operator Keeper and check dual-ownership (#55931 / D4) across memory,
         sandbox, board_reader, lane_addons, and private SSE events. *)
      let op_engine =
        match Engine_name.of_string "op-fleet-keeper" with
        | Ok name -> name
        | Error err -> Alcotest.fail (Authz_id.error_to_string err)
      in
      (match Authz_keeper.register_operator t.routes.R.zone ~author:Authz_records.Author.Local_operator op_engine with
       | Ok () -> ()
       | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
      let peers browser ?(headers = []) () =
        send browser router ~meth:"GET"
          ~path:Server_account_dashboard_bridge.direct_request_peers_path ~headers
      in
      Alcotest.(check int) "anonymous direct request peers are denied" 401
        (peers (fresh_browser ()) ()).status;
      Alcotest.(check int) "service credentials cannot discover private peers" 403
        (peers (fresh_browser ()) ~headers:svc_headers ()).status;
      let check_peers label expected reply =
        Alcotest.(check int) label 200 reply.status;
        Alcotest.(check (option string)) "private peers do not enter a browser cache"
          (Some "private, no-store") (List.assoc_opt "cache-control" reply.headers);
        Alcotest.(check bool) "peer response contains only the schema and private Keeper names"
          true (Yojson.Safe.from_string reply.body =
            `Assoc
              [ "schema", `String "masc.keeper_direct_request_peers.v1"
              ; "keepers", `List (List.map (fun name -> `String name) expected)
              ])
      in
      check_peers "owner lists only their Person Keeper" [ "member-owned-keeper" ]
        (peers a_member ());
      check_peers "Admin session lists only authorized Operator Keepers" [ "op-fleet-keeper" ]
        (peers admin ());
      check_peers "Admin PAT cannot list Operator Keepers" []
        (peers (fresh_browser ()) ~headers:pat_headers ());
      let trusted_with_op =
        match Z.read t.routes.R.zone with
        | Ok trusted -> trusted
        | Error uncertain -> Alcotest.fail (Z.uncertain_detail uncertain)
      in
      let state_with_op = (trusted_with_op :> Z.snapshot).Z.state in
      Alcotest.(check bool)
        "Admin can read Operator keeper memory"
        true
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Worker cannot read Operator keeper memory"
        false
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           member_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Admin DENIED Person keeper memory (D4)"
        false
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~keeper:"member-owned-keeper");
      Alcotest.(check bool)
        "Admin can read BOTH Operator and Person keeper sandbox (D4)"
        true
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper"
         && Server_account_dashboard_bridge.can_read_keeper_sandbox
              ~state:state_with_op
              admin_auth.Server_account_dashboard_bridge.caller
              ~keeper:"member-owned-keeper");
      Alcotest.(check bool)
        "Worker DENIED Operator keeper sandbox"
        false
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           member_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Operator keeper private SSE visible to Admin and hidden from Worker"
        true
        (Server_account_dashboard_bridge.observer_event_visible_to
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
           ~about:(keeper_about "op-fleet-keeper")
           (`Assoc [ "type", `String "keeper_chat_appended"; "name", `String "op-fleet-keeper" ])
         && not
              (Server_account_dashboard_bridge.observer_event_visible_to
                 ~state:state_with_op
                 member_auth.Server_account_dashboard_bridge.caller
                 ~about:(keeper_about "op-fleet-keeper")
                 (`Assoc [ "type", `String "keeper_chat_appended"; "name", `String "op-fleet-keeper" ])));
      (match
         Masc.Keeper_access.board_reader
           ~state:state_with_op
           admin_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id = _; owned_keeper_ids } ->
         Alcotest.(check (list string))
           "Admin Workspace_member includes Operator keepers and NEVER another person's keeper"
           [ "op-fleet-keeper" ]
           owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "Admin must remain Workspace_member");
      (* Security invariant: Admin PAT never grants Admin privileges (Operator Keeper memory,
         Operator/foreign-Person Keeper sandbox, Operator Keeper board membership, or operator SSE). *)
      let admin_pat_req =
        { Masc.Auth_gate.credentials =
            { Authz_credential_presentation.authorization = [ "Bearer " ^ read_pat ]
            ; internal_token = []
            ; session_cookies = []
            ; query_credential = false
            }
        ; method_ = Q.Safe
        ; origin = Q.No_origin
        ; csrf = None
        }
      in
      let admin_pat_auth =
        match
          Server_account_dashboard_bridge.authorize
            trusted_with_op
            ~now_ms:start_ms
            Server_account_dashboard_bridge.Workspace_read
            admin_pat_req
        with
        | Error answer -> Alcotest.failf "Admin PAT Workspace_read refused: %s" answer.R.body
        | Ok auth -> auth
      in
      Alcotest.(check bool)
        "Admin PAT DENIED Operator keeper memory"
        false
        (Server_account_dashboard_bridge.can_read_keeper_memory
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Admin PAT DENIED Operator keeper sandbox"
        false
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~keeper:"op-fleet-keeper");
      Alcotest.(check bool)
        "Admin PAT DENIED foreign Person keeper sandbox"
        false
        (Server_account_dashboard_bridge.can_read_keeper_sandbox
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~keeper:"member-owned-keeper");
      Alcotest.(check bool)
        "Admin PAT DENIED operator lane_addons SSE visibility"
        false
        (Server_account_dashboard_bridge.observer_event_visible_to
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
           ~about:Masc.Sse.About.Workspace
           (`Assoc
              [ "type", `String "workspace_dataset_changed"
              ; "dataset", `String "lane_addons"
              ; "visibility", `Assoc [ "kind", `String "operator" ]
              ]));
      (match
         Masc.Keeper_access.board_reader
           ~state:state_with_op
           admin_pat_auth.Server_account_dashboard_bridge.caller
       with
       | Masc_board_handlers.Board_access.Workspace_member { actor_id = _; owned_keeper_ids } ->
         Alcotest.(check (list string))
           "Admin PAT Workspace_member must NOT include Operator keepers"
           []
           owned_keeper_ids
       | Masc_board_handlers.Board_access.Anonymous
       | Masc_board_handlers.Board_access.Named _
       | Masc_board_handlers.Board_access.Operator ->
         Alcotest.fail "Admin PAT must remain Workspace_member");
      check_sse
        "unknown SSE event fails closed"
        ~about:Masc.Sse.About.Workspace
        ~admin_sees:false
        ~worker_sees:false
        (`Assoc [ "type", `String "future_unclassified_event" ]);
      (* P1 board SSE privacy: raw notifications/board payloads (especially post_kind = Direct
         with title + 200-byte content preview, and comments/votes lacking audience metadata)
         must NEVER pass verbatim; project_observer_event redacts them to opaque board_changed. *)
      let direct_board_payload =
        `Assoc
          [ "jsonrpc", `String "2.0"
          ; "method", `String "notifications/board"
          ; ( "params"
            , `Assoc
                [ "type", `String "post_created"
                ; "event_type", `String "post.created"
                ; "post_id", `String "direct-secret-post-99"
                ; "author", `String "alice-author"
                ; "title", `String "Secret Direct Title"
                ; "content", `String "Top-secret direct preview that must never leak"
                ; "post_kind", `String "direct"
                ] )
          ]
      in
      let comment_board_payload =
        `Assoc
          [ "jsonrpc", `String "2.0"
          ; "method", `String "notifications/board"
          ; ( "params"
            , `Assoc
                [ "type", `String "comment_added"
                ; "event_type", `String "comment.created"
                ; "post_id", `String "direct-secret-post-99"
                ; "comment_id", `String "comment-77"
                ; "author", `String "alice-author"
                ] )
          ]
      in
      let opaque_board_payload =
        `Assoc
          [ "jsonrpc", `String "2.0"
          ; "method", `String "notifications/board"
          ; ( "params"
            , `Assoc [ "type", `String "board_changed"; "event_type", `String "board.changed" ] )
          ]
      in
      check_sse "raw Direct notifications/board is blocked fail-closed" ~about:Masc.Sse.About.Workspace ~admin_sees:false ~worker_sees:false direct_board_payload;
      check_sse "raw comment_added notifications/board is blocked fail-closed" ~about:Masc.Sse.About.Workspace ~admin_sees:false ~worker_sees:false comment_board_payload;
      check_sse "already-opaque board_changed is visible" ~about:Masc.Sse.About.Workspace ~admin_sees:true ~worker_sees:true opaque_board_payload;
      List.iter
        (fun (label, (auth : Server_account_dashboard_bridge.authorized)) ->
          match
            Server_account_dashboard_bridge.project_observer_event
              ~state:auth.state
              auth.caller
              ~about:Masc.Sse.About.Workspace
              ~event_id:42
              ~frame:"raw-direct-frame-must-not-escape"
              ~payload:direct_board_payload
          with
          | None -> Alcotest.failf "%s: expected opaque board_changed invalidation frame" label
          | Some projected ->
            Alcotest.(check bool) (label ^ " preserves SSE event id") true (contains ~sub:"id: 42\n" projected);
            Alcotest.(check bool) (label ^ " emits opaque board_changed") true (contains ~sub:"board_changed" projected);
            Alcotest.(check bool) (label ^ " emits opaque board.changed") true (contains ~sub:"board.changed" projected);
            List.iter
              (fun secret ->
                Alcotest.(check bool)
                  (Printf.sprintf "%s does not leak %S" label secret)
                  false
                  (contains ~sub:secret projected))
              [ "Secret Direct Title"
              ; "Top-secret direct preview"
              ; "direct-secret-post-99"
              ; "alice-author"
              ; "\"direct\""
              ; "raw-direct-frame-must-not-escape"
              ])
        [ "Admin", admin_auth; "Worker", member_auth ];
      Alcotest.(check (option string))
        "project_observer_event drops unowned private keeper chat frame for Admin"
        None
        (Server_account_dashboard_bridge.project_observer_event
           ~state:admin_auth.state
           admin_auth.caller
           ~about:(keeper_about "member-owned-keeper")
           ~event_id:43
           ~frame:"id: 43\ndata: {}\n\n"
           ~payload:
             (`Assoc
                [ "type", `String "keeper_chat_operation_event"
                ; "name", `String "member-owned-keeper"
                ]));
      Alcotest.(check (option string))
        "project_observer_event forwards owned private keeper chat frame for owner Worker"
        (Some "id: 43\ndata: {}\n\n")
        (Server_account_dashboard_bridge.project_observer_event
           ~state:member_auth.state
           member_auth.caller
           ~about:(keeper_about "member-owned-keeper")
           ~event_id:43
           ~frame:"id: 43\ndata: {}\n\n"
           ~payload:
             (`Assoc
                [ "type", `String "keeper_chat_operation_event"
                ; "name", `String "member-owned-keeper"
                ]));
      (* A World notice is public even to someone whose oldest history may
         just have rolled off. Only a reader of the sole proposer can use
         the extension hint. Both paths judge rights at delivery time. *)
      let module Hub = Masc.Sse in
      let module Dataset = Masc.Workspace_dataset_event in
      let project (auth : Server_account_dashboard_bridge.authorized)
          ~event_id ~frame ~payload =
        match Server_account_dashboard_bridge.project_observer_event
          ~state:auth.state auth.caller ~about:Hub.About.Workspace ~event_id ~frame ~payload with
        | None -> Alcotest.fail "the World recheck is missing"
        | Some projected ->
          (match Hub.data_payload_of_frame projected with
           | Ok data -> Yojson.Safe.from_string data
           | Error _ -> Alcotest.fail "the World notice has no payload")
      in
      let receive send =
        let seen = ref None in
        let unsubscribe = Hub.subscribe_publication_inputs (fun event ->
          match event.Hub.ext_payload with
          | `Assoc fields when List.assoc_opt "dataset" fields = Some (`String "world_memory") ->
            seen := Some event
          | _ -> ())
        in
        Fun.protect ~finally:unsubscribe send;
        match !seen with
        | Some event -> event
        | None -> Alcotest.fail "no World event"
      in
      let cursor = Hub.current_id () in
      let live = receive (fun () -> Dataset.announce_world_additions ~keeper:"member-owned-keeper") in
      let public = live.ext_payload in
      let fields = Yojson.Safe.Util.to_assoc public in
      Alcotest.(check (list string)) "ordinary subscribers receive no Keeper, fact or hint"
        [ "dataset"; "ts_unix"; "type" ] (List.sort String.compare (List.map fst fields));
      let check_projection label ~event_id ~frame ~payload =
        let projected auth = project auth ~event_id ~frame ~payload in
        Alcotest.(check bool) (label ^ " owner can retain the last reading") true
          (Yojson.Safe.equal (`Assoc (("impact", `String "added_only") :: fields)) (projected member_auth));
        Alcotest.(check bool) (label ^ " other reader gets an ordinary recheck") true
          (Yojson.Safe.equal public (projected admin_auth))
      in
      check_projection "live" ~event_id:live.ext_event_id ~frame:live.ext_frame ~payload:public;
      let replay = Hub.replay_after_for_account_observer ~may_read:(Fun.const false) cursor in
      let replayed = List.find (fun (d : Hub.delivery) -> d.event_id = live.ext_event_id) replay.deliveries in
      check_projection "replay" ~event_id:replayed.event_id ~frame:replayed.frame ~payload:replayed.payload;
      let reset = receive (fun () -> Dataset.announce Dataset.World_memory) in
      Alcotest.(check bool) "a subsequent general recheck never inherits the extension"
        true (Yojson.Safe.equal reset.ext_payload (project member_auth ~event_id:reset.ext_event_id
          ~frame:reset.ext_frame ~payload:reset.ext_payload));
      let forged = `Assoc (("impact", `String "added_only") :: fields) in
      let event_id = reset.ext_event_id in
      Alcotest.(check bool) "the publisher cannot authorize an extension in its JSON"
        true (Yojson.Safe.equal public (project member_auth ~event_id
          ~frame:(Hub.format_event_yojson ~id:event_id forged) ~payload:forged));
      (* Single-user header/query sanitizer check (P1-3) *)
      let dirty_req =
        Httpun.Request.create
          ~headers:
            (Httpun.Headers.of_list
               [ "Authorization", "Bearer fixture-token"
               ; "Cookie", Q.session_cookie ^ "=abc"
               ; "X-Masc-Agent", "spoofed"
               ; "X-Masc-Internal-Token", "fixture-internal"
               ; "Accept-Encoding", "gzip"
               ])
          `GET
          "/api/v1/activity/events?light=true&me=spoof&agent=spoof&token=leak"
      in
      let clean_req = Server_account_dashboard_bridge.strip_single_user_auth_headers dirty_req in
      Alcotest.(check (option string))
        "Authorization stripped"
        None
        (Httpun.Headers.get clean_req.Httpun.Request.headers "authorization");
      Alcotest.(check (option string))
        "Cookie stripped"
        None
        (Httpun.Headers.get clean_req.Httpun.Request.headers "cookie");
      Alcotest.(check (option string))
        "X-Masc-Agent stripped"
        None
        (Httpun.Headers.get clean_req.Httpun.Request.headers "x-masc-agent");
      Alcotest.(check (option string))
        "Accept-Encoding preserved"
        (Some "gzip")
        (Httpun.Headers.get clean_req.Httpun.Request.headers "accept-encoding");
      Alcotest.(check string)
        "spoofed query params stripped, light=true kept"
        "/api/v1/activity/events?light=true"
        clean_req.Httpun.Request.target;
      (* The path is carried over as received. A rebuild through Uri decoded the
         escapes of unreserved characters, so a handler read a route the router
         had not matched. *)
      List.iter
        (fun path ->
          Alcotest.(check string)
            ("path kept as received: " ^ path)
            (path ^ "?light=true")
            (Server_account_dashboard_bridge.strip_single_user_auth_headers
               (Httpun.Request.create `GET (path ^ "?token=leak&light=true")))
              .Httpun.Request.target)
        [ "/api/v1/keepers/keeper-1/%63onfig"
        ; "/api/v1/keepers/keeper-1/c%6Fnfig"
        ; "/api/v1/keepers//keeper-1/chat/operations"
        ; "/api/v1/keepers/%20/keeper-1/chat/events"
        ; "/api/v1/keepers/%ed%95%9c/config"
        ];
      (* SSE session revocation check: disabling Worker immediately fails re-auth *)
      let disabled =
        send
          admin
          router
          ~meth:"POST"
          ~path:("/api/v1/auth/members/" ^ User_id.to_string member_uid ^ "/disable")
          ~headers:(changing ~csrf:admin_csrf ())
      in
      Alcotest.(check int) ("disable Worker: " ^ disabled.body) 200 disabled.status;
      let trusted_after =
        match Z.read t.routes.R.zone with
        | Ok trusted -> trusted
        | Error uncertain -> Alcotest.fail (Z.uncertain_detail uncertain)
      in
      match
        Server_account_dashboard_bridge.authorize
          trusted_after
          ~now_ms:start_ms
          Server_account_dashboard_bridge.Browser_observer_sse
          (sse_req_of a_member)
      with
      | Ok _ -> Alcotest.fail "disabled Worker SSE session must fail re-authorization"
      | Error answer ->
        Alcotest.(check bool)
          "disabled Worker SSE session rejected with 401/403"
          true
          (let code = R.status_code answer.R.status in
           code = 401 || code = 403))))
;;

let dashboard_bridge_live_engine_regressions () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:501).status;
      let admin_csrf = csrf_of t admin in
      (* P1-1: Cookie-authenticated Admin calling POST /api/v1/operator/action and
         /api/v1/operator/confirm WITHOUT X-Masc-Agent or Bearer must NOT fail with
         "operator request actor is required". *)
      List.iter
        (fun (path, body) ->
          let reply =
            send
              admin
              router
              ~meth:"POST"
              ~path
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body
          in
          Alcotest.(check bool)
            (path ^ " does not reject cookie-Admin for missing single-user actor header: " ^ reply.body)
            false
            (contains ~sub:"operator request actor is required" reply.body))
        [ "/api/v1/operator/action", {|{"action_type":"broadcast","payload":{"message":"hello"}}|}
        ; "/api/v1/operator/confirm", {|{"confirm_token":"nobody-was-given-this"}|}
        ];
      (* GET /api/v1/operator/digest binds the Auth_gate Admin principal, not a
         spoofed X-Masc-Agent or ?actor=, and never consults single-user Server_auth. *)
      let digest =
        send
          admin
          router
          ~meth:"GET"
          ~path:"/api/v1/operator/digest?actor=spoofed-actor"
          ~headers:[ "X-Masc-Agent", "spoofed-header-actor" ]
      in
      Alcotest.(check int) ("the operator digest answers: " ^ digest.body) 200 digest.status;
      Alcotest.(check bool)
        "the operator digest ignores a spoofed actor"
        false
        (contains ~sub:"spoofed" digest.body);
      (* Once engine_state is ready, GET /api/v1/auth/events passes the startup gate and reaches
         Last-Event-ID validation (malformed Last-Event-ID returns 400 rather than 503). *)
      Alcotest.(check int)
        "live engine GET /api/v1/auth/events passes startup gate (malformed Last-Event-ID yields 400)"
        400
        (send
           admin
           router
           ~meth:"GET"
           ~path:Server_account_dashboard_bridge.observer_events_path
           ~headers:[ "Last-Event-ID", "not-an-int" ])
          .status)))
;;

(* An Admin who types a capital letter gave a name, so the answer says which
   rule it breaks. A percent-encoded letter is that letter: the handler reads
   the Keeper the door judged. *)
let a_keeper_path_names_its_keeper_or_says_why_not () =
  with_installation (fun t ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      with_unified_router ~t ~sw ~state (fun router ->
      let admin = fresh_browser () in
      Alcotest.(check int)
        "Admin signs in"
        200
        (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:501).status;
      let csrf = csrf_of t admin in
      let post path =
        send
          admin
          router
          ~meth:"POST"
          ~path
          ~headers:(("Content-Type", "application/json") :: changing ~csrf ())
          ~body:{|{}|}
      in
      let refused = post "/api/v1/keepers/Foo/up" in
      Alcotest.(check (pair int (option string)))
        "the Admin is told which rule the name breaks"
        (400, Some (Masc.Keeper_config.invalid_name_error "Foo"))
        ( refused.status
        , match member "error" refused with
          | Some (`String reason) -> Some reason
          | Some _ | None -> None );
      (match
         Authz_keeper.register_operator
           t.routes.R.zone
           ~author:Authz_records.Author.Local_operator
           (get_ok (Engine_name.of_string "alice"))
       with
       | Ok () -> ()
       | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
      let config_answer name =
        let answer = post ("/api/v1/keepers/" ^ name ^ "/config") in
        answer.status, answer.body
      in
      let alice = config_answer "alice" in
      Alcotest.(check int)
        "the Admin reaches the handler, which finds no saved Keeper"
        404
        (fst alice);
      Alcotest.(check (pair int string))
        "an encoded letter names the same Keeper"
        alice
        (config_answer "al%69ce"))))
;;

(* Unified L3 RBAC matrix covering D1, D2, D3, D4, and #55931 Keeper subpath privacy:
   - D1: GET /auth/session answers 200; /api/v1/shared/* is 404.
   - D2: Admin issues/lists/revokes Player credentials (mplay_...) via /api/v1/play/invites;
         Player is strictly denied 403 on workspace/whoami/POST /mcp/POST /mcp/operator/
         GET /health?full=1 and admitted on POST /mcp/play.
   - D3: Unified POST /mcp on live engine merges masc_my_*/masc_whoami into Human Worker
         tools/list and dispatches masc_whoami via Server_person_mcp; Admin PAT is denied
         403 on POST /mcp/operator while Admin session is admitted.
   - D4: GET /health?full=1 requires Admin session (401 anon, 403 Worker/PAT/Player);
         invalid bearer on GET /health yields 401 (no anonymous fallback);
         host-affecting routes (connector/bind, lane-addons/attach, repositories DELETE,
         logs/stream, setup/host-accounts/login) deny Worker and Admin PAT with 403;
         #55931 Person Keeper private reads/writes deny Admin (403) and admit Owner, while
         sandbox telemetry admits both Admin and Owner and denies unrelated Worker (403). *)
let unified_rbac_d1_d2_d3_d4_matrix () =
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
      let proc_mgr = Eio.Stdenv.process_mgr t.env in
      let fs = Eio.Stdenv.fs t.env in
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
        let state =
          Masc.Mcp_server_eio.create_state_eio
            ~sw ~proc_mgr ~fs ~clock ~mono_clock ~net ~base_path:t.base
        in
        ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
        with_unified_router ~t ~sw ~state (fun router ->
          (* Sign in Admin, Worker1, and Worker2. *)
          let admin = fresh_browser () in
          Alcotest.(check int)
            "Admin signs in"
            200
            (sign_in ~fields:[ "invite", admin_token ] t admin ~user_id:801).status;
          let admin_csrf = csrf_of t admin in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":802}|})
          in
          let (_ : string) =
            registration_of (register t admin ~csrf:admin_csrf {|{"provider":"github","user_id":803}|})
          in
          let worker1 = fresh_browser () in
          Alcotest.(check int) "Worker1 joins" 200 (sign_in t worker1 ~user_id:802).status;
          let worker1_csrf = csrf_of t worker1 in
          let worker2 = fresh_browser () in
          Alcotest.(check int) "Worker2 joins" 200 (sign_in t worker2 ~user_id:803).status;
          let worker2_csrf = csrf_of t worker2 in
          (* Issue an Admin PAT (Read_state + Use_tool) — MUST NEVER hold CanAdmin. *)
          let admin_pat_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/auth/pats"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:
                {|{"name":"a test","scope":{"runtimes":"all","channels":["direct"],"allowed_effects":["read_state","use_tool"]},"expires_at_ms":null}|}
          in
          Alcotest.(check int) ("issue Admin PAT: " ^ admin_pat_reply.body) 200 admin_pat_reply.status;
          let admin_pat =
            match member "token" admin_pat_reply with
            | Some (`String tok) -> tok
            | _ -> Alcotest.failf "no Admin PAT token in %S" admin_pat_reply.body
          in
          let admin_pat_headers = [ "Authorization", "Bearer " ^ admin_pat ] in
          (* D1: GET /auth/session answers 200; /api/v1/shared/* is 404. *)
          let sess_reply = send worker1 router ~meth:"GET" ~path:"/auth/session" in
          Alcotest.(check int) "GET /auth/session" 200 sess_reply.status;
          Alcotest.(check int)
            "deleted /api/v1/shared/board/posts returns 404"
            404
            (send admin router ~meth:"GET" ~path:"/api/v1/shared/board/posts").status;
          (* D2: Admin issues a Player credential (mplay_...) via POST /api/v1/play/invites. *)
          Alcotest.(check int)
            "Worker cannot issue play invites"
            403
            (send
               worker1
               router
               ~meth:"POST"
               ~path:"/api/v1/play/invites"
               ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker1_csrf ())
               ~body:{|{"player_name":"arcadeguest"}|})
              .status;
          let invite_reply =
            send
              admin
              router
              ~meth:"POST"
              ~path:"/api/v1/play/invites"
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
              ~body:{|{"name":"arcadeguest","hours":1}|}
          in
          Alcotest.(check int) ("Admin issues play invite: " ^ invite_reply.body) 201 invite_reply.status;
          let player_token =
            match member "link" invite_reply with
            | Some (`String link) ->
              (match String.index_opt link '#' with
               | Some idx -> String.sub link (idx + 1) (String.length link - idx - 1)
               | None -> Alcotest.failf "no #token fragment in invite link %S" link)
            | _ -> Alcotest.failf "no player invite link in %S" invite_reply.body
          in
          Alcotest.(check bool)
            "player token uses mplay_ prefix"
            true
            (String.starts_with ~prefix:"mplay_" player_token);
          let invites_list = send admin router ~meth:"GET" ~path:"/api/v1/play/invites" in
          Alcotest.(check int) "Admin lists play invites" 200 invites_list.status;
          Alcotest.(check bool)
            "play invites list includes arcadeguest"
            true
            (contains ~sub:"\"arcadeguest\"" invites_list.body);
          let player_headers = [ "Authorization", "Bearer " ^ player_token ] in
          (* Player is strictly denied all workspace/admin/whoami/MCP-full endpoints (403). *)
          List.iter
            (fun (meth, path) ->
              let reply = send (fresh_browser ()) router ~meth ~path ~headers:player_headers in
              Alcotest.(check int)
                (Printf.sprintf "Player %s %s denied 403 (%s)" meth path reply.body)
                403
                reply.status)
            [ "GET", "/api/v1/auth/whoami"
            ; "GET", "/api/v1/status"
            ; "GET", "/health"
            ; "GET", "/health?full=1"
            ; "POST", "/mcp"
            ; "POST", "/mcp/operator"
            ];
          (* Player IS admitted on POST /mcp/play (Seat profile). *)
          let mcp_accept =
            [ "Content-Type", "application/json"
            ; "Accept", "application/json, text/event-stream"
            ]
          in
          let init_body ~id client_name =
            rpc
              ~id
              "initialize"
              ~params:
                (`Assoc
                   [ "protocolVersion", `String "2025-06-18"
                   ; "capabilities", `Assoc []
                   ; "clientInfo", `Assoc [ "name", `String client_name; "version", `String "1" ]
                   ])
          in
          let play_init =
            send_async
              ~clock
              (fresh_browser ())
              router
              ~meth:"POST"
              ~path:"/mcp/play"
              ~headers:(mcp_accept @ player_headers)
              ~body:(init_body ~id:10 "player")
              ()
          in
          Alcotest.(check int) ("Player POST /mcp/play initialize: " ^ play_init.body) 200 play_init.status;
          (* Revoking the play invite immediately rejects the Player token with 401. *)
          let revoke_reply =
            send
              admin
              router
              ~meth:"DELETE"
              ~path:"/api/v1/play/invites/arcadeguest"
              ~headers:(changing ~csrf:admin_csrf ())
          in
          Alcotest.(check int) ("Admin revokes play invite: " ^ revoke_reply.body) 200 revoke_reply.status;
          Alcotest.(check int)
            "Revoked Player token denied 401 on POST /mcp/play"
            401
            (send
               (fresh_browser ())
               router
               ~meth:"POST"
               ~path:"/mcp/play"
               ~headers:(mcp_accept @ player_headers)
               ~body:(init_body ~id:10 "player"))
              .status;
          (* D3: Unified POST /mcp merges masc_whoami & masc_my_* into Human Worker tools/list
             and executes masc_whoami through Server_person_mcp. *)
          let worker_mcp_headers =
            mcp_accept @ changing ~csrf:worker1_csrf ()
          in
          let worker_init =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_headers
              ~body:(init_body ~id:11 "worker1")
              ()
          in
          Alcotest.(check int) ("Worker unified POST /mcp initialize: " ^ worker_init.body) 200 worker_init.status;
          let worker_mcp_session_headers =
            match all "mcp-session-id" worker_init with
            | [ sid ] -> ("Mcp-Session-Id", sid) :: worker_mcp_headers
            | [] | _ :: _ :: _ -> worker_mcp_headers
          in
          let worker_list =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_session_headers
              ~body:(rpc ~id:12 "tools/list")
              ()
          in
          Alcotest.(check int) ("Worker unified POST /mcp tools/list: " ^ worker_list.body) 200 worker_list.status;
          Alcotest.(check bool)
            "unified tools/list includes masc_whoami"
            true
            (contains ~sub:"\"masc_whoami\"" worker_list.body);
          Alcotest.(check bool)
            "unified tools/list includes masc_my_keepers"
            true
            (contains ~sub:"\"masc_my_keepers\"" worker_list.body);
          let worker_whoami =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_session_headers
              ~body:(rpc ~id:13 "tools/call" ~params:(`Assoc [ "name", `String "masc_whoami"; "arguments", `Assoc [] ]))
              ()
          in
          Alcotest.(check int) ("Worker unified POST /mcp masc_whoami: " ^ worker_whoami.body) 200 worker_whoami.status;
          Alcotest.(check bool)
            "unified masc_whoami returns Worker principal"
            true
            (contains ~sub:(User_id.to_string (user_of t worker1)) worker_whoami.body);
          (* Cross-principal POST/DELETE on worker1's Mcp-Session-Id are denied 403
             without leaking the victim session id in headers or Set-Cookie. *)
          let worker1_sid =
            match all "mcp-session-id" worker_init with
            | [ sid ] -> sid
            | [] | _ :: _ :: _ -> Alcotest.fail "expected worker1 mcp-session-id"
          in
          let worker2_spoof_headers =
            mcp_accept @ changing ~csrf:worker2_csrf () @ [ "Mcp-Session-Id", worker1_sid ]
          in
          let spoof_post =
            send
              worker2
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker2_spoof_headers
              ~body:(rpc ~id:99 "tools/list")
          in
          Alcotest.(check int)
            ("Worker2 POST /mcp with Worker1 session denied 403: " ^ spoof_post.body)
            403
            spoof_post.status;
          Alcotest.(check bool)
            "spoof POST 403 does not echo victim Mcp-Session-Id header"
            true
            (all "mcp-session-id" spoof_post = []);
          Alcotest.(check bool)
            "spoof POST 403 does not set victim mcp-session-id cookie"
            false
            (List.exists
               (fun cookie -> contains ~sub:"mcp-session-id=" cookie)
               (all "set-cookie" spoof_post));
          let spoof_delete =
            send
              worker2
              router
              ~meth:"DELETE"
              ~path:"/mcp"
              ~headers:worker2_spoof_headers
          in
          Alcotest.(check int)
            ("Worker2 DELETE /mcp with Worker1 session denied 403: " ^ spoof_delete.body)
            403
            spoof_delete.status;
          Alcotest.(check bool)
            "spoof DELETE 403 does not echo victim Mcp-Session-Id header"
            true
            (all "mcp-session-id" spoof_delete = []);
          Alcotest.(check bool)
            "spoof DELETE 403 does not set victim mcp-session-id cookie"
            false
            (List.exists
               (fun cookie -> contains ~sub:"mcp-session-id=" cookie)
               (all "set-cookie" spoof_delete));
          let worker1_after_spoof =
            send_async
              ~clock
              worker1
              router
              ~meth:"POST"
              ~path:"/mcp"
              ~headers:worker_mcp_session_headers
              ~body:(rpc ~id:100 "tools/list")
              ()
          in
          Alcotest.(check int)
            ("Worker1 session survives spoof attempts: " ^ worker1_after_spoof.body)
            200
            worker1_after_spoof.status;
          (* Admin PAT is DENIED 403 on POST /mcp/operator; Admin Session is ADMITTED. *)
          Alcotest.(check int)
            "Admin PAT denied 403 on POST /mcp/operator"
            403
            (send
               (fresh_browser ())
               router
               ~meth:"POST"
               ~path:"/mcp/operator"
               ~headers:(mcp_accept @ admin_pat_headers)
               ~body:(init_body ~id:14 "pat"))
              .status;
          let admin_op_mcp =
            send_async
              ~clock
              admin
              router
              ~meth:"POST"
              ~path:"/mcp/operator"
              ~headers:(mcp_accept @ changing ~csrf:admin_csrf ())
              ~body:(init_body ~id:15 "admin")
              ()
          in
          Alcotest.(check int) ("Admin session POST /mcp/operator: " ^ admin_op_mcp.body) 200 admin_op_mcp.status;
          (* D4: GET /health & GET /health?full=1 RBAC. *)
          let check_usage = memory_usage_check () in
          let anon_health = send (fresh_browser ()) router ~meth:"GET" ~path:"/health" in
          Alcotest.(check bool) "anonymous health omits memory usage" true
            (Option.is_none (member "memory_model_usage" anon_health));
          let probe = send admin router ~meth:"GET" ~path:"/health" in
          Alcotest.(check int) "admin probe succeeds" 200 probe.status;
          Alcotest.(check bool) "the short probe omits memory usage even for admins" true
            (Option.is_none (member "memory_model_usage" probe));
          Alcotest.(check int) "anonymous GET /health is 200" 200 anon_health.status;
          Alcotest.(check bool)
            "anonymous GET /health carries Multi_account"
            true
            (contains ~sub:"\"Multi_account\"" anon_health.body);
          Alcotest.(check int)
            "invalid bearer on GET /health is 401 (no anonymous fallback)"
            401
            (send
               (fresh_browser ())
               router
               ~meth:"GET"
               ~path:"/health"
               ~headers:[ "Authorization", "Bearer invalid-token-value" ])
              .status;
          Alcotest.(check int)
            "anonymous GET /health?full=1 is 401"
            401
            (send (fresh_browser ()) router ~meth:"GET" ~path:"/health?full=1").status;
          Alcotest.(check int)
            "Worker GET /health?full=1 is 403"
            403
            (send worker1 router ~meth:"GET" ~path:"/health?full=1").status;
          Alcotest.(check int)
            "Admin PAT GET /health?full=1 is 403"
            403
            (send (fresh_browser ()) router ~meth:"GET" ~path:"/health?full=1" ~headers:admin_pat_headers)
              .status;
          let full_health = send admin router ~meth:"GET" ~path:"/health?full=1" in
          Alcotest.(check int) ("Admin session GET /health?full=1: " ^ full_health.body) 200 full_health.status;
          Alcotest.(check bool)
            "Admin GET /health?full=1 preserves account_mode Multi_account"
            true
            (contains ~sub:"\"Multi_account\"" full_health.body);
          check_usage full_health;
          (* D4: Host-affecting route elevations deny Worker and Admin PAT with 403. *)
          List.iter
            (fun (meth, path) ->
              let w_reply =
                send worker1 router ~meth ~path
                  ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker1_csrf ())
                  ~body:{|{}|}
              in
              Alcotest.(check int)
                (Printf.sprintf "Worker denied 403 on elevated %s %s (%s)" meth path w_reply.body)
                403
                w_reply.status;
              let pat_reply =
                send (fresh_browser ()) router ~meth ~path
                  ~headers:(("Content-Type", "application/json") :: admin_pat_headers)
                  ~body:{|{}|}
              in
              Alcotest.(check int)
                (Printf.sprintf "Admin PAT denied 403 on elevated %s %s (%s)" meth path pat_reply.body)
                403
                pat_reply.status)
            [ "POST", "/api/v1/gate/connector/bind"
            ; "POST", "/api/v1/lane-addons/attach"
            ; "DELETE", "/api/v1/repositories/repo-1"
            ; "GET", "/api/v1/dashboard/logs/stream"
            ; "POST", "/api/v1/setup/host-accounts/login"
            ];
          (* #55931 / D4: Person Keeper subpath privacy (Owner-only private reads/writes;
             Admin OR Owner for sandbox telemetry). *)
          let made =
            send
              worker1
              router
              ~meth:"POST"
              ~path:Masc.Auth_preview_keeper.keepers_path
              ~headers:(("Content-Type", "application/json") :: changing ~csrf:worker1_csrf ())
              ~body:{|{"keeper_id":"priv-keeper"}|}
          in
          Alcotest.(check int) ("Worker1 creates Person Keeper: " ^ made.body) 200 made.status;
          let person_keeper =
            match Authz_zone.read t.routes.R.zone with
            | Error _ -> Alcotest.fail "zone unreadable"
            | Ok trusted ->
              let authz = (trusted :> Authz_zone.snapshot).Authz_zone.state in
              (match Authz_keeper_state.owned_by authz.Authz_state.keepers (user_of t worker1) with
               | [ (_, keeper) ] -> Engine_name.to_string keeper.engine_name
               | ks -> Alcotest.failf "expected 1 keeper, got %d" (List.length ks))
          in
          Alcotest.(check int)
            "Admin DENIED 403 on Person Keeper private memory-journal"
            403
            (send admin router ~meth:"GET" ~path:("/api/v1/keepers/" ^ person_keeper ^ "/memory-journal"))
              .status;
          Alcotest.(check int)
            "Worker2 DENIED 403 on Worker1 Person Keeper memory-journal"
            403
            (send worker2 router ~meth:"GET" ~path:("/api/v1/keepers/" ^ person_keeper ^ "/memory-journal"))
              .status;
          let chat_body =
            Yojson.Safe.to_string
              (`Assoc
                 [ "name", `String person_keeper
                 ; "message", `String "hi"
                 ; "request_id", `String "req-admin-denied-1"
                 ])
          in
          Alcotest.(check int)
            "Admin DENIED 403 on Person Keeper private chat/stream (async body context preserved)"
            403
            (send
               admin
               router
               ~meth:"POST"
               ~path:"/api/v1/keepers/chat/stream"
               ~headers:(("Content-Type", "application/json") :: changing ~csrf:admin_csrf ())
               ~body:chat_body)
              .status;
          Alcotest.(check bool)
            "Owner passes RBAC on own Person Keeper memory-journal (not 401/403)"
            true
            (let status =
               (send worker1 router ~meth:"GET" ~path:("/api/v1/keepers/" ^ person_keeper ^ "/memory-journal"))
                 .status
             in
             status <> 401 && status <> 403)))))
;;

let suites =
  [ ( "who may do what"
    , [ Alcotest.test_case
            "dashboard bridge RBAC and cookie-SSE matrix"
            `Quick
            dashboard_bridge_rbac_and_sse_matrix
      ; Alcotest.test_case
            "dashboard bridge live engine regressions"
            `Quick
            dashboard_bridge_live_engine_regressions
      ; Alcotest.test_case
            "a Keeper path names its Keeper or says why not"
            `Quick
            a_keeper_path_names_its_keeper_or_says_why_not
      ; Alcotest.test_case
            "unified RBAC D1/D2/D3/D4 and #55931 Keeper subpath privacy matrix"
            `Quick
            unified_rbac_d1_d2_d3_d4_matrix
      ] )
  ]
