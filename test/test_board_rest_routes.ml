(** Regression guard for the dashboard board REST bridge (task-1647).

    The Board tab (dashboard/src/workspaces/knowledge/board-tab.ts) posts to
    [/api/v1/tools/masc_board_*] endpoints. Each MCP board tool the dashboard
    calls needs a matching REST route registered by
    {!Server_routes_http_routes_activity.add_routes}; a missing route makes the
    corresponding dashboard button return 404.

    [masc_board_comment_vote] existed as an MCP tool and was called by the
    comment up/down buttons, but had no REST route — every comment vote
    returned 404. This test builds the real router and asserts that every
    board tool the dashboard depends on resolves to a POST route.

    All [/api/v1/tools/*] routes are registered by this one module, so
    enumerating its [add_routes] output is exhaustive for this route family.
    The expected set mirrors the [/api/v1/tools/*] literals in
    the Board tab; adding a dashboard board endpoint requires both
    a new route and an entry here, so drift fails the build. *)

open Alcotest

module Http = Masc.Http_server_eio
(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

let () = Mirage_crypto_rng_unix.use_default ()
let () = Masc.Server_startup_state.mark_state_ready () |> Result.get_ok

let runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}
;;

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "board_rest_routes_runtime_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       Out_channel.with_open_bin path (fun channel ->
         output_string channel runtime_toml);
       match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error detail -> failf "Runtime.init_default failed: %s" detail)
;;

(* /api/v1/tools/* endpoints called by the dashboard Board tab, plus the
   goal lifecycle routes and the schedule create and cancel routes the TUI
   consumes, plus the schedule replacement route and the Lane action schedule
   pair, which a credential holder calls directly. Kept in sync with those
   consumers — see module doc. *)
let dashboard_board_tool_routes =
  [ "/api/v1/tools/masc_board_vote"
  ; "/api/v1/tools/masc_board_post"
  ; "/api/v1/tools/masc_board_comment"
  ; "/api/v1/tools/masc_board_comment_vote"
  ; "/api/v1/tools/masc_goal_transition"
  ; "/api/v1/tools/masc_schedule_create"
  ; "/api/v1/tools/masc_schedule_update"
  ; "/api/v1/tools/masc_schedule_lane_act_create"
  ; "/api/v1/tools/masc_schedule_lane_act_update"
  ; "/api/v1/tools/masc_schedule_cancel"
  ]

let dashboard_board_reaction_routes =
  [ `GET, "/api/v1/board/reactions/catalog"
  ; `GET, "/api/v1/board/reactions"
  ; `POST, "/api/v1/board/reactions"
  ]

(* [add_routes] only registers closures — no fiber is spawned — so the
   [Eio_main.run] just supplies the switch + clock the handlers capture. *)
let with_router f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock env in
      let router =
        Server_routes_http_routes_activity.add_routes
          ~sw
          ~clock
          (Http.Router.create ())
      in
      f router))

(* Every dashboard-consumed board tool must resolve to a Plain POST route. *)
let test_dashboard_board_routes_registered () =
  with_router (fun router ->
    List.iter
      (fun path ->
        let request = Httpun.Request.create `POST path in
        match Http.Router.resolve router request with
        | `Matched route -> (
          match route.Http.Router.handler with
          | Http.Router.Owner _ -> ()
          | Http.Router.Serving _ | Http.Router.Ws _ ->
            fail (Printf.sprintf "%s must be an Owner POST route" path))
        | `Method_not_allowed ->
          fail (Printf.sprintf "%s exists but rejects POST" path)
        | `Not_found ->
          fail
            (Printf.sprintf
               "%s is not registered — dashboard call would 404"
               path))
      dashboard_board_tool_routes)

(* The registered /api/v1/tools/* set must equal the dashboard-consumed set:
   no orphan server route, no dashboard endpoint left unregistered. *)
let test_no_tools_route_drift () =
  with_router (fun router ->
    let registered =
      Http.Router.routes router
      |> List.filter_map (fun (r : Http.Router.route) ->
             if String.starts_with ~prefix:"/api/v1/tools/" r.Http.Router.path
             then Some r.Http.Router.path
             else None)
      |> List.sort_uniq String.compare
    in
    let expected = List.sort_uniq String.compare dashboard_board_tool_routes in
    check
      (list string)
      "registered /api/v1/tools/* routes match dashboard-consumed set"
      expected
      registered)

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter
      (fun name -> remove_tree (Filename.concat path name))
      (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

let dispatch_response ?(meth = "POST") ?(headers = []) ~router ~path ~extra_headers ~body () =
  Server_request_authority.with_current
    (loopback_request_authority ())
    (fun () ->
       let output = Buffer.create 1024 in
       let connection =
         Httpun.Server_connection.create (fun reqd ->
           Http.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
       in
       let combined_headers = headers @ extra_headers in
       let has_origin =
         List.exists
           (fun (name, _) -> String.equal (String.lowercase_ascii name) "origin")
           combined_headers
       in
       let origin_line =
         if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n"
       in
       let rendered_headers =
         combined_headers
         |> List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n")
         |> String.concat ""
       in
       let raw_request =
         Printf.sprintf
           "%s %s HTTP/1.1\r\n\
            Host: 127.0.0.1:8935\r\n\
            %s%s\
            Content-Type: application/json\r\n\
            Content-Length: %d\r\n\
            \r\n\
            %s"
           meth
           path
           origin_line
           rendered_headers
           (String.length body)
           body
       in
       let input =
         Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
       in
       ignore
         (Httpun.Server_connection.read_eof connection input ~off:0
            ~len:(Bigstringaf.length input));
       let rec drain () =
         match Httpun.Server_connection.next_write_operation connection with
         | `Write iovecs ->
           let bytes =
             List.fold_left
               (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                  Buffer.add_string output
                    (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                  total + iov.len)
               0
               iovecs
           in
           Httpun.Server_connection.report_write_result connection (`Ok bytes);
           drain ()
         | `Yield | `Close _ -> ()
       in
       drain ();
       let raw = Buffer.contents output in
       let status =
         int_of_string (List.nth (String.split_on_char ' ' raw) 1)
       in
       let rec body_offset index =
         if index + 4 > String.length raw then fail ("no HTTP body: " ^ raw)
         else if String.sub raw index 4 = "\r\n\r\n" then index + 4
         else body_offset (index + 1)
       in
       let offset = body_offset 0 in
       status, String.sub raw offset (String.length raw - offset))
;;

let dispatch_json ?meth ?headers ~router ~path ~extra_headers ~body () =
  let status, body =
    dispatch_response ?meth ?headers ~router ~path ~extra_headers ~body () in
  status, Yojson.Safe.from_string body
;;

let with_loopback_http_environment f =
  Masc_test_deps.with_http_base_url (Some "http://127.0.0.1:8935") @@ fun () ->
  let bindings = [ "MASC_HOST", "127.0.0.1" ] in
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  List.iter (fun (name, value) -> Unix.putenv name value) bindings;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (name, old) ->
           match old with
           | Some value -> Unix.putenv name value
           | None -> Unix.unsetenv name)
        previous)
    f
;;

let with_authenticated_activity_router ~prefix f =
  with_loopback_http_environment @@ fun () ->
  let base_path = Filename.temp_dir prefix "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      remove_tree base_path)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio.Switch.run
       @@ fun sw ->
       Masc_test_rbac_fixture.with_fixture ~base_path
       @@ fun fx ->
       let state = Masc.Mcp_server.For_testing.create_state ~base_path in
       let config = Masc.Mcp_server.workspace_config state in
       ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
       Server_auth.For_testing.restore_server_state (Some state);
       let admin_actor = Masc_test_rbac_fixture.admin_actor fx in
       let worker_actor = Masc_test_rbac_fixture.worker_actor fx in
       let admin_get = Masc_test_rbac_fixture.admin_headers fx in
       let admin_post =
         Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
       in
       let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
       let clock = Eio.Stdenv.clock env in
       let router =
         Server_routes_http_routes_activity.add_routes
           ~sw
           ~clock
           (Http.Router.create ())
       in
       f
         ~fx
         ~base_path
         ~config
         ~state
         ~sw
         ~clock
         ~router
         ~admin_actor
         ~admin_get
         ~admin_post
         ~worker
         ~worker_actor)
;;

let admit_extra_worker_pat
      (fx : Masc_test_rbac_fixture.t)
      ~invite_id
      ~user_id
      ~namespace
      ~sub
  =
  let open Authz_types in
  let open Authz_records in
  let get_id label = function
    | Ok value -> value
    | Error err -> failf "invalid %s id: %s" label (Authz_id.error_to_string err)
  in
  let get_body label = function
    | Ok value -> value
    | Error err -> failf "invalid %s body: %s" label (Authz_body.error_to_string err)
  in
  let commit ~author ~kind body =
    match Authz_zone.commit fx.zone { Authz_zone.author; kind; body } with
    | Ok (_ : Authz_zone.committed) -> ()
    | Error err -> failf "authz commit failed: %s" (Authz_zone.error_detail err)
  in
  let draw () = Random_id.hex ~bytes:32 in
  let invite_id = get_id "invite" (Invite_id.of_string invite_id) in
  let admin_author = Author.Authenticated (Principal.Human fx.admin_user_id) in
  commit
    ~author:admin_author
    ~kind:Authz_record.Kind.Invite
    (get_body
       "invite"
       (Authz_invite_event.to_body
          (Authz_invite_event.Issued
             { invite_id
             ; token_digest = Authz_invite_event.Token_digest.of_token (draw ())
             ; expires_at_ms = fx.now_ms () + (24 * 60 * 60 * 1000)
             ; role = Authz_invite_event.Member
             })));
  let user_id = get_id "user" (User_id.of_string user_id) in
  let namespace = get_id "namespace" (Account_home_namespace.of_string namespace) in
  let identity =
    match Authz_external_identity.google ~sub with
    | Ok identity -> identity
    | Error err -> fail (Authz_external_identity.error_to_string err)
  in
  commit
    ~author:(Author.Authenticated (Principal.Human user_id))
    ~kind:Authz_record.Kind.Admission
    (get_body
       "admission"
       (Authz_admission_event.to_body
          { Authz_admission_event.user_id
          ; identity
          ; through = Authz_admission_event.Invite invite_id
          ; membership =
              { Authz_admission_event.workspace_id = fx.workspace_id
              ; account_home_namespace = namespace
              }
          }));
  match
    Authz_pat.issue
      fx.zone
      ~user_id
      ~draw
      ~scope:Authorization_scope.all
      ~expires_at_ms:(Some (fx.now_ms () + (24 * 60 * 60 * 1000)))
  with
  | Ok pat -> Masc_test_rbac_fixture.pat_headers pat
  | Error err -> fail (Authz_write.error_to_string err)
;;

let test_schedule_cancel_actor_is_the_authenticated_caller () =
  with_authenticated_activity_router
    ~prefix:"schedule-cancel-http-actor-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  let actor : Schedule_domain.actor =
    { id = "test"
    ; kind = Schedule_domain.Human_operator
    ; display_name = None
    }
  in
  let schedule =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"sched-http-auth"
        ~requested_at:100.0 ~requested_by:actor ~scheduled_by:actor
        ~due_at:200.0
        ~payload:
          (`Assoc
             [ "kind", `String "consumer.note"
             ; "body", `Assoc [ "text", `String "cancel me" ]
             ])
        ~source:Schedule_domain.Operator_request ()
    with
    | Ok schedule -> schedule
    | Error error -> fail (Schedule_service.service_error_to_string error)
  in
  let forged =
    `Assoc
      [ "schedule_id", `String schedule.schedule_id
      ; "cancelled_by_id", `String "forged-body-actor"
      ; "reason", `String "duplicate"
      ]
    |> Yojson.Safe.to_string
  in
  let status, response =
    dispatch_json ~router ~headers:admin_post
      ~path:"/api/v1/tools/masc_schedule_cancel"
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ] ~body:forged ()
  in
  let open Yojson.Safe.Util in
  check int "a body naming another actor is refused" 400 status;
  check string "the refusal is typed" "actor_mismatch"
    (response |> member "data" |> member "error_kind" |> to_string);
  let body =
    `Assoc
      [ "schedule_id", `String schedule.schedule_id
      ; "reason", `String "duplicate"
      ]
    |> Yojson.Safe.to_string
  in
  let status, response =
    dispatch_json ~router ~headers:admin_post
      ~path:"/api/v1/tools/masc_schedule_cancel"
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ] ~body ()
  in
  check int "cancel accepted" 200 status;
  check string "credential owner is the canceller" admin_actor
    (response |> member "data" |> member "cancelled_by" |> member "id"
     |> to_string);
  check string "the kind is the action's default" "human_operator"
    (response |> member "data" |> member "cancelled_by" |> member "kind"
     |> to_string)
;;

(* A bearer admitted by the tool route is not the operator unless its
   credential is one: a Worker credential -- what a keeper shell could hold
   -- is a named caller and cannot cancel a row it neither made nor is woken
   by. *)
let test_schedule_cancel_with_a_worker_credential_is_not_the_operator () =
  with_authenticated_activity_router
    ~prefix:"schedule-cancel-http-worker-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post:_ ~worker ~worker_actor:_ ->
  let operator : Schedule_domain.actor =
    { id = admin_actor
    ; kind = Schedule_domain.Human_operator
    ; display_name = None
    }
  in
  let schedule =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"sched-http-worker"
        ~requested_at:100.0 ~requested_by:operator ~scheduled_by:operator
        ~due_at:200.0
        ~payload:
          (`Assoc
             [ "kind", `String "consumer.note"
             ; "body", `Assoc [ "text", `String "keep me" ]
             ])
        ~source:Schedule_domain.Operator_request ()
    with
    | Ok schedule -> schedule
    | Error error -> fail (Schedule_service.service_error_to_string error)
  in
  let status, _ =
    dispatch_json ~router ~headers:worker
      ~path:"/api/v1/tools/masc_schedule_cancel"
      ~extra_headers:[ "X-Masc-Agent", admin_actor ]
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "schedule_id", `String schedule.schedule_id
              ; "reason", `String "not mine"
              ]))
      ()
  in
  (* 400 is the tool's refusal; 401/403 would be the route refusing the
     credential, which would prove nothing about the operator rule. *)
  check int "the tool refuses the worker cancel" 400 status;
  match (Schedule_store.read_state config).schedules with
  | [ stored ] ->
    check bool "the operator's schedule is not cancelled" false
      (stored.Schedule_domain.status = Schedule_domain.Cancelled)
  | rows -> failf "expected one stored schedule, got %d" (List.length rows)
;;

(* The operator surface records the credential's actor as requester and
   scheduler. The tool schema declares no actor field, so a body that names
   one is refused before anything is written. *)
let test_schedule_create_actor_comes_from_auth () =
  with_authenticated_activity_router
    ~prefix:"schedule-create-http-actor-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  let body extra =
    `Assoc
      ([ "schedule_id", `String "sched-http-create"
       ; "keeper_name", `String "http-keeper"
       ; "message", `String "wake"
       ; "due_in_sec", `Int 3600
       ; "allow_unregistered_keeper", `Bool true
       ]
       @ extra)
    |> Yojson.Safe.to_string
  in
  let post body =
    dispatch_json ~router ~headers:admin_post
      ~path:"/api/v1/tools/masc_schedule_create"
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ] ~body ()
  in
  let forged_status, _ =
    post (body [ "scheduled_by_id", `String "forged-body-actor" ])
  in
  check int "a body naming an actor is refused" 400 forged_status;
  check int "nothing stored for the forged body" 0
    (List.length (Schedule_store.read_state config).schedules);
  let status, _ = post (body []) in
  check int "create accepted" 201 status;
  match (Schedule_store.read_state config).schedules with
  | [ stored ] ->
    check string "scheduler is the credential owner" admin_actor
      stored.Schedule_domain.scheduled_by.Schedule_domain.id;
    check string "requester is the credential owner" admin_actor
      stored.Schedule_domain.requested_by.Schedule_domain.id;
    check bool "the operator surface records a human operator" true
      (stored.Schedule_domain.requested_by.Schedule_domain.kind
       = Schedule_domain.Human_operator)
  | rows -> failf "expected one stored schedule, got %d" (List.length rows)
;;

(* A Lane action is scheduled through its own route. The wake route's schema
   has no Lane field, so the same body there is refused before anything is
   written; the Lane route stores it under the operator who holds the
   credential, and replaces it by id. *)
let test_lane_act_schedule_routes_record_the_operator () =
  with_authenticated_activity_router
    ~prefix:"schedule-lane-act-http-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  let body questions =
    `Assoc
      [ "schedule_id", `String "sched-http-lane"
      ; "installation_id", `String "operator-quiz"
      ; "action", `Assoc [ "kind", `String "compose"; "questions", `Int questions ]
      ; "due_in_sec", `Int 3600
      ]
    |> Yojson.Safe.to_string
  in
  let post path body =
    fst (dispatch_json ~router ~headers:admin_post ~path ~extra_headers:[] ~body ())
  in
  (* The refused body is a complete Keeper wake plus the Lane fields, so the
     Lane fields are the only reason left to refuse it. *)
  let wake_with_lane_fields =
    match Yojson.Safe.from_string (body 5) with
    | `Assoc fields ->
      `Assoc
        (fields
         @ [ "keeper_name", `String admin_actor
           ; "message", `String "check the queue"
           ; "allow_unregistered_keeper", `Bool true
           ])
      |> Yojson.Safe.to_string
    | _ -> failf "the Lane action body is not an object"
  in
  check int "the wake route refuses a Lane action" 400
    (post "/api/v1/tools/masc_schedule_create" wake_with_lane_fields);
  check int "nothing stored for the refused body" 0
    (List.length (Schedule_store.read_state config).schedules);
  check int "the Lane action route creates it" 201
    (post "/api/v1/tools/masc_schedule_lane_act_create" (body 5));
  check int "the Lane action route replaces it" 200
    (post "/api/v1/tools/masc_schedule_lane_act_update" (body 7));
  match (Schedule_store.read_state config).schedules with
  | [ stored ] ->
    check bool "the stored payload is the replaced Lane action" true
      (Yojson.Safe.equal
         (Schedule_domain.payload_to_yojson stored.Schedule_domain.payload)
         (`Assoc
            [ "kind", `String Schedule_supported_kinds.lane_act
            ; ( "body"
              , `Assoc
                  [ "installation_id", `String "operator-quiz"
                  ; "action", `Assoc [ "kind", `String "compose"; "questions", `Int 7 ]
                  ] )
            ]));
    check bool "the scheduler is a human operator" true
      (stored.Schedule_domain.scheduled_by.Schedule_domain.kind
       = Schedule_domain.Human_operator)
  | rows -> failf "expected one stored schedule, got %d" (List.length rows)
;;

(* An authz zone whose log was moved under it cannot be trusted: a schedule
   write answers 503 so the client retries instead of concluding its
   credential is wrong. *)
let test_schedule_create_with_unreadable_credential_answers_503 () =
  with_authenticated_activity_router
    ~prefix:"schedule-create-unreadable-"
  @@ fun ~fx ~base_path:_ ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 fx.log_path (fun channel ->
    Out_channel.output_string channel "{}\n");
  (match
     Authz_pat.issue
       fx.zone
       ~user_id:fx.admin_user_id
       ~draw:(fun () -> Random_id.hex ~bytes:32)
       ~scope:Authz_types.Authorization_scope.all
       ~expires_at_ms:None
   with
   | Error (_ : Authz_write.error) -> ()
   | Ok (_ : Authz_credential_token.Pat.t) ->
     fail "expected authz zone to stop after external log mutation");
  let status, _ =
    dispatch_response ~router ~headers:admin_post
      ~path:"/api/v1/tools/masc_schedule_create"
      ~extra_headers:[] ~body:"{}" ()
  in
  check int "an uncertain authz zone answers 503" 503 status
;;

let test_goal_transition_uses_authenticated_actor () =
  with_authenticated_activity_router
    ~prefix:"goal-transition-http-actor-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  let goal =
    match
      Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
        ~title:"Canonical actor transition"
        ~measure:(Goal_measure_fixture.done_when "recorded")
        ~procedure:"transition"
        ()
    with
    | Ok (goal, `created, _) -> goal
    | Ok (_, `updated _, _) -> fail "goal fixture unexpectedly updated an existing row"
    | Error error -> fail (Goal_store.write_error_to_string error)
  in
  let workspace base root =
    `Assoc [ "base_path", `String base; "masc_root", `String root ] in
  let current = workspace
      (Unix.realpath config.Masc.Workspace.base_path)
      (Unix.realpath (Masc.Workspace.masc_dir config)) in
  let foreign_base = Filename.concat base_path "replacement" in
  let foreign = workspace foreign_base (Filename.concat foreign_base ".masc") in
  let fields =
    [ "goal_id", `String goal.id
    ; "action", `String "drop"
    ; "note", `String "route actor audit"
    ] in
  let post fields =
    dispatch_json ~router ~headers:admin_post
      ~path:"/api/v1/tools/masc_goal_transition"
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ]
      ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
  in
  let post_with_workspace workspace =
    post (("expected_workspace", workspace) :: fields) in
  let missing_status, _ = post fields in
  check int "unbound goal transition is refused" 400 missing_status;
  List.iter (fun expected_workspace ->
    let status, _ = post_with_workspace expected_workspace in
    check int "foreign or invalid workspace cannot transition goal" 400 status)
    [ foreign; `Null ];
  let status, _ = post_with_workspace current in
  check int "goal transition accepted in its own workspace" 200 status;
  let events_path =
    Filename.concat (Workspace_utils.masc_dir config) "goal_events.jsonl"
  in
  let events =
    In_channel.with_open_bin events_path In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter_map (fun line ->
           let line = String.trim line in
           if String.equal line "" then None else Some (Yojson.Safe.from_string line))
    |> List.filter (fun event ->
           Yojson.Safe.equal (Yojson.Safe.Util.member "event_type" event) (`String "goal_phase"))
  in
  let event =
    match events with
    | [event] -> event
    | [] | _ :: _ -> fail "goal transition must write one durable phase event"
  in
  let open Yojson.Safe.Util in
  check string "goal event id" goal.id (event |> member "goal_id" |> to_string);
  check string "goal event kind" "goal_phase"
    (event |> member "event_type" |> to_string);
  check string "goal event phase" "dropped"
    (event |> member "payload" |> member "phase" |> to_string);
  check string "goal event actor" admin_actor
    (event |> member "payload" |> member "actor" |> member "id" |> to_string);
  check string "the dashboard route records a person" "person"
    (event |> member "payload" |> member "actor" |> member "kind" |> to_string)
;;

let board_post_by_title title =
  Masc.Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~sort_by:Masc.Board_dispatch.Recent ~limit:20 ()
  |> List.find_opt (fun (post : Masc.Board.post) -> String.equal post.title title)
;;

let with_board_store ?(recipient_lookup = Masc.Recipient_lookup.none_declared) ~base_path f =
  Fun.protect ~finally:Masc.Board.reset_global_for_test
  @@ fun () ->
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Fun.protect ~finally:Masc.Board_dispatch.reset_for_test
  @@ fun () ->
  Masc.Board.reset_global_for_test ();
  Masc.Board_dispatch.reset_for_test ();
  Result.get_ok (Masc.Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup ());
  f ()
;;

let test_dashboard_task_delete_rejects_invalid_task_id () =
  with_authenticated_activity_router
    ~prefix:"task-delete-invalid-id-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post ~worker ~worker_actor:_ ->
  let router = Server_dashboard_http_delete_actions.add_delete_action_routes router in
  let open Yojson.Safe.Util in
  let worker_status, _ =
    dispatch_json ~router ~headers:worker ~path:"/api/v1/dashboard/tasks/delete"
      ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc [ "task_id", `String "task-001" ])) ()
  in
  check int "worker lacks CanAdmin on task delete" 403 worker_status;
  List.iter
    (fun bad_id ->
       let status, body =
         dispatch_json ~router ~headers:admin_post ~path:"/api/v1/dashboard/tasks/delete"
           ~extra_headers:[]
           ~body:(Yojson.Safe.to_string (`Assoc [ "task_id", `String bad_id ])) ()
       in
       check int ("invalid task_id HTTP status for " ^ bad_id) 400 status;
       check bool ("invalid task_id ok=false for " ^ bad_id) false
         (body |> member "ok" |> to_bool))
    [ ""; "   "; "../bad" ];
  (match Masc.Workspace.deletion_receipts_r config with
   | Ok { receipts = []; _ } -> ()
   | Ok _ -> fail "rejected task deletes must not record receipts"
   | Error message -> fail ("deletion_receipts_r failed: " ^ message));
  (match Masc.Workspace.read_backlog_r config with
   | Ok _ -> ()
   | Error message -> fail ("read_backlog_r failed after invalid delete: " ^ message))
;;

let test_dashboard_delete_preserves_applied_pending_and_refused () =
  with_authenticated_activity_router
    ~prefix:"board-delete-persistence-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let router = Server_dashboard_http_delete_actions.add_delete_action_routes router in
  let create content =
    match
      Masc.Board_dispatch.create_post ~author:"board-delete-author" ~content
        ~post_kind:Masc.Board.Human_post ()
    with
    | Ok post -> Masc.Board.Post_id.to_string post.id
    | Error error -> fail (Masc.Board.Post_publication_failure.to_string error)
  in
  let delete post_id =
    dispatch_json ~router ~headers:admin_post ~path:"/api/v1/dashboard/board/delete"
      ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc ["post_id", `String post_id])) ()
  in
  let post_id = create "delete with a failed snapshot" in
  (* The deletion writes the reactions again only when one of them goes. *)
  (match
     Masc.Board_dispatch.toggle_reaction
       ~reader:Masc_board_handlers.Board_access.Operator
       ~target_type:Masc.Board.Reaction_post
       ~target_id:post_id
       ~user_id:"board-delete-author"
       ~emoji:"👍"
   with
   | Ok _ -> ()
   | Error error -> fail (Masc.Board.show_board_error error));
  (* [create] leaves the visibility at its default, Internal. A change to a
     post that is not Public is announced as [Board_changed], which names no
     post. *)
  let writes = ref 0 in
  let named_posts = ref 0 in
  Masc.Board_dispatch.set_board_sse_hook (function
    | Masc.Board_dispatch.Board_changed -> incr writes
    | Masc.Board_dispatch.Post_changed _ -> incr named_posts
    | Masc.Board_dispatch.Post_created _
    | Masc.Board_dispatch.Comment_added _
    | Masc.Board_dispatch.Post_voted _
    | Masc.Board_dispatch.Comment_voted _
    | Masc.Board_dispatch.Reaction_changed _ -> ());
  let path = Masc.Board.reactions_path (Masc.Board.global ()) in
  let had_snapshot = Sys.file_exists path in
  let backup = path ^ ".before-delete" in
  if had_snapshot then Unix.rename path backup;
  Unix.mkdir path 0o700;
  Fun.protect
    ~finally:(fun () ->
      Unix.rmdir path;
      if had_snapshot then Unix.rename backup path)
    (fun () ->
      let status, receipt = delete post_id in
      let open Yojson.Safe.Util in
      check int "applied pending deletion is accepted" 202 status;
      check string "receipt is bound to the post" post_id
        (receipt |> member "post_id" |> to_string);
      check bool "deletion was applied" true
        (receipt |> member "applied" |> to_bool);
      check string "persistence remains pending" "pending"
        (receipt |> member "persistence" |> to_string);
      check int "applied pending deletion is announced" 1 !writes;
      check int "the announcement does not name the Internal post" 0 !named_posts;
      check bool "post is absent from memory" true
        (Result.is_error (Masc.Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id));
      (* The first deletion's decision is still recorded, and the Board takes
         no further deletion decision until that one settles. *)
      let retry_status, _ = delete post_id in
      check int "a deletion while the first one is unsettled is a storage refusal" 503 retry_status;
      check int "refused retry is not announced again" 1 !writes);
  (* A deletion whose snapshot write failed is finished by the recovery that
     runs when the Board starts, so the Board is started again here. *)
  Masc.Board.reset_global_for_test ();
  Masc.Board_dispatch.reset_for_test ();
  Result.get_ok (Masc.Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Masc.Recipient_lookup.none_declared ());
  check bool "recovered deletion does not bring the post back" true
    (Result.is_error (Masc.Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id));
  let store = Masc.Board_dispatch.backend () in
  let durable_id = create "delete with healthy snapshots" in
  let status, receipt = delete durable_id in
  check int "durable deletion succeeds" 200 status;
  check string "durable receipt remains distinct" "durable"
    Yojson.Safe.Util.(receipt |> member "persistence" |> to_string);
  let refused_id = create "do not delete with an unreadable source" in
  let writes_before_refusal = !writes in
  let path = Masc.Board.persist_path store in
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path
    (fun out -> output_string out "{invalid-post-source\n");
  Alcotest.(check bool) "actual malformed posts source fails reload" true
    (Result.is_error (Masc_board_handlers.Board_votes_json.load_persisted_posts store));
  let status, _ = delete refused_id in
  check int "storage refusal is not a lookup miss" 503 status;
  check bool "refused deletion leaves the post readable" true
    (Result.is_ok (Masc.Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:refused_id));
  check int "storage refusal emits no transition" writes_before_refusal !writes
;;

let test_board_write_routes_reject_foreign_workspace () =
  with_authenticated_activity_router
    ~prefix:"board-write-workspace-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let expected root = `Assoc
      [ "base_path", `String (Unix.realpath config.Masc.Workspace.base_path)
      ; "masc_root", `String root ] in
  let current = expected (Unix.realpath (Masc.Workspace.masc_dir config)) in
  let post ?(headers = admin_post) path workspace fields =
    dispatch_json ~router ~headers ~path ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc (("expected_workspace", workspace) :: fields))) () in
  (* Seed post and comment as [worker] so [admin_post]'s vote checks below are
     peer votes rather than self-votes rejected under #61096. *)
  let status, _ = post ~headers:worker "/api/v1/tools/masc_board_post" current
      [ "title", `String "workspace seed"; "body", `String "seed" ] in
  check int "matching workspace creates post" 201 status;
  let seed = match board_post_by_title "workspace seed" with
    | Some post -> post | None -> fail "seed post missing" in
  let post_id = Masc.Board.Post_id.to_string seed.id in
  let status, _ = post ~headers:worker "/api/v1/tools/masc_board_comment" current
      [ "post_id", `String post_id; "content", `String "workspace seed comment" ] in
  check int "matching workspace creates comment" 201 status;
  let comment_id = match Masc.Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Ok [comment] -> Masc.Board.Comment_id.to_string comment.id
    | Ok _ -> fail "expected one seed comment"
    | Error error -> fail (Masc.Board.show_board_error error) in
  let writes =
    [ "/api/v1/tools/masc_board_post", 201,
      [ "title", `String "workspace guarded write"; "body", `String "new post" ]
    ; "/api/v1/tools/masc_board_comment", 201,
      [ "post_id", `String post_id; "content", `String "guarded comment" ]
    ; "/api/v1/tools/masc_board_vote", 200,
      [ "post_id", `String post_id; "direction", `String "up" ]
    ; "/api/v1/tools/masc_board_comment_vote", 200,
      [ "comment_id", `String comment_id; "direction", `String "up" ] ] in
  let foreign_base = `Assoc
      [ "base_path", `String (base_path ^ "/foreign-base")
      ; "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config)) ] in
  List.iter (fun (path, _, fields) ->
    List.iter (fun (workspace, reason) ->
      let status, answer = post path workspace fields in
      check int (path ^ " rejects unbound workspace") 400 status;
      let open Yojson.Safe.Util in
      check bool "write refused" false (answer |> member "ok" |> to_bool);
      check string "reports the workspace refusal"
        (Masc.Workspace.expected_workspace_error_message reason)
        (answer |> member "message" |> to_string))
      [ expected (base_path ^ "/foreign-root"), Masc.Workspace.Workspace_precondition_failed
      ; foreign_base, Masc.Workspace.Workspace_precondition_failed
      ; `Null, Masc.Workspace.Invalid_workspace_precondition ]) writes;
  check bool "refused post has no effect" true
    (Option.is_none (board_post_by_title "workspace guarded write"));
  (match Masc.Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok [comment] -> check string "refused comment has no effect" comment_id
       (Masc.Board.Comment_id.to_string comment.id)
   | Ok _ -> fail "refused comment changed the seed comment set"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match Masc.Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~post_id with
   | Ok None -> ()
   | Ok (Some _) -> fail "refused workspace changed the post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match Masc.Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~comment_id with
   | Ok None -> ()
   | Ok (Some _) -> fail "refused workspace changed the comment vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  List.iter (fun (path, status, fields) ->
    let actual, _ = post path current fields in
    check int (path ^ " accepts matching workspace") status actual) writes;
  (match Masc.Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~post_id with
   | Ok (Some Masc.Board.Up) -> ()
   | Ok (Some Masc.Board.Down) | Ok None -> fail "matching workspace did not store post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  match Masc.Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~comment_id with
  | Ok (Some Masc.Board.Up) -> ()
  | Ok (Some Masc.Board.Down) | Ok None -> fail "matching workspace did not store comment vote"
  | Error error -> fail (Masc.Board.show_board_error error)
;;

let test_board_post_route_preserves_publication_evidence () =
  with_authenticated_activity_router
    ~prefix:"board-post-publication-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let open Yojson.Safe.Util in
  let workspace masc_root = `Assoc
      [ "base_path", `String (Unix.realpath config.Masc.Workspace.base_path)
      ; "masc_root", `String masc_root ] in
  let current = workspace (Unix.realpath (Masc.Workspace.masc_dir config)) in
  let post ~expected_workspace title =
    dispatch_json ~router ~headers:admin_post ~path:"/api/v1/tools/masc_board_post"
      ~extra_headers:[] ~body:(Yojson.Safe.to_string (`Assoc
        [ "expected_workspace", expected_workspace
        ; "title", `String title
        ; "body", `String title
        ; "author", `String "forged-publication-author" ])) ()
  in
  let noop : Masc_board_handlers.Board_metrics_hooks.observer =
    { observe_persist_lock_acquire_sec = (fun _ -> ())
    ; observe_persist_lock_held_sec = (fun _ -> ())
    ; inc_dispatch_flusher_start_outcome = (fun () -> ()) }
  in
  let calls = ref 0 in
  let status, failed =
    Fun.protect ~finally:(fun () -> Masc_board_handlers.Board_metrics_hooks.set_observer noop)
      (fun () ->
        Masc_board_handlers.Board_metrics_hooks.set_observer
          { noop with observe_persist_lock_held_sec = (fun _ ->
              incr calls;
              if !calls = 1 then failwith "HTTP held observer failed") };
        post ~expected_workspace:current "committed before the HTTP observer fault")
  in
  check int "the actual held observer fault ran once" 1 !calls;
  check int "the post-effect failure remains an error response" 400 status;
  check bool "the response reports failure" false (failed |> member "ok" |> to_bool);
  let failed_result = failed |> member "result" in
  check string "the nested result keeps the failed disposition" "failed"
    (failed_result |> member "disposition" |> to_string);
  check string "the route keeps producer proof of publication" "proven_post_effect"
    (failed_result |> member "effect_disposition" |> to_string);
  let committed_id =
    failed_result |> member "data" |> member "committed_post_id" |> to_string in
  let committed = match Masc.Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:committed_id with
    | Ok post -> post
    | Error error -> fail (Masc.Board.show_board_error error) in
  check string "the error receipt identifies the actual committed body"
    "committed before the HTTP observer fault" committed.body;
  check string "publication uses the authenticated actor" admin_actor
    (Masc.Board.Agent_id.to_string committed.author);
  check int "the failed response still has one actual WAL row" 1
    (List.length (Fs_compat.load_jsonl (Masc.Board.persist_path (Masc.Board.global ()))));
  (* Keep this store alive: a reset would conceal persistence-mutex poison. *)
  let status, completed = post ~expected_workspace:current "later HTTP publication" in
  check int "the same real route accepts a later write" 201 status;
  check bool "the later route reports success" true
    (completed |> member "ok" |> to_bool);
  let completed_result = completed |> member "result" in
  check string "the success carries its canonical disposition" "completed"
    (completed_result |> member "disposition" |> to_string);
  let data = completed_result |> member "data" in
  let later_id = data |> member "id" |> to_string in
  check bool "the later response identifies a distinct actual post" false
    (String.equal committed_id later_id);
  check (list string) "success keeps the admitted unresolved names" []
    (data |> member "unresolved" |> to_list |> List.map to_string);
  (match Masc.Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:later_id with
   | Ok post ->
     check bool "structured success data leaves out the text it was sent" true
       (Yojson.Safe.equal (data |> member "body") `Null);
     check string "the stored post holds that text" "later HTTP publication" post.body;
     check string "structured success data identifies the stored author"
       (Masc.Board.Agent_id.to_string post.author)
       (data |> member "author" |> to_string)
   | Error error -> fail (Masc.Board.show_board_error error));
  let status, refused = post
      ~expected_workspace:(workspace (base_path ^ "/foreign-root"))
      "refused before publication" in
  check int "foreign workspace is refused" 400 status;
  check string "pre-call refusal retains canonical producer proof" "proven_pre_effect"
    (refused |> member "result" |> member "effect_disposition" |> to_string);
  check bool "pre-call refusal invents no committed receipt" true
    (match refused |> member "result" |> member "data" with
     | `Assoc fields -> not (List.mem_assoc "committed_post_id" fields)
     | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> true);
  check int "the refused request leaves exactly the two real posts" 2
    (List.length (Masc.Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ()));
  check int "the refused request appends no additional WAL row" 2
    (List.length (Fs_compat.load_jsonl (Masc.Board.persist_path (Masc.Board.global ()))))
;;

let test_board_write_routes_use_authenticated_actor () =
  with_authenticated_activity_router
    ~prefix:"board-write-http-actor-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker ~worker_actor ->
  with_board_store ~base_path
  @@ fun () ->
  let post_json ?(headers = admin_post) path fields =
    dispatch_json ~router ~headers ~path
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ]
      ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
  in
  let status, _ =
    post_json "/api/v1/tools/masc_board_post"
      [ "title", `String "canonical actor route test"
      ; "body", `String "the bearer owner writes this post"
      ; "author", `String "forged-body-actor"
      ]
  in
  check int "post accepted" 201 status;
  let post =
    match board_post_by_title "canonical actor route test" with
    | Some post -> post
    | None -> fail "board route did not create the post"
  in
  let post_id = Masc.Board.Post_id.to_string post.id in
  check string "post author" admin_actor
    (Masc.Board.Agent_id.to_string post.author);
  let status, _ =
    post_json "/api/v1/tools/masc_board_comment"
      [ "post_id", `String post_id
      ; "content", `String "canonical actor route comment"
      ; "author", `String "forged-body-actor"
      ]
  in
  check int "comment accepted" 201 status;
  let comment =
    match Masc.Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Ok comments ->
      (match
         List.find_opt
           (fun (comment : Masc.Board.comment) ->
              String.equal comment.content "canonical actor route comment")
           comments
       with
       | Some comment -> comment
       | None -> fail "board route did not create the comment")
    | Error error -> fail (Masc.Board.show_board_error error)
  in
  let comment_id = Masc.Board.Comment_id.to_string comment.id in
  check string "comment author" admin_actor
    (Masc.Board.Agent_id.to_string comment.author);
  (* Cast votes as [worker] on [admin_actor]'s post and comment because #61096
     rejects self-votes. *)
  let status, _ =
    post_json ~headers:worker "/api/v1/tools/masc_board_vote"
      [ "post_id", `String post_id
      ; "direction", `String "up"
      ; "voter", `String "forged-body-actor"
      ]
  in
  check int "post vote accepted" 200 status;
  let status, _ =
    post_json ~headers:worker "/api/v1/tools/masc_board_comment_vote"
      [ "comment_id", `String comment_id
      ; "direction", `String "down"
      ; "voter", `String "forged-body-actor"
      ]
  in
  check int "comment vote accepted" 200 status;
  (match
     Masc.Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:worker_actor ~post_id
   with
   | Ok (Some Masc.Board.Up) -> ()
   | Ok (Some Masc.Board.Down) | Ok None -> fail "canonical post vote was not stored"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc.Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:"forged-header-actor" ~post_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged header actor owns the post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc.Board_dispatch.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:"forged-body-actor" ~post_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged body actor owns the post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc.Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator
       ~voter:worker_actor
       ~comment_id
   with
   | Ok (Some Masc.Board.Down) -> ()
   | Ok (Some Masc.Board.Up) | Ok None -> fail "canonical comment vote was not stored"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc.Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator
       ~voter:"forged-header-actor"
       ~comment_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged header actor owns the comment vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc.Board_dispatch.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator
       ~voter:"forged-body-actor"
       ~comment_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged body actor owns the comment vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  let unauth_status, _ =
    dispatch_json ~router ~headers:[]
      ~path:"/api/v1/tools/masc_board_post"
      ~extra_headers:[ "X-Masc-Agent", "local-dashboard-actor" ]
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "title", `String "unauthenticated dashboard post"
              ; "body", `String "must be refused without a credential"
              ; "author", `String "forged-body-actor"
              ]))
      ()
  in
  check int "unauthenticated board post is refused" 401 unauth_status;
  check bool "refused unauthenticated post was not stored" true
    (Option.is_none (board_post_by_title "unauthenticated dashboard post"));
  let check_self_vote path key target ~cast ~read ~worker_vote =
    let direction = Masc.Board.Up in
    let refusal =
      match cast ~voter:admin_actor ~direction with
      | Error (Masc.Board.Validation_error _ as error) -> Board_tool_format.board_error_to_string error
      | Error error -> fail (Masc.Board.show_board_error error)
      | Ok _ -> failf "%s accepted an author vote" path
    in
    let status, answer = post_json path
        [ key, `String target; "direction", `String "up"; "voter", `String worker_actor ] in
    check int (path ^ " refuses the author") 400 status;
    check bool "refusal reported" false Yojson.Safe.Util.(answer |> member "ok" |> to_bool);
    check string "same refusal as the Board" refusal
      Yojson.Safe.Util.(answer |> member "message" |> to_string);
    let stored voter =
      match read ~voter with
      | Ok vote -> vote
      | Error error -> fail (Masc.Board.show_board_error error)
    in
    check bool "author has no vote" true (Option.is_none (stored admin_actor));
    check bool "peer vote unchanged" true (stored worker_actor = Some worker_vote)
  in
  let reader = Masc_board_handlers.Board_access.Operator in
  check_self_vote "/api/v1/tools/masc_board_vote" "post_id" post_id
    ~cast:(Masc.Board_dispatch.vote ~reader ~post_id)
    ~read:(Masc.Board_dispatch.current_vote_for_post ~reader ~post_id)
    ~worker_vote:Masc.Board.Up;
  check_self_vote "/api/v1/tools/masc_board_comment_vote" "comment_id" comment_id
    ~cast:(Masc.Board_dispatch.vote_comment ~reader ~comment_id)
    ~read:(Masc.Board_dispatch.current_vote_for_comment ~reader ~comment_id)
    ~worker_vote:Masc.Board.Down;
  let worker_status, _ =
    post_json ~headers:worker "/api/v1/tools/masc_board_post"
      [ "title", `String "worker PAT dashboard actor"
      ; "body", `String "worker PAT writes under its verified principal"
      ; "author", `String "forged-body-actor"
      ]
  in
  check int "worker PAT dashboard post accepted" 201 worker_status;
  let worker_post =
    match board_post_by_title "worker PAT dashboard actor" with
    | Some post -> post
    | None -> fail "worker PAT board route did not create the post"
  in
  check string "worker PAT actor comes from verified principal"
    worker_actor
    (Masc.Board.Agent_id.to_string worker_post.author)
;;

(* The Board list page is one projection for both transports, kept with its
   serialized bytes. A second read of an unchanged board takes the kept
   bytes. The board write hook drops every [board:list:] entry, so the read
   after it shows the write, and the route sends the page the projection
   keeps. *)
let page_titles (page : Yojson.Safe.t) =
  match page with
  | `Assoc fields ->
    (match List.assoc_opt "posts" fields with
     | Some (`List posts) ->
       List.filter_map
         (function
           | `Assoc post ->
             (match List.assoc_opt "title" post with
              | Some (`String title) -> Some title
              | Some _ | None -> None)
           | _ -> None)
         posts
       |> List.sort String.compare
     | Some _ | None -> fail "the page has no posts list")
  | _ -> fail "the page is not an object"
;;

(* The route and the projection share one kept page. The prepared-payload hook
   fires each time the cache fills an entry with serialized bytes, so the route
   read counts one only when it fills the kept entry, and a later read that
   reuses the entry counts none. Serializing again inside a response would not
   reach the hook. The route reads as the token's agent, so the projection is
   asked for the same reaction actor. This fixture clears the board event hook,
   so the write is followed by the invalidation that hook performs. *)
let test_board_list_route_and_projection_share_the_kept_page () =
  with_authenticated_activity_router
    ~prefix:"board-list-kept-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let post title =
    let status, _ =
      dispatch_json ~router ~headers:admin_post ~path:"/api/v1/tools/masc_board_post"
        ~extra_headers:[]
        ~body:
          (Yojson.Safe.to_string
             (`Assoc [ "title", `String title; "body", `String "a post the list shows" ]))
        ()
    in
    check int ("post accepted: " ^ title) 201 status
  in
  let path = "/api/v1/board?sort_by=recent" in
  (* The route reads as the credential's own reader. An Admin session is one
     person's, so since D1 that reader is [Workspace_member] of the credential's
     principal, not [Operator]; the projection has to ask as the same reader or it
     lands on a different cache entry. *)
  let reader =
    Masc_board_handlers.Board_access.Workspace_member
      { actor_id = admin_actor; owned_keeper_ids = [] }
  in
  let page ?(reaction_actor = Some admin_actor) ?(target = path) () =
    Server_board_list_http.payload ~reader ~config ~reaction_actor
      (Httpun.Request.create `GET target)
  in
  let route_titles () =
    let status, json =
      dispatch_json ~meth:"GET" ~router ~headers:admin_get ~path ~extra_headers:[] ~body:"" ()
    in
    check int "the route answers" 200 status;
    page_titles json
  in
  let prepared = ref 0 in
  let counting f =
    Dashboard_cache.For_testing.with_payload_prepared_hook (fun _ -> incr prepared) f
  in
  post "the first post";
  Dashboard_cache.invalidate_all ();
  check (list string) "a blank hearth is no filter" [ "the first post" ]
    (page_titles (page ~target:(path ^ "&hearth=") ()).Dashboard_cache.json);
  Dashboard_cache.invalidate_all ();
  let titles = counting route_titles in
  check (list string) "the route shows the post" [ "the first post" ] titles;
  check int "the route serializes the page it keeps" 1 !prepared;
  let kept = counting (fun () -> page ()) in
  check int "the projection answers from the route's entry" 1 !prepared;
  check (list string) "the projection holds the route's page" titles
    (page_titles kept.Dashboard_cache.json);
  ignore (counting route_titles);
  check int "a second route read serializes nothing" 1 !prepared;
  check bool "an unchanged board answers from the kept bytes" true
    (kept.Dashboard_cache.raw_json == (page ()).Dashboard_cache.raw_json);
  check bool "another reaction actor has its own entry" false
    (kept.Dashboard_cache.raw_json
     == (page ~reaction_actor:None ()).Dashboard_cache.raw_json);
  check bool "a query voter cannot replace the authenticated voter" true
    (kept.Dashboard_cache.raw_json
     == (page ~target:(path ^ "&voter=someone-else") ()).Dashboard_cache.raw_json);
  post "the second post";
  Server_dashboard_http_core_cache.invalidate_board_projections ();
  check (list string) "the read after the invalidation shows the write"
    [ "the first post"; "the second post" ]
    (page_titles (page ()).Dashboard_cache.json)
;;

let test_board_list_timeout_cannot_be_not_modified () =
  with_authenticated_activity_router
    ~prefix:"board-list-timeout-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  (* Publish a builder-produced result through the real cache API. This
     exact route entry includes both the workspace and authenticated actor;
     a key mismatch returns a normal Board page and fails the wire checks. *)
  let actor = admin_actor in
  (* An Admin session is a workspace member since D1, so the cache key names
     that member and its (empty) Keeper list instead of [operator]. *)
  let key = Printf.sprintf
    "board:list:member:%d:%s|keepers:0::%d:%s:-:recent:false:false:-:50:0:%d:%s:%d:%s"
    (String.length actor) actor
    (String.length config.Masc.Workspace.base_path) config.base_path
    (String.length actor) actor
    (String.length actor) actor in
  let read ?etag () =
    dispatch_response ~meth:"GET" ~router ~headers:admin_get
      ~path:"/api/v1/board?sort_by=recent"
      ~extra_headers:(match etag with None -> [] | Some value -> ["if-none-match", value])
      ~body:"" () in
  List.iter (fun detail ->
    Dashboard_cache.invalidate_all ();
    let envelope = `Assoc
      ["error", `String Dashboard_cache.timeout_error_code; "message", `String detail] in
    let payload = Dashboard_cache.get_or_compute_payload key ~ttl:3600.
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> envelope)) in
    check bool "the timeout is a computed builder result" true
      (payload.origin = Dashboard_cache.Computed);
    let status, body = read () in
    check int "first timeout read is 504" 504 status;
    check string "first timeout carries the cached bytes" payload.raw_json body;
    let status, body = read ~etag:payload.etag () in
    check int "matching timeout ETag remains 504" 504 status;
    check string "matching timeout still carries its evidence" payload.raw_json body)
    ["builder timeout"; String.make 9000 'x'];
  Dashboard_cache.invalidate_all ();
  let payload = Server_board_list_http.payload
    ~reader:
      (Masc_board_handlers.Board_access.Workspace_member
         { actor_id = actor; owned_keeper_ids = [] })
    ~config ~reaction_actor:(Some actor)
    (Httpun.Request.create `GET "/api/v1/board?sort_by=recent") in
  let status, body = read ~etag:payload.etag () in
  check int "a successful unchanged Board page is still 304" 304 status;
  check string "304 carries no body" "" body;
  Dashboard_cache.invalidate_all ()
;;

let test_board_http_typed_attachments () =
  with_authenticated_activity_router
    ~prefix:"board-http-attachments-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let post title extra =
    dispatch_json
      ~router
      ~headers:admin_post
      ~path:"/api/v1/tools/masc_board_post"
      ~extra_headers:[]
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              ([ "title", `String title
               ; "body", `String "Typed attachment route"
               ]
               @ extra)))
      ()
  in
  let image =
    `Assoc
      [ "kind", `String "image"
      ; "url", `String "https://cdn.example.test/image.png"
      ]
  in
  let status, _ = post "HTTP typed image" [ "attachments", `List [ image ] ] in
  check int "typed HTTPS image accepted" 201 status;
  let created =
    match board_post_by_title "HTTP typed image" with
    | Some post -> post
    | None -> fail "HTTP typed image was not stored"
  in
  let stored =
    Yojson.Safe.Util.
      (Option.value ~default:`Null created.meta_json |> member "attachments")
  in
  check bool "typed HTTPS image read back" true
    (Yojson.Safe.equal stored (`List [ image ]));
  let status, _ =
    post
      "HTTP unsafe URL"
      [ "attachments",
        `List
          [ `Assoc
              [ "kind", `String "image"
              ; "url", `String "javascript:alert(1)"
              ]
          ]
      ]
  in
  check int "HTTP unsafe URL rejected" 400 status;
  let status, _ =
    post
      "HTTP raw meta"
      [ "meta", `Assoc [ "attachments", `List [ image ] ] ]
  in
  check int "HTTP raw meta attachments rejected" 400 status;
  let status, _ =
    post
      "HTTP duplicate meta"
      [ "meta", `Assoc [ "source", `String "client" ]
      ; "meta", `Assoc [ "attachments", `List [ image ] ]
      ]
  in
  check int "HTTP duplicate meta rejected" 400 status;
  check bool "HTTP duplicate meta did not create a post" true
    (Option.is_none (board_post_by_title "HTTP duplicate meta"))

let test_sub_board_routes_use_authenticated_owner () =
  with_authenticated_activity_router
    ~prefix:"sub-board-http-owner-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let request ?(headers = admin_post) ?meth path fields =
    dispatch_json ?meth ~router ~headers ~path
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ]
      ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
  in
  let status, created =
    request "/api/v1/board/sub-boards"
      [ "slug", `String "canonical-owner"
      ; "name", `String "Canonical owner"
      ; "description", `String "created through the authenticated route"
      ; "members", `List []
      ]
  in
  let open Yojson.Safe.Util in
  check int "sub-board create accepted" 200 status;
  check string "sub-board owner" admin_actor
    (created |> member "owner" |> to_string);
  let sub_board_id = created |> member "id" |> to_string in
  let worker_put_status, _ =
    request ~headers:worker ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "name", `String "Worker cannot update" ]
  in
  check int "Worker PAT denied CanAdmin on sub-board PUT" 403 worker_put_status;
  let worker_delete_status, _ =
    request ~headers:worker ~meth:"DELETE" ("/api/v1/board/sub-boards/" ^ sub_board_id) []
  in
  check int "Worker PAT denied CanAdmin on sub-board DELETE" 403 worker_delete_status;
  let status, updated =
    request ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "name", `String "Canonical owner updated" ]
  in
  check int "canonical owner can update despite forged header" 200 status;
  check string "sub-board update applied" "Canonical owner updated"
    (updated |> member "name" |> to_string);
  let foreign =
    match
      Masc.Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator
        ~slug:"forged-header-owned"
        ~name:"Foreign owner"
        ~description:"must remain foreign"
        ~owner:"forged-header-actor"
        ~members:[]
        ()
    with
    | Ok sub_board -> sub_board
    | Error error -> fail (Board_tool.board_error_to_string error)
  in
  let foreign_id = Masc.Board.Sub_board_id.to_string foreign.id in
  let status, _ =
    request ~meth:"DELETE" ("/api/v1/board/sub-boards/" ^ foreign_id) []
  in
  check int "forged owner cannot delete a foreign sub-board" 403 status;
  (match Masc.Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:foreign_id with
   | Ok _ -> ()
   | Error error -> fail (Board_tool.board_error_to_string error));
  let status, deleted =
    request ~meth:"DELETE" ("/api/v1/board/sub-boards/" ^ sub_board_id) []
  in
  check int "canonical owner can delete despite forged header" 200 status;
  check bool "own sub-board deleted" true
    (deleted |> member "deleted" |> to_bool)
;;

(* An operator who asks for members-only with the wrong spelling gets a 400
   naming the accepted values, not an Open board; an update with an unknown
   value is a 400 that leaves the stored access alone. *)
let test_sub_board_routes_reject_unknown_access () =
  with_authenticated_activity_router
    ~prefix:"sub-board-http-access-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let request ?meth path fields =
    dispatch_json ?meth ~router ~headers:admin_post ~path ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
  in
  let open Yojson.Safe.Util in
  (* [check bool] on the substring reported only the label, so a regression in
     the error text arrived without the text itself. *)
  let assert_error_names_value body value =
    let error = body |> member "error" |> to_string in
    if not (String_util.contains_substring error value) then
      Alcotest.failf "error %S does not name %S" error value
  in
  let status, body =
    request "/api/v1/board/sub-boards"
      [ "slug", `String "wrong-case"
      ; "name", `String "Wrong case"
      ; "access", `String "Members_only"
      ]
  in
  check int "unknown access on create is 400" 400 status;
  assert_error_names_value body "members_only";
  check bool "no sub-board was created" true
    (Result.is_error
       (Masc.Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:"wrong-case"));
  let status, body =
    request "/api/v1/board/sub-boards"
      [ "slug", `String "numeric-access"
      ; "name", `String "Numeric"
      ; "access", `Int 1
      ]
  in
  check int "non-string access on create is 400" 400 status;
  assert_error_names_value body "open";
  let status, created =
    request "/api/v1/board/sub-boards"
      [ "slug", `String "members-board"
      ; "name", `String "Members"
      ; "access", `String "members_only"
      ]
  in
  check int "known access on create accepted" 200 status;
  check string "stored access" "members_only"
    (created |> member "access" |> to_string);
  let sub_board_id = created |> member "id" |> to_string in
  let status, body =
    request ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "access", `String "private" ]
  in
  check int "unknown access on update is 400" 400 status;
  assert_error_names_value body "owner_only";
  match Masc.Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id with
  | Error error -> fail (Board_tool.board_error_to_string error)
  | Ok sub_board ->
    check string "update left access unchanged" "members_only"
      (Masc.Board.sub_board_access_to_string sub_board.access)
;;

let test_sub_board_update_empty_members_clears_non_owners () =
  with_authenticated_activity_router
    ~prefix:"sub-board-http-empty-members-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let request ?meth path fields =
    dispatch_json ?meth ~router ~headers:admin_post ~path ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
  in
  let open Yojson.Safe.Util in
  let member_names_of_json json =
    json |> member "members" |> to_list |> List.map to_string |> List.sort String.compare
  in
  let expected_with_carol = List.sort String.compare [ admin_actor; "carol" ] in
  let status, created =
    request "/api/v1/board/sub-boards"
      [ "slug", `String "http-team-room"
      ; "name", `String "HTTP Team Room"
      ; "access", `String "members_only"
      ; "members", `List [ `String "carol" ]
      ]
  in
  check int "sub-board create with member returns 200" 200 status;
  check (list string) "created sub-board has owner and carol"
    expected_with_carol (member_names_of_json created);
  let sub_board_id = created |> member "id" |> to_string in
  let status, renamed =
    request ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "name", `String "HTTP Team Room Renamed" ]
  in
  check int "update omitting members returns 200" 200 status;
  check (list string) "omitting members preserves carol"
    expected_with_carol (member_names_of_json renamed);
  let status, cleared =
    request ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "members", `List [] ]
  in
  check int "update with members=[] returns 200" 200 status;
  check (list string) "members=[] response leaves owner only"
    [ admin_actor ] (member_names_of_json cleared);
  (match Masc.Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id with
   | Error error -> fail (Board_tool.board_error_to_string error)
   | Ok sub_board ->
     check (list string) "stored sub-board leaves owner only"
       [ admin_actor ]
       (List.map Masc.Board.Agent_id.to_string sub_board.members));
  let status, _ =
    request ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "members", `String "carol" ]
  in
  check int "string members returns 400" 400 status;
  let status, _ =
    request ~meth:"PUT" ("/api/v1/board/sub-boards/" ^ sub_board_id)
      [ "members", `List [ `Int 123 ] ]
  in
  check int "non-string members element returns 400" 400 status
;;

(* The HTTP update reads [description] with the same decoder as the MCP tool:
   omitted keeps it, [""] clears it, and a non-string is a 400. *)
let test_sub_board_update_description_keep_clear_reject () =
  with_authenticated_activity_router
    ~prefix:"sub-board-http-description-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let request ?meth path fields =
    dispatch_json ?meth ~router ~headers:admin_post ~path ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
  in
  let open Yojson.Safe.Util in
  let description_of json = json |> member "description" |> to_string in
  let status, created =
    request "/api/v1/board/sub-boards"
      [ "slug", `String "http-described-room"
      ; "name", `String "HTTP Described Room"
      ; "description", `String "original text"
      ]
  in
  check int "sub-board create returns 200" 200 status;
  let sub_board_id = created |> member "id" |> to_string in
  let path = "/api/v1/board/sub-boards/" ^ sub_board_id in
  let status, renamed =
    request ~meth:"PUT" path [ "name", `String "HTTP Described Room Renamed" ]
  in
  check int "update omitting description returns 200" 200 status;
  check string "omitted description is kept" "original text" (description_of renamed);
  let status, cleared = request ~meth:"PUT" path [ "description", `String "" ] in
  check int "update with empty description returns 200" 200 status;
  check string "empty description clears it" "" (description_of cleared);
  let status, _ = request ~meth:"PUT" path [ "description", `String "kept text" ] in
  check int "update with new description returns 200" 200 status;
  let status, _ = request ~meth:"PUT" path [ "description", `Int 5 ] in
  check int "non-string description returns 400" 400 status;
  match Masc.Board_dispatch.get_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id with
  | Error error -> fail (Board_tool.board_error_to_string error)
  | Ok sub_board ->
    check string "rejected update leaves description" "kept text" sub_board.description
;;

(* Multi-account RBAC covers sub-board reads: anonymous -> 401, Player/Service -> 403,
   Human Worker/Admin -> 200. *)
let test_sub_board_reads_require_auth () =
  with_authenticated_activity_router
    ~prefix:"sub-board-http-strict-read-"
  @@ fun ~fx ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_get ~admin_post:_ ~worker ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
  let service = Masc_test_rbac_fixture.service_headers fx.service_credential in
  let get headers path =
    dispatch_json ~meth:"GET" ~headers ~router ~path ~extra_headers:[] ~body:"" ()
  in
  (match
     Masc.Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug:"strict-read" ~name:"Strict"
       ~description:"" ~owner:admin_actor ~members:[] ()
   with
   | Ok _ -> ()
   | Error error -> fail (Board_tool.board_error_to_string error));
  List.iter
    (fun path ->
       let status, _ = get [] path in
       check int (path ^ " without a credential") 401 status;
       let status, _ = get player path in
       check int (path ^ " as Player") 403 status;
       let status, _ = get service path in
       check int (path ^ " as Service") 403 status;
       let status, _ = get worker path in
       check int (path ^ " as Worker") 200 status;
       let status, _ = get admin_get path in
       check int (path ^ " as Admin") 200 status)
    [ "/api/v1/board/sub-boards"; "/api/v1/board/sub-boards/strict-read" ]
;;

let test_board_context_inference_uses_current_owner_contract_and_actor () =
  init_runtime_default_for_tests ();
  with_authenticated_activity_router
    ~prefix:"board-context-inference-http-actor-"
  @@ fun ~fx ~base_path ~config ~state ~sw ~clock ~router ~admin_actor ~admin_get:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let keeper_name = "context-inference-target" in
  (* A Keeper the authz zone does not know has no default Runtime route, so
     the submit preflight refuses it before the queue. The server registers
     its operator Keepers in the zone; this fixture has no boot, so the test
     does it. *)
  Masc_test_rbac_fixture.register_operator_keeper fx keeper_name;
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  Fs_compat.save_file
    (Filename.concat keepers_dir (keeper_name ^ ".toml"))
    "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nnetwork_mode = \"inherit\"\ninstructions = \"Test context inference.\"\n";
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String keeper_name
           ; "trace_id", `String "trace-context-inference-target"
           ; "activation_mode", `String "manual"
           ])
    with
    | Ok meta -> meta
    | Error error -> fail error
  in
  (match Masc.Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error error -> fail error);
  ignore (Masc.Keeper_registry.register_offline ~base_path keeper_name meta);
  Eio.Switch.on_release sw (fun () ->
    Masc.Keeper_registry.For_testing.unregister ~base_path keeper_name);
  (match
     Masc.Keeper_owner_registry.install_from_store
       ~sw
       ~operation_runner:None
       config
   with
   | Ok _ -> ()
   | Error error ->
     fail (Masc.Keeper_owner_registry.install_error_to_string error));
  let post =
    match
      Masc.Board_dispatch.create_post
        ~author:keeper_name
        ~content:"Infer this post through the registered Keeper"
        ~post_kind:Masc.Board.Automation_post
        ()
    with
    | Ok post -> post
    | Error error -> fail (Masc.Board.Post_publication_failure.to_string error)
  in
  let submit () =
    dispatch_json ~router ~headers:admin_post
      ~path:"/api/v1/board/context-inference"
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ]
      ~body:
        (Yojson.Safe.to_string
           (`Assoc
              [ "post_id", `String (Masc.Board.Post_id.to_string post.id)
              ; "target_keeper", `String keeper_name
              ]))
      ()
  in
  let status, response = submit () in
  let repeated_status, repeated_response = submit () in
  let queued =
    match Masc.Keeper_owner_registry.list_queued_operations
            ~base_path ~keeper_name ~after_sequence:None ~limit:10 with
    | Ok operations -> operations
    | Error error -> fail (Masc.Keeper_owner_registry.command_error_to_string error)
  in
  let open Yojson.Safe.Util in
  (* Statuses first: a refused request leaves the queue empty, and only this
     message shows the refusal body. *)
  if status <> 202 || repeated_status <> 202
  then
    failf
      "context inference statuses %d/%d after %d durable admissions; submitters=%s; responses=%s / %s"
      status repeated_status (List.length queued)
      (String.concat "," (List.map (fun (operation : Keeper_chat_operation.t) ->
           operation.source |> member "submitted_by" |> to_string) queued))
      (Yojson.Safe.to_string response) (Yojson.Safe.to_string repeated_response);
  check int "each explicit request is durably admitted once" 2 (List.length queued);
  let repeated_id = repeated_response |> member "operation_id" |> to_string in
  check bool "separate requests have separate operation receipts" false
    (String.equal repeated_id (response |> member "operation_id" |> to_string));
  List.iter (fun (operation : Keeper_chat_operation.t) ->
    check string "both operations record the credential owner" admin_actor
      (operation.source |> member "submitted_by" |> to_string)) queued;
  check bool "repeated receipt identifies an actual queued operation" true
    (List.exists (fun (operation : Keeper_chat_operation.t) ->
       String.equal repeated_id (Keeper_chat_operation.Operation_id.to_string operation.operation_id)) queued);
  check string "resolved target keeper" keeper_name
    (response |> member "keeper_name" |> to_string);
  check string "current Owner state is projected" "queued"
    (response |> member "state" |> to_string);
  check bool "response uses only the operation id name" false
    (List.mem_assoc "request_id" (to_assoc response));
  check bool "response uses the operation state name" false
    (List.mem_assoc "status" (to_assoc response));
  let operation_id_raw = response |> member "operation_id" |> to_string in
  let operation_id =
    match Keeper_chat_operation.Operation_id.of_string operation_id_raw with
    | Ok operation_id -> operation_id
    | Error error -> fail error
  in
  let operation =
    match
      Masc.Keeper_owner_registry.exact_operation
        ~base_path
        ~keeper_name
        operation_id
    with
    | Ok (Some operation) -> operation
    | Ok None -> fail "context inference operation was not queued"
    | Error error ->
      fail (Masc.Keeper_owner_registry.command_error_to_string error)
  in
  check string "credential owner is the durable submitter" admin_actor
    (operation.source |> member "submitted_by" |> to_string);
  let keeper_ctx : _ Masc.Keeper_tool_surface.context =
    { config
    ; agent_name = admin_actor
    ; sw
    ; clock
    ; proc_mgr = state.Masc.Mcp_server.proc_mgr
    ; net = state.Masc.Mcp_server.net
    ; publication_recovery_provider =
        Masc.Mcp_server.publication_recovery_availability_provider state
    }
  in
  let message =
    match
      Masc.Keeper_invocation_contract.direct_message ~media_store:(Agent_core.History.Memory_store.create ())
        ~keeper_name ~prompt:"Shared submission contract" ~direct_reply:true
        ~channel:"" ~user_blocks:[] ~attachments:[] ()
    with
    | Ok message -> message
    | Error error -> fail (Masc.Keeper_invocation_contract.request_error_to_string error)
  in
  let submissions =
    [ "MCP message", 3, (fun () ->
        match Masc.Keeper_tool_surface.dispatch keeper_ctx ~name:"masc_keeper_msg"
                ~args:(`Assoc [ "name", `String keeper_name; "message", `String "MCP submission" ]) with
        | Some result -> result
        | None -> fail "masc_keeper_msg was not dispatched")
    ; "lane evidence adapter", 4, (fun () ->
        Masc.Keeper_tool_surface.dispatch_keeper_msg
          ~submitted_by:admin_actor keeper_ctx ~message)
    ]
  in
  List.iter
    (fun (label, queued_count, submit) ->
       let result = submit () in
       check bool (label ^ " accepted") true (Tool_result.is_success result);
       let data = Tool_result.data result in
       check string (label ^ " state") "queued" (data |> member "state" |> to_string);
       check int (label ^ " queued count") queued_count
         (data |> member "queued_count" |> to_int);
       check bool (label ^ " is a new operation") false (data |> member "existing" |> to_bool);
       let id =
         match Keeper_chat_operation.Operation_id.of_string
                 (data |> member "operation_id" |> to_string) with
         | Ok id -> id
         | Error error -> fail error
       in
       match Masc.Keeper_owner_registry.exact_operation ~base_path ~keeper_name id with
       | Ok (Some stored) ->
         check string (label ^ " durable submitter") admin_actor
           (stored.source |> member "submitted_by" |> to_string)
       | Ok None -> fail (label ^ " did not persist its operation")
       | Error error -> fail (Masc.Keeper_owner_registry.command_error_to_string error))
    submissions
;;

let test_dashboard_board_reaction_routes_registered () =
  with_router (fun router ->
    List.iter
      (fun (meth, path) ->
         let request = Httpun.Request.create meth path in
         match Http.Router.resolve router request with
         | `Matched { Http.Router.handler = Owner _; _ } -> ()
         | `Matched { Http.Router.handler = Serving _ | Ws _; _ } ->
           fail (Printf.sprintf "%s must be an Owner HTTP route" path)
         | `Method_not_allowed ->
           fail (Printf.sprintf "%s rejects its dashboard HTTP method" path)
         | `Not_found ->
           fail (Printf.sprintf "%s is not registered" path))
      dashboard_board_reaction_routes)

let test_board_reaction_catalog_uses_board_ssot () =
  match Server_board_reaction_http.catalog_json () with
  | `Assoc fields ->
    let actual =
      match List.assoc_opt "supported_reaction_emojis" fields with
      | Some (`List values) ->
        List.filter_map (function `String value -> Some value | _ -> None) values
      | Some _ | None -> fail "supported_reaction_emojis must be a JSON array"
    in
    check (list string) "catalog" Masc.Board.board_reaction_emojis actual
  | _ -> fail "reaction catalog must be a JSON object"

(* A board page asks about its rows together. What the answer has to hold is
   one entry per id the caller named, in the order it named them, so a caller
   can line the answer up against its rows without matching on anything. *)
let batch_target_ids json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "targets" fields with
     | Some (`List rows) ->
       List.map
         (function
           | `Assoc row ->
             (match List.assoc_opt "target_id" row with
              | Some (`String id) -> id
              | Some _ | None -> fail "each target must carry a string target_id")
           | _ -> fail "each target must be a JSON object")
         rows
     | Some _ | None -> fail "batch answer must carry a targets array")
  | _ -> fail "batch answer must be a JSON object"

let parsed_targets ids =
  match
    Server_board_reaction_http.targets_of_strings
      ~target_type:(Some "post")
      ~target_ids:(Some ids)
  with
  | Ok targets -> targets
  | Error _ -> fail (Printf.sprintf "targets_of_strings rejected %S" ids)

(* The projection reads the board store, which the parsing above does not: it
   wants an Eio context and a base path of its own. An empty store is enough
   here -- what is under test is that every id asked about comes back, in the
   order asked, whether or not the store had anything for it. *)
let test_board_reaction_batch_answers_every_id_asked_about () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path =
    Filename.concat
       (Filename.get_temp_dir_name ())
       (Printf.sprintf "masc-test-reaction-batch-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p base_path;
  with_board_store ~base_path (fun () ->
  let json =
    match Server_board_reaction_http.list_batch_json ~reader:Masc_board_handlers.Board_access.Operator
      ~actor:"tester"
      (parsed_targets "p-one,p-two,p-three") with
    | Ok json -> json
    | Error error -> fail (Yojson.Safe.to_string (Server_board_reaction_http.error_json error))
  in
  check
    (list string)
    "one entry per id, in the order asked"
    [ "p-one"; "p-two"; "p-three" ]
    (batch_target_ids json);
  match json with
  | `Assoc fields ->
    check
      bool
      "the emoji catalog rides along so a caller needs no second request"
      true
      (List.mem_assoc "supported_reaction_emojis" fields)
  | _ -> fail "batch answer must be a JSON object")

let test_board_reaction_batch_rejects_an_empty_or_oversized_list () =
  let rejected ids =
    match
      Server_board_reaction_http.targets_of_strings
        ~target_type:(Some "post")
        ~target_ids:ids
    with
    | Ok _ -> false
    | Error _ -> true
  in
  check bool "no ids at all" true (rejected (Some ""));
  check bool "only separators" true (rejected (Some " , , "));
  check bool "missing entirely" true (rejected None);
  check
    bool
    "more ids than a page can hold"
    true
    (rejected (Some (String.concat "," (List.init 501 (fun i -> Printf.sprintf "p-%d" i)))));
  check
    bool
    "a full page is answered"
    false
    (rejected (Some (String.concat "," (List.init 500 (fun i -> Printf.sprintf "p-%d" i)))))

let test_board_reaction_batch_rejects_an_unknown_target_type () =
  match
    Server_board_reaction_http.targets_of_strings
      ~target_type:(Some "planet")
      ~target_ids:(Some "p-one")
  with
  | Ok _ -> fail "an unknown target_type must not parse"
  | Error _ -> ()

let test_board_reaction_optional_auth_is_anonymous_only_without_header () =
  with_authenticated_activity_router
    ~prefix:"board-reaction-auth-none-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let status, _ =
    dispatch_json ~meth:"GET" ~router ~headers:[]
      ~path:"/api/v1/board/reactions?target_type=post&target_id=p-1"
      ~extra_headers:[] ~body:"" ()
  in
  check int "headerless reaction read requires a credential" 401 status

let test_board_reaction_optional_auth_rejects_invalid_header () =
  with_authenticated_activity_router
    ~prefix:"board-reaction-auth-invalid-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let status, _ =
    dispatch_json ~meth:"GET" ~router
      ~headers:[ "authorization", "Bearer invalid-board-reaction-token" ]
      ~path:"/api/v1/board/reactions?target_type=post&target_id=p-1"
      ~extra_headers:[] ~body:"" ()
  in
  check int "invalid bearer is unauthorized" 401 status

let test_board_reaction_optional_auth_rejects_invalid_internal_header () =
  with_authenticated_activity_router
    ~prefix:"board-reaction-auth-internal-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let status, _ =
    dispatch_json ~meth:"GET" ~router
      ~headers:[ "x-masc-internal-token", "invalid-internal-token" ]
      ~path:"/api/v1/board/reactions?target_type=post&target_id=p-1"
      ~extra_headers:[] ~body:"" ()
  in
  check int "invalid internal token is unauthorized" 401 status

let test_board_reaction_optional_auth_rejects_malformed_credentials () =
  with_authenticated_activity_router
    ~prefix:"board-reaction-auth-malformed-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  List.iter
    (fun (label, headers) ->
       let status, _ =
         dispatch_json ~meth:"GET" ~router ~headers
           ~path:"/api/v1/board/reactions?target_type=post&target_id=p-1"
           ~extra_headers:[] ~body:"" ()
       in
       check int (label ^ " is unauthorized") 401 status)
    [ "malformed Authorization", [ "authorization", "Basic not-a-bearer" ]
    ; "empty internal credential", [ "x-masc-internal-token", " " ]
    ]

let test_worker_can_vote_as_credential_owner () =
  with_authenticated_activity_router
    ~prefix:"board-reaction-auth-vote-"
  @@ fun ~fx ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get:_ ~admin_post:_ ~worker ~worker_actor ->
  with_board_store ~base_path @@ fun () ->
  let post =
    match
      Masc.Board_dispatch.create_post ~author:worker_actor ~content:"reaction target"
        ~post_kind:Masc.Board.Human_post ()
    with
    | Ok post -> post
    | Error error -> fail (Masc.Board.Post_publication_failure.to_string error)
  in
  let post_id = Masc.Board.Post_id.to_string post.id in
  let body =
    Yojson.Safe.to_string
      (`Assoc
         [ "target_type", `String "post"
         ; "target_id", `String post_id
         ; "emoji", `String "🚀"
         ])
  in
  let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
  let player_status, _ =
    dispatch_json ~meth:"POST" ~router ~headers:player ~path:"/api/v1/board/reactions"
      ~extra_headers:[] ~body ()
  in
  check int "Player lacks CanVote on reactions" 403 player_status;
  let status, response =
    dispatch_json ~meth:"POST" ~router ~headers:worker ~path:"/api/v1/board/reactions"
      ~extra_headers:[] ~body ()
  in
  check int "Worker PAT can react as credential owner" 200 status;
  let open Yojson.Safe.Util in
  check string "reaction attributed to authenticated Worker" worker_actor
    (response |> member "user_id" |> to_string);
  check bool "reaction toggle active" true
    (response |> member "reacted" |> to_bool);
  let summary = response |> member "summary" |> to_list in
  check bool "reaction recorded in summary for authenticated Worker" true
    (List.exists
       (fun row ->
          String.equal (row |> member "emoji" |> to_string) "🚀"
          && (row |> member "reacted" |> to_bool))
       summary)

let test_board_detail_defaults_to_latest_comments_with_older_pages () =
  with_authenticated_activity_router
    ~prefix:"board-detail-pages-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_get ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path
  @@ fun () ->
  let post =
    match
      Masc.Board_dispatch.create_post
        ~author:"page-author" ~content:"pinned current state"
        ~post_kind:Masc.Board.Human_post ()
    with
    | Ok post -> post
    | Error error -> fail (Masc.Board.Post_publication_failure.to_string error)
  in
  let post_id = Masc.Board.Post_id.to_string post.id in
  for n = 1 to 25 do
    match
      Masc.Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
        ~post_id ~author:"page-author"
        ~content:(Printf.sprintf "comment %02d" n) ()
    with
    | Ok _ -> ()
    | Error error -> fail (Board_tool.board_error_to_string error)
  done;
  let read suffix =
    dispatch_json ~meth:"GET" ~router ~headers:admin_get
      ~path:("/api/v1/board/" ^ post_id ^ "?format=flat" ^ suffix)
      ~extra_headers:[] ~body:"" ()
  in
  let open Yojson.Safe.Util in
  let comments json = json |> member "comments" |> to_list in
  let content comment = comment |> member "content" |> to_string in
  let position json key =
    json |> member "comment_page" |> member key |> to_int
  in
  let status, latest = read "" in
  check int "default status" 200 status;
  check string "post body travels with latest page" "pinned current state"
    (latest |> member "body" |> to_string);
  check int "default reads exactly 20" 20 (List.length (comments latest));
  check string "first latest comment" "comment 06"
    (content (List.hd (comments latest)));
  check string "last latest comment" "comment 25"
    (content (List.hd (List.rev (comments latest))));
  check int "default page offset" 5 (position latest "offset");
  check int "total comment count" 25 (position latest "total");
  let status, oldest = read "&comment_offset=0" in
  check int "oldest page status" 200 status;
  check int "oldest page size" 20 (List.length (comments oldest));
  check string "explicit zero reads oldest" "comment 01"
    (content (List.hd (comments oldest)));
  check int "forward offset" 20 (position oldest "next_offset");
  let status, final_page = read "&comment_offset=20" in
  check int "final page status" 200 status;
  check int "final page size" 5 (List.length (comments final_page));
  check string "final page starts at 21" "comment 21"
    (content (List.hd (comments final_page)));
  let status, empty_end = read "&comment_offset=25" in
  check int "end offset is a page" 200 status;
  check int "end offset has no comments" 0 (List.length (comments empty_end));
  List.iter
    (fun suffix ->
      let status, _ = read suffix in
      check int ("bad page rejected: " ^ suffix) 400 status)
    [ "&comment_offset=26"; "&comment_offset=nope"; "&comment_limit=0" ]
;;

let test_direct_board_http_readership_and_cache () =
  let open Masc in
  with_authenticated_activity_router
    ~prefix:"board-direct-http-"
  @@ fun ~fx ~base_path ~config:_ ~state:_ ~sw ~clock ~router ~admin_actor ~admin_get ~admin_post:_ ~worker:recipient ~worker_actor ->
  let recipient_lookup = Recipient_lookup.make (fun candidate ->
    Ok (Result.to_option
      (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate)))) in
  with_board_store ~recipient_lookup ~base_path @@ fun () ->
  let router = Server_routes_http_routes_dashboard.add_routes ~sw ~clock router in
  let outsider =
    admit_extra_worker_pat
      fx
      ~invite_id:"invite-fixture-outsider"
      ~user_id:"user-fixture-outsider"
      ~namespace:"ns-fixture-outsider"
      ~sub:"fixture-outsider-sub"
  in
  let create ~title ~body ~visibility =
    (* The Direct post is authored by the recipient, not by the Admin whose session
       reads the list. An author always reads their own Direct post, so an
       Admin-authored one would still be returned and the assertion below would
       be asking for something the design never promised. *)
    match Board_dispatch.create_post ~author:worker_actor ~content:body
        ~title ~body ~visibility ~hearth:title ~post_kind:Board.Human_post () with
    | Ok post -> post
    | Error error -> fail (Board.Post_publication_failure.to_string error)
  in
  let public = create ~title:"public older post" ~body:"public body" ~visibility:Board.Public in
  let direct =
    create
      ~title:"private latest post"
      ~body:("@" ^ worker_actor ^ " private body")
      ~visibility:Board.Direct
  in
  let public_id = Board.Post_id.to_string public.id in
  let post_id = Board.Post_id.to_string direct.id in
  let get ?(extra_headers = []) headers path =
    dispatch_json ~meth:"GET" ~router ~headers ~path ~extra_headers ~body:"" ()
  in
  Dashboard_cache.invalidate_all ();
  let _, operator_page = get admin_get "/api/v1/board?sort_by=recent" in
  check (list string)
    "an Admin session no longer reads another person's Direct post"
    ["public older post"] (page_titles operator_page);
  let _, outsider_page =
    get outsider ("/api/v1/board?sort_by=recent&limit=1&voter=" ^ worker_actor)
  in
  check (list string) "filter before the page limit and ignore forged voter"
    ["public older post"] (page_titles outsider_page);
  let _, recipient_page = get recipient "/api/v1/board?sort_by=recent" in
  check (list string) "recipient reads the recorded Direct target"
    ["private latest post"; "public older post"] (page_titles recipient_page);
  let status, _ = get outsider ("/api/v1/board/" ^ post_id ^ "?voter=" ^ worker_actor) in
  check int "non-reader detail is absent" 404 status;
  let status, _ = get recipient ("/api/v1/board/" ^ post_id) in
  check int "recipient detail exists" 200 status;
  let _, operator_dashboard = get admin_get "/api/v1/dashboard/board?sort_by=recent" in
  check int "Admin dashboard excludes a Direct post addressed to someone else" 1
    (List.length (page_titles operator_dashboard));
  let _, outsider_dashboard = get outsider "/api/v1/dashboard/board?sort_by=recent" in
  check (list string) "dashboard cache is separated by reader"
    ["public older post"] (page_titles outsider_dashboard);
  let open Yojson.Safe.Util in
  let hearth_names json = json |> member "hearths" |> to_list
      |> List.map (fun row -> row |> member "name" |> to_string)
      |> List.sort String.compare in
  let _, operator_hearths = get admin_get "/api/v1/board/hearths" in
  check (list string)
    "an Admin session seeds hearths without another person's Direct name"
    ["public older post"] (hearth_names operator_hearths);
  (* The narrowing must not close the Admin's own deliveries: a Direct post
     addressed to the Admin's own Board id stays readable to it. *)
  let _own_direct =
    create ~title:"operator own private post"
      ~body:("@" ^ admin_actor ^ " own private body") ~visibility:Board.Direct
  in
  Dashboard_cache.invalidate_all ();
  let _, own_page = get admin_get "/api/v1/board?sort_by=recent" in
  check (list string) "an Admin session keeps reading its own Direct post"
    ["operator own private post"; "public older post"] (page_titles own_page);
  let _, outsider_hearths = get outsider "/api/v1/board/hearths" in
  check (list string) "hearth cache does not expose another reader's private name"
    ["public older post"] (hearth_names outsider_hearths);
  let _, recipient_hearths = get recipient "/api/v1/board/hearths" in
  (* The recipient authored the Admin's own Direct post above, so its hearth is
     one of the names the recipient may read. *)
  check (list string) "recipient's hearth cache retains the Direct hearth"
    ["operator own private post"; "private latest post"; "public older post"]
    (hearth_names recipient_hearths);
  check int "dashboard total excludes unreadable posts" 1
    (outsider_dashboard |> member "total" |> to_int);
  let status, _ = dispatch_json ~router ~headers:outsider
      ~path:"/api/v1/tools/masc_board_comment" ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc ["post_id", `String post_id;
        "content", `String "a non-reader must not write through the private id"])) () in
  check int "non-reader cannot use a write as an existence probe" 400 status;
  (match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok comments -> check int "refused private comment has no effect" 0 (List.length comments)
   | Error error -> fail (Board.show_board_error error));
  (match Board_dispatch.toggle_reaction ~reader:Masc_board_handlers.Board_access.Operator
      ~target_type:Board.Reaction_post ~target_id:post_id
      ~user_id:worker_actor ~emoji:"🚀" with
   | Ok _ -> ()
   | Error error -> fail (Board.show_board_error error));
  let _, recipient_reactions = get recipient
      ("/api/v1/board/reactions/batch?target_type=post&target_ids=" ^ post_id) in
  check bool "the recipient sees the stored Direct reaction" true
    (recipient_reactions |> member "targets" |> to_list
     |> List.exists (fun row -> row |> member "reactions" |> to_list <> []));
  let status, reaction_page = get outsider
      ("/api/v1/board/reactions/batch?target_type=post&target_ids=" ^ public_id ^ "," ^ post_id) in
  check int "mixed reaction batch remains readable" 200 status;
  check bool "unreadable target contributes no reaction details" true
    (reaction_page |> member "targets" |> to_list
     |> List.for_all (fun row ->
          row |> member "target_id" |> to_string <> post_id
          || row |> member "reactions" |> to_list = []));
  (* Forged identity headers and query parameters cannot override verified principal readership. *)
  let _, forged_list =
    get
      ~extra_headers:[ "X-Masc-Agent", worker_actor ]
      outsider
      ("/api/v1/board?sort_by=recent&voter=" ^ worker_actor)
  in
  check (list string) "forged X-Masc-Agent cannot read another member's Direct post"
    ["public older post"] (page_titles forged_list);
  let forged_detail_status, _ =
    get
      ~extra_headers:[ "X-Masc-Agent", worker_actor ]
      outsider
      ("/api/v1/board/" ^ post_id)
  in
  check int "forged X-Masc-Agent cannot open Direct post detail" 404 forged_detail_status;
  Dashboard_cache.invalidate_all ()
;;

let () =
  run
    "board_rest_routes"
    [ ( "dashboard bridge"
      , [ test_case "Direct HTTP readership, pagination and cache isolation" `Quick
            test_direct_board_http_readership_and_cache
        ; test_case
            "Board detail defaults to latest 20 and pages older comments"
            `Quick
            test_board_detail_defaults_to_latest_comments_with_older_pages
        ; test_case
            "dashboard board tool routes registered"
            `Quick
            test_dashboard_board_routes_registered
        ; test_case
            "no /api/v1/tools/* route drift"
            `Quick
            test_no_tools_route_drift
        ; test_case "schedule create actor comes from auth" `Quick
            test_schedule_create_actor_comes_from_auth
        ; test_case "Lane action schedule routes record the operator" `Quick
            test_lane_act_schedule_routes_record_the_operator
        ; test_case "schedule create with unreadable credential answers 503" `Quick
            test_schedule_create_with_unreadable_credential_answers_503
        ; test_case "a worker credential cancelling is not the operator" `Quick
            test_schedule_cancel_with_a_worker_credential_is_not_the_operator
        ; test_case "schedule cancel actor comes from auth" `Quick
            test_schedule_cancel_actor_is_the_authenticated_caller
        ; test_case "goal transition actor comes from auth" `Quick
            test_goal_transition_uses_authenticated_actor
        ; test_case "board write actors come from auth" `Quick
            test_board_write_routes_use_authenticated_actor
        ; test_case "Board writes bind the receiving workspace" `Quick
            test_board_write_routes_reject_foreign_workspace
        ; test_case "Board post HTTP keeps publication proof and structured receipt" `Quick
            test_board_post_route_preserves_publication_evidence
        ; test_case "Dashboard deletion preserves pending and refused outcomes" `Quick
            test_dashboard_delete_preserves_applied_pending_and_refused
        ; test_case "the Board list route and projection share the kept page" `Quick
            test_board_list_route_and_projection_share_the_kept_page
        ; test_case "a Board timeout cannot become a conditional 304" `Quick
            test_board_list_timeout_cannot_be_not_modified
        ; test_case "HTTP Board attachments use typed input" `Quick
            test_board_http_typed_attachments
        ; test_case "sub-board owner comes from auth" `Quick
            test_sub_board_routes_use_authenticated_owner
        ; test_case "sub-board unknown access is a 400" `Quick
            test_sub_board_routes_reject_unknown_access
        ; test_case "sub-board update with empty members clears non-owners" `Quick
            test_sub_board_update_empty_members_clears_non_owners
        ; test_case "sub-board update keeps, clears and rejects the description" `Quick
            test_sub_board_update_description_keep_clear_reject
        ; test_case "sub-board reads need a credential" `Quick
            test_sub_board_reads_require_auth
        ; test_case "context inference uses typed Owner receipt and authenticated actor" `Quick
            test_board_context_inference_uses_current_owner_contract_and_actor
        ; test_case
            "dashboard board reaction routes registered"
            `Quick
            test_dashboard_board_reaction_routes_registered
        ; test_case
            "reaction catalog uses Board SSOT"
            `Quick
            test_board_reaction_catalog_uses_board_ssot
        ; test_case
            "optional reaction auth is anonymous only without header"
            `Quick
            test_board_reaction_optional_auth_is_anonymous_only_without_header
        ; test_case
            "optional reaction auth rejects invalid header"
            `Quick
            test_board_reaction_optional_auth_rejects_invalid_header
        ; test_case
            "optional reaction auth rejects invalid internal header"
            `Quick
            test_board_reaction_optional_auth_rejects_invalid_internal_header
        ; test_case
            "optional reaction auth rejects malformed credentials"
            `Quick
            test_board_reaction_optional_auth_rejects_malformed_credentials
        ; test_case
            "worker can vote as credential owner"
            `Quick
            test_worker_can_vote_as_credential_owner
        ; test_case
            "reaction batch answers every id asked about"
            `Quick
            test_board_reaction_batch_answers_every_id_asked_about
        ; test_case
            "reaction batch rejects an empty or oversized list"
            `Quick
            test_board_reaction_batch_rejects_an_empty_or_oversized_list
        ; test_case
            "dashboard task delete rejects invalid task_id without writing receipt"
            `Quick
            test_dashboard_task_delete_rejects_invalid_task_id
        ; test_case
            "reaction batch rejects an unknown target type"
            `Quick
            test_board_reaction_batch_rejects_an_unknown_target_type
        ] )
    ]
