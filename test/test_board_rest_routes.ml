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

    All [/api/v1/tools/*] routes are registered by this one module. *)

open Alcotest

module Http = Masc.Http_server_eio
(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

let () = Mirage_crypto_rng_unix.use_default ()
let () = Masc.Server_startup_state.mark_state_ready ()

(* The routes check a body against the schema the tool is registered with. *)
let () = Masc_test_deps.init_unified_tool_registry ()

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
   pair, which a credential holder calls directly. *)
let dashboard_board_tool_routes =
  [ "/api/v1/tools/masc_board_vote"
  ; "/api/v1/tools/masc_board_post"
  ; "/api/v1/tools/masc_board_comment"
  ; "/api/v1/tools/masc_board_comment_vote"
  ; "/api/v1/tools/masc_goal_transition"
  ; "/api/v1/tools/masc_schedule_create"
  ; "/api/v1/tools/masc_schedule_note_add"
  ; "/api/v1/tools/masc_schedule_update"
  ; "/api/v1/tools/masc_schedule_lane_act_create"
  ; "/api/v1/tools/masc_schedule_lane_act_update"
  ; "/api/v1/tools/masc_schedule_cancel"
  ]

(* [add_routes] only registers closures — no fiber is spawned. *)
let with_router f =
  Eio_main.run (fun _env ->
    f (Server_routes_http_routes_activity.add_routes (Http.Router.create ())))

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
      Fs_compat.remove_tree base_path)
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
       let admin_post =
         Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
       in
       let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
       let router =
         Server_routes_http_routes_activity.add_routes (Http.Router.create ())
       in
       f
         ~fx
         ~base_path
         ~config
         ~state
         ~sw
         ~clock:(Eio.Stdenv.clock env)
         ~router
         ~admin_actor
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

let test_schedule_note_keeps_the_http_author () =
  with_authenticated_activity_router ~prefix:"schedule-note-http-actor-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor
         ~admin_post ~worker ~worker_actor ->
  let author : Schedule_domain.actor =
    { id = admin_actor; kind = Schedule_domain.Human_operator; display_name = None }
  in
  let schedule =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0 ~requested_at:100.0
        ~requested_by:author ~scheduled_by:author ~due_at:200.0
        ~payload:(`Assoc
          [ "kind", `String "consumer.note"; "body", `Assoc [ "text", `String "review" ] ])
        ~source:Schedule_domain.Operator_request ()
    with
    | Ok row -> row
    | Error err -> fail (Schedule_service.service_error_to_string err)
  in
  let schedule_id = schedule.schedule_id and submission_id = Random_id.uuid_v7 () in
  let post headers instance =
    let body =
      Yojson.Safe.to_string
        (`Assoc
           [ "schedule_id", `String schedule_id
           ; "expected_schedule_instance_id", `String instance
           ; "submission_id", `String submission_id
           ; "body", `String "Count again"
           ])
    in
    dispatch_json ~router ~headers ~path:"/api/v1/tools/masc_schedule_note_add"
      ~extra_headers:[] ~body ()
  in
  let open Yojson.Safe.Util in
  let stale_status, stale = post admin_post "another-definition" in
  check int "different definition refused" 400 stale_status;
  check bool "refusal does not acknowledge a submission" true (member "submission_id" stale = `Null);
  check string "no write began" "proven_pre_effect"
    (stale |> member "result" |> member "effect_disposition" |> to_string);
  let save headers =
    let status, reply = post headers schedule.schedule_instance_id in
    check int "read the note receipt" 200 status;
    check bool "note confirmed" true (reply |> member "ok" |> to_bool);
    check string "private receipt for this submission" submission_id
      (reply |> member "submission_id" |> to_string);
    let result = member "result" reply in
    check string "the completed operation" "completed" (member "disposition" result |> to_string);
    check string "the note tool" "masc_schedule_note_add" (member "tool_name" result |> to_string);
    let data = member "data" result in
    check string "the definition the store checked" schedule.schedule_instance_id
      (data |> member "schedule_instance_id" |> to_string);
    check bool "the shared tool result has no retry key" true (member "submission_id" data = `Null);
    let note = member "note" data in
    check bool "the note does not disclose a retry key" true (member "submission_id" note = `Null);
    note
  in
  let original = save admin_post in
  check bool "retry returns the original record" true (original = save admin_post);
  let other = save worker in
  let id json = member "note_id" json |> to_string in
  check bool "the same number belongs to each author separately" false
    (String.equal (id original) (id other));
  match Schedule_store.read_notes_for_schedule config ~schedule_id with
  | [ first; second ] ->
    check string "operator identity" admin_actor first.author_id;
    check bool "human author" true (first.author_kind = Schedule_domain.Human_operator);
    check string "worker identity" worker_actor second.author_id;
    check bool "agent author" true (second.author_kind = Schedule_domain.Automated_actor);
    check bool "operator receipt matches storage" true
      (Schedule_domain.schedule_note_to_yojson first = original);
    check bool "worker receipt matches storage" true
      (Schedule_domain.schedule_note_to_yojson second = other)
  | rows -> failf "expected two independent notes, got %d" (List.length rows)
;;

let test_schedule_cancel_actor_is_the_authenticated_caller () =
  with_authenticated_activity_router
    ~prefix:"schedule-cancel-http-actor-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker:_ ~worker_actor:_ ->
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
  let status, _ =
    dispatch_json ~router ~headers:admin_post
      ~path:"/api/v1/tools/masc_schedule_cancel"
      ~extra_headers:[ "X-Masc-Agent", "forged-header-actor" ] ~body:forged ()
  in
  let open Yojson.Safe.Util in
  check int "a body naming another actor is refused" 400 status;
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
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post:_ ~worker ~worker_actor:_ ->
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
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker:_ ~worker_actor:_ ->
  let body ?(keeper = "http-keeper") ?(due = ("due_in_sec", `Int 3600)) extra =
    `Assoc
      ([ "schedule_id", `String "sched-http-create"
       ; "keeper_name", `String keeper
       ; "message", `String "wake"
       ; due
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
  let forged_status, forged =
    post (body [ "scheduled_by_id", `String "forged-body-actor" ])
  in
  check int "a body naming an actor is refused" 400 forged_status;
  let status, past = post (body ~due:("due_at_iso", `String "2001-01-01T00:00:00Z") []) in
  check int "a past creation is refused" 400 status;
  let check_failure expected reply =
    let open Yojson.Safe.Util in
    check bool "creation failed" false (reply |> member "ok" |> to_bool);
    check string "failure data" "error" (reply |> member "data" |> member "status" |> to_string);
    let receipt = member "schedule_creation" reply in
    check string "the schedule" "sched-http-create" (receipt |> member "schedule_id" |> to_string);
    check string "the tool" "masc_schedule_create" (receipt |> member "tool_name" |> to_string);
    check string "admission" expected (receipt |> member "effect_disposition" |> to_string)
  in
  check_failure "proven_pre_effect" forged;
  check_failure "proven_pre_effect" past;
  let status, invalid_name = post (body ~keeper:"Porter" []) in
  check int "an invalid Keeper spelling is refused" 400 status;
  check_failure "proven_pre_effect" invalid_name;
  let status, ambiguous = post (body [ "schedule_id", `String "other"; "unknown", `Int 1 ]) in
  check int "ambiguous draft is refused" 400 status;
  check bool "the server does not guess the id" true
    (Yojson.Safe.Util.member "schedule_creation" ambiguous = `Null);
  check int "no refused draft reached the ledger" 0
    (List.length (Schedule_store.read_state config).schedules);
  let status, _ = post (body []) in
  check int "create accepted" 201 status;
  let status, duplicate = post (body []) in
  check int "duplicate is also HTTP 400" 400 status;
  check_failure "effect_outcome_unknown" duplicate;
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
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker:_ ~worker_actor:_ ->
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
  @@ fun ~fx ~base_path:_ ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post ~worker:_ ~worker_actor:_ ->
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
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker:_ ~worker_actor:_ ->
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
  let status, receipt = post_with_workspace current in
  check int "goal transition accepted in its own workspace" 200 status;
  let check_drop ~noop receipt =
    let open Yojson.Safe.Util in
    let tool = member "result" receipt in
    let data = member "data" tool in
    check string "the completed transition names its tool" "masc_goal_transition"
      (member "tool_name" tool |> to_string);
    check string "the transition has completed" "completed" (member "disposition" tool |> to_string);
    check bool "repeated drops are distinguishable" noop (member "noop" data |> to_bool);
    check string "the receipt names the same goal" goal.id (member "goal_id" data |> to_string);
    check string "the store kept the original reason" "route actor audit"
      (member "goal" data |> member "last_review_note" |> to_string);
    check bool "the outbox answered" true
      (List.mem (member "effect_delivery" data |> member "status" |> to_string) ["delivered"; "deferred"])
  in
  check_drop ~noop:false receipt;
  let again, receipt = post (["expected_workspace", current; "note", `String "different reason"]
                              @ List.remove_assoc "note" fields) in
  check int "a repeated drop reads the saved row" 200 again;
  check_drop ~noop:true receipt;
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
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post ~worker ~worker_actor:_ ->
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
  match Masc.Workspace.read_backlog_r config with
  | Ok backlog ->
    check int "rejected task deletes record no receipt" 0
      (List.length backlog.task_deletion_receipts)
  | Error message -> fail ("read_backlog_r failed after invalid delete: " ^ message)
;;

let test_dashboard_task_delete_checks_the_selected_workspace () =
  with_authenticated_activity_router ~prefix:"task-delete-scope-"
  @@ fun ~fx:_ ~base_path:_ ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post ~worker:_ ~worker_actor:_ ->
  let router = Server_dashboard_http_delete_actions.add_delete_action_routes router in
  let post fields =
    dispatch_json ~router ~headers:admin_post ~path:"/api/v1/dashboard/tasks/delete"
      ~extra_headers:[] ~body:(Yojson.Safe.to_string (`Assoc fields)) () in
  let created = Masc_test_deps.add_task config ~title:"selected" ~priority:3 ~description:"workspace check" in
  let backlog () = Result.get_ok (Masc.Workspace.read_backlog_r config) in
  let before = backlog () in
  let id = created.task_id in
  let address = "task_id", `String id in
  let base = Unix.realpath config.Masc.Workspace.base_path
  and root = Unix.realpath (Masc.Workspace.masc_dir config) in
  let workspace path = `Assoc ["base_path",`String path; "masc_root",`String root] in
  let current = "expected_workspace", workspace base in
  List.iter (fun (fields, expected) ->
      let status, _ = post fields in
      check int "refused before mutation" expected status;
      check bool "task and deletion history unchanged" true (backlog () = before))
    [ [address; "task_id", `String "other"], 400;
      [address; current; current], 400;
      [address; "expected_workspace", `Null], 400;
      [address; "expected_workspace", workspace (base ^ "-other")], 409 ];
  let open Yojson.Safe.Util in
  let check_receipt expected =
    let code, reply = post [current; address] in
    check int "accepted" 200 code;
    check string "operation" expected (reply |> member "status" |> to_string);
    check string "target" id (reply |> member "task_id" |> to_string);
    check bool "checked roots" true (Yojson.Safe.equal (workspace base) (member "workspace" reply));
    check bool "no task remains" true (reply |> member "task_deleted" |> to_bool);
    check bool "cleanup complete" true (reply |> member "ok" |> to_bool);
    check int "one durable deletion" 1 (List.length (backlog ()).task_deletion_receipts)
  in
  check_receipt "deleted";
  check int "task actually gone" 0 (List.length (backlog ()).tasks);
  check_receipt "already_absent";
  let code, legacy = post [address] in
  check int "older callers can still finish cleanup" 200 code;
  check bool "no workspace acknowledgement without a precondition" false (List.mem_assoc "workspace" (to_assoc legacy))
;;

let test_board_pin_receipt () =
  with_authenticated_activity_router
    ~prefix:"board-pin-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post ~worker:_ ~worker_actor:_ ->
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
  let pinned_id = create "pin receipt" in
  let pin fields =
    dispatch_json ~router ~headers:admin_post ~path:"/api/v1/dashboard/board/pin"
      ~extra_headers:[]
      ~body:(Yojson.Safe.to_string (`Assoc (("post_id", `String pinned_id) :: fields))) () in
  let is_pinned () =
    match Masc.Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id:pinned_id with
    | Ok post -> post.pinned
    | Error error -> fail (Masc.Board.show_board_error error)
  in
  List.iter (fun input ->
    let status, _ = pin input in
    check int "malformed pin request" 400 status;
    check bool "invalid input never pins" false (is_pinned ()))
    [ ["pinned", `Null]; ["pinned", `String "true"];
      ["pinned", `Bool true; "pinned", `Bool false] ];
  List.iter (fun (fields, expected) ->
    let status, receipt = pin fields in
    check int "pin response" 200 status;
    check bool "pin receipt matches the stored post state" true
      (is_pinned () = expected &&
       Yojson.Safe.Util.member "post_id" receipt = `String pinned_id &&
       Yojson.Safe.Util.member "pinned" receipt = `Bool expected))
    [ [], true; ["pinned", `Bool false], false ]
;;

let test_dashboard_delete_preserves_applied_pending_and_refused () =
  with_authenticated_activity_router
    ~prefix:"board-delete-persistence-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post ~worker:_ ~worker_actor:_ ->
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
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker ~worker_actor:_ ->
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
  (match Masc_test_deps.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~post_id with
   | Ok None -> ()
   | Ok (Some _) -> fail "refused workspace changed the post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match Masc_test_deps.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~comment_id with
   | Ok None -> ()
   | Ok (Some _) -> fail "refused workspace changed the comment vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  List.iter (fun (endpoint, status, fields) ->
    let actual, response = post endpoint current fields in
    check int (endpoint ^ " accepts matching workspace") status actual;
    let open Yojson.Safe.Util in
    let result = member "result" response in
    check string "successful handler completed" "completed"
      (member "disposition" result |> to_string);
    let data = member "data" result in
    match member "tool_name" result |> to_string with
    | "masc_board_post" ->
        let saved = match board_post_by_title "workspace guarded write" with
          | Some post -> post | None -> fail "post not stored" in
        check string "returned post" (Masc.Board.Post_id.to_string saved.id)
          (member "id" data |> to_string);
        check string "digest describes the committed body" (Agent_core_sha256.hex saved.body)
          (member "body_sha256" data |> to_string)
    | "masc_board_comment" ->
        check string "returned comment target" post_id (member "post_id" data |> to_string);
        check string "digest describes submitted comment" (Agent_core_sha256.hex "guarded comment")
          (member "content_sha256" data |> to_string)
    | ("masc_board_vote" | "masc_board_comment_vote") as tool ->
        let field, id = if tool = "masc_board_vote" then "post_id", post_id
            else "comment_id", comment_id in
        let voted changed response =
          let vote = response |> member "result" |> member "metadata" |> member "vote" in
          check string "the voted object" id (vote |> member field |> to_string);
          check string "direction" "up" (vote |> member "direction" |> to_string);
          check bool "only the first vote changes the score" changed (vote |> member "changed" |> to_bool)
        in
        voted true response;
        let again, duplicate = post endpoint current fields in
        check int "repeating the same vote is idempotent" 200 again;
        voted false duplicate
    | name -> fail ("unexpected tool " ^ name)) writes;
  (match Masc_test_deps.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~post_id with
   | Ok (Some Masc.Board.Up) -> ()
   | Ok (Some Masc.Board.Down) | Ok None -> fail "matching workspace did not store post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  match Masc_test_deps.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:admin_actor ~comment_id with
  | Ok (Some Masc.Board.Up) -> ()
  | Ok (Some Masc.Board.Down) | Ok None -> fail "matching workspace did not store comment vote"
  | Error error -> fail (Masc.Board.show_board_error error)
;;

(* A field the tool does not declare, or one of another type, would be read as
   absent, and each of these writes does more when it is: every member reads the
   post, the Goal drops without its precondition, the newer schedule goes. *)
let test_tool_routes_refuse_a_field_the_tool_does_not_declare () =
  with_authenticated_activity_router
    ~prefix:"tool-route-schema-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker:_ ~worker_actor:_ ->
  with_board_store ~base_path @@ fun () ->
  let post tool fields =
    dispatch_json ~router ~headers:admin_post ~path:("/api/v1/tools/" ^ tool)
      ~extra_headers:[] ~body:(Yojson.Safe.to_string (`Assoc fields)) ()
    |> fst
  in
  let title = "who may read this" in
  let write field =
    post "masc_board_post" [ "title", `String title; "body", `String "a post"; field ]
  in
  check int "a misspelled visibility is refused" 400 (write ("visiblity", `String "direct"));
  check int "a time to live that is no number is refused" 400
    (write ("ttl_hours", `String "soon"));
  check bool "neither post is stored" true (Option.is_none (board_post_by_title title));
  check int "a visibility the tool knows is stored" 201 (write ("visibility", `String "public"));
  let post_id =
    match board_post_by_title title with
    | Some post -> Masc.Board.Post_id.to_string post.id
    | None -> fail "the post is missing"
  in
  check int "a misspelled parent is refused" 400
    (post "masc_board_comment"
       [ "post_id", `String post_id; "content", `String "a reply"; "parent", `String "comment-1" ]);
  (match
     Masc.Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id
   with
   | Ok comments -> check int "no comment is stored" 0 (List.length comments)
   | Error error -> fail (Masc.Board.show_board_error error));
  let goal =
    match
      Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
        ~title:"Dropped only on the asked precondition"
        ~measure:(Goal_measure_fixture.done_when "recorded")
        ~procedure:"transition"
        ()
    with
    | Ok (goal, `created, _) -> goal
    | Ok (_, `updated _, _) -> fail "goal fixture unexpectedly updated an existing row"
    | Error error -> fail (Goal_store.write_error_to_string error)
  in
  let drop extra =
    post "masc_goal_transition"
      ([ "goal_id", `String goal.id
       ; "action", `String "drop"
       ; "note", `String "no longer wanted"
       ; ( "expected_workspace"
         , `Assoc
             [ "base_path", `String (Unix.realpath config.Masc.Workspace.base_path)
             ; "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))
             ] )
       ]
       @ extra)
  in
  check int "a misspelled Goal precondition is refused" 400
    (drop [ "expected_verfication", `Assoc [ "phase", `String "verifying" ] ]);
  check int "so the Goal can still be dropped" 200 (drop []);
  let operator : Schedule_domain.actor =
    { id = admin_actor; kind = Schedule_domain.Human_operator; display_name = None }
  in
  let schedule =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"sched-replaced"
        ~requested_at:100.0 ~requested_by:operator ~scheduled_by:operator ~due_at:200.0
        ~payload:
          (`Assoc
             [ "kind", `String "consumer.note"
             ; "body", `Assoc [ "text", `String "the newer definition" ]
             ])
        ~source:Schedule_domain.Operator_request ()
    with
    | Ok schedule -> schedule
    | Error error -> fail (Schedule_service.service_error_to_string error)
  in
  check int "a misspelled schedule precondition is refused" 400
    (post "masc_schedule_cancel"
       [ "schedule_id", `String schedule.schedule_id
       ; "reason", `String "the older definition"
       ; "expected_instance_id", `String "an-older-instance"
       ]);
  check bool "and the schedule is not cancelled" true
    (List.for_all
       (fun (stored : Schedule_domain.schedule_request) ->
          stored.status <> Schedule_domain.Cancelled)
       (Schedule_store.read_state config).schedules)
;;

let test_board_post_route_preserves_publication_evidence () =
  with_authenticated_activity_router
    ~prefix:"board-post-publication-"
  @@ fun ~fx:_ ~base_path ~config ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker:_ ~worker_actor:_ ->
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
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor ~admin_post ~worker ~worker_actor ->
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
     Masc_test_deps.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:worker_actor ~post_id
   with
   | Ok (Some Masc.Board.Up) -> ()
   | Ok (Some Masc.Board.Down) | Ok None -> fail "canonical post vote was not stored"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc_test_deps.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:"forged-header-actor" ~post_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged header actor owns the post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc_test_deps.current_vote_for_post ~reader:Masc_board_handlers.Board_access.Operator ~voter:"forged-body-actor" ~post_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged body actor owns the post vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc_test_deps.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator
       ~voter:worker_actor
       ~comment_id
   with
   | Ok (Some Masc.Board.Down) -> ()
   | Ok (Some Masc.Board.Up) | Ok None -> fail "canonical comment vote was not stored"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc_test_deps.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator
       ~voter:"forged-header-actor"
       ~comment_id
   with
   | Ok None -> ()
   | Ok (Some _) -> fail "forged header actor owns the comment vote"
   | Error error -> fail (Masc.Board.show_board_error error));
  (match
     Masc_test_deps.current_vote_for_comment ~reader:Masc_board_handlers.Board_access.Operator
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
    ~read:(Masc_test_deps.current_vote_for_post ~reader ~post_id)
    ~worker_vote:Masc.Board.Up;
  check_self_vote "/api/v1/tools/masc_board_comment_vote" "comment_id" comment_id
    ~cast:(Masc.Board_dispatch.vote_comment ~reader ~comment_id)
    ~read:(Masc_test_deps.current_vote_for_comment ~reader ~comment_id)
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

let test_board_http_typed_attachments () =
  with_authenticated_activity_router
    ~prefix:"board-http-attachments-"
  @@ fun ~fx:_ ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post ~worker:_ ~worker_actor:_ ->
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

let test_a_submitted_keeper_message_records_its_submitter () =
  init_runtime_default_for_tests ();
  with_authenticated_activity_router
    ~prefix:"keeper-message-submitter-"
  @@ fun ~fx ~base_path ~config ~state ~sw ~clock ~router:_ ~admin_actor ~admin_post:_ ~worker:_ ~worker_actor:_ ->
  let keeper_name = "submitted-message-target" in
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
    "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nnetwork_mode = \"inherit\"\ninstructions = \"Test message submission.\"\n";
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String keeper_name
           ; "trace_id", `String "trace-submitted-message-target"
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
  let open Yojson.Safe.Util in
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
    [ "MCP message", 1, (fun () ->
        match Masc.Keeper_tool_surface.dispatch ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn keeper_ctx ~name:"masc_keeper_msg"
                ~args:(`Assoc [ "name", `String keeper_name; "message", `String "MCP submission" ]) with
        | Some result -> result
        | None -> fail "masc_keeper_msg was not dispatched")
    ; "lane evidence adapter", 2, (fun () ->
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

let test_a_direct_post_id_is_no_way_in () =
  let open Masc in
  with_authenticated_activity_router
    ~prefix:"board-direct-write-"
  @@ fun ~fx ~base_path ~config:_ ~state:_ ~sw:_ ~clock:_ ~router ~admin_actor:_ ~admin_post:_ ~worker:_ ~worker_actor ->
  let recipient_lookup = Recipient_lookup.make (fun candidate ->
    Ok (Result.to_option
      (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate)))) in
  with_board_store ~recipient_lookup ~base_path @@ fun () ->
  let outsider =
    admit_extra_worker_pat
      fx
      ~invite_id:"invite-fixture-outsider"
      ~user_id:"user-fixture-outsider"
      ~namespace:"ns-fixture-outsider"
      ~sub:"fixture-outsider-sub"
  in
  let direct =
    match Board_dispatch.create_post ~author:worker_actor ~title:"private" ~content:("@" ^ worker_actor ^ " private body")
            ~visibility:Board.Direct ~post_kind:Board.Human_post () with
    | Ok post -> Board.Post_id.to_string post.id
    | Error error -> fail (Board.Post_publication_failure.to_string error)
  in
  let status, _ = dispatch_json ~router ~headers:outsider
      ~path:"/api/v1/tools/masc_board_comment"
      ~extra_headers:[ "X-Masc-Agent", worker_actor ]
      ~body:(Yojson.Safe.to_string (`Assoc ["post_id", `String direct;
        "content", `String "a non-reader must not write through the private id"])) () in
  check int "a non-reader's comment is refused" 400 status;
  match Board_dispatch.get_comments ~reader:Masc_board_handlers.Board_access.Operator ~post_id:direct with
  | Ok comments -> check int "and leaves nothing behind" 0 (List.length comments)
  | Error error -> fail (Board.show_board_error error)
;;

let () =
  run
    "board_rest_routes"
    [ ( "dashboard bridge"
      , [ test_case "a Direct post's id is no way in" `Quick
            test_a_direct_post_id_is_no_way_in
        ; test_case
            "dashboard board tool routes registered"
            `Quick
            test_dashboard_board_routes_registered
        ; test_case "schedule create actor comes from auth" `Quick
            test_schedule_create_actor_comes_from_auth
        ; test_case "dashboard notes retain the authenticated author on retry" `Quick
            test_schedule_note_keeps_the_http_author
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
        ; test_case "a tool route refuses a field its tool does not declare" `Quick
            test_tool_routes_refuse_a_field_the_tool_does_not_declare
        ; test_case "Board post HTTP keeps publication proof and structured receipt" `Quick
            test_board_post_route_preserves_publication_evidence
        ; test_case "pin rejects malformed input and reports the saved state" `Quick test_board_pin_receipt
        ; test_case "Dashboard deletion preserves pending and refused outcomes" `Quick
            test_dashboard_delete_preserves_applied_pending_and_refused
        ; test_case "HTTP Board attachments use typed input" `Quick
            test_board_http_typed_attachments
        ; test_case "a submitted Keeper message records its submitter" `Quick
            test_a_submitted_keeper_message_records_its_submitter
        ; test_case
            "dashboard task delete rejects invalid task_id without writing receipt"
            `Quick
            test_dashboard_task_delete_rejects_invalid_task_id
        ; test_case "dashboard task delete checks the workspace and distinguishes retries" `Quick
            test_dashboard_task_delete_checks_the_selected_workspace
        ] )
    ]
