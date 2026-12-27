module Types = Masc_domain

open Masc
open Test_operator_control_support

let write_text path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let test_snapshot_preserves_backlog_failure_contract () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let backlog_path = Workspace.backlog_path config in
      write_text backlog_path "{not-json";
      write_text (backlog_path ^ ".last-good") "{not-json";
      let snapshot = Operator_control.snapshot_json ~caller:operator_turn ~actor:"operator" config in
      let workspace = Yojson.Safe.Util.(snapshot |> member "workspace") in
      let ownership = Yojson.Safe.Util.(workspace |> member "task_ownership") in
      Alcotest.(check bool) "snapshot remains available" true
        Yojson.Safe.Util.(workspace |> member "initialized" |> to_bool);
      Alcotest.(check string) "unavailable task count is explicit" "null"
        (Yojson.Safe.to_string (Yojson.Safe.Util.member "task_count" workspace));
      Alcotest.(check bool) "task count availability is explicit" false
        Yojson.Safe.Util.(workspace |> member "task_count_available" |> to_bool);
      Alcotest.(check bool) "ownership availability is explicit" false
        Yojson.Safe.Util.(ownership |> member "available" |> to_bool);
      Alcotest.(check bool) "ownership authority is explicit" false
        Yojson.Safe.Util.(ownership |> member "authoritative" |> to_bool))

let test_snapshot_marks_recovery_as_non_authoritative () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      (* Recovery reads <backlog>.last-good, and only Workspace.write_backlog
         writes that copy - Workspace.init writes the primary as raw JSON. Without
         a committed backlog first, corrupting the primary leaves nothing to
         recover from, so the snapshot reports the count unavailable instead of
         recovered, and this test cannot reach what it is about. *)
      Workspace.write_backlog
        config
        { Types.tasks = []; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = "2026-06-26T00:00:00Z"; version = 1 };
      write_text (Workspace.backlog_path config) "{not-json";
      let snapshot = Operator_control.snapshot_json ~caller:operator_turn ~actor:"operator" config in
      let workspace = Yojson.Safe.Util.(snapshot |> member "workspace") in
      let ownership = Yojson.Safe.Util.(workspace |> member "task_ownership") in
      Alcotest.(check bool) "recovered task count is available" true
        Yojson.Safe.Util.(workspace |> member "task_count_available" |> to_bool);
      Alcotest.(check bool) "recovered task count is non-authoritative" false
        Yojson.Safe.Util.(workspace |> member "task_count_authoritative" |> to_bool);
      Alcotest.(check bool) "recovered ownership is non-authoritative" false
        Yojson.Safe.Util.(ownership |> member "authoritative" |> to_bool);
      Alcotest.(check bool) "recovery path is exposed" true
        (Yojson.Safe.Util.member "recovery_path" ownership <> `Null))

let test_task_inject_executes_after_confirmation () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      (* See test setup: workspace init side effect is the fixture under test. *)
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      let action_json =
        Operator_control.action_json ctx
          (`Assoc
            [
              ("actor", `String "operator");
              ("action_type", `String "task_inject");
              ( "target_type"
              , `String Operator_action_constants.workspace_target_type );
              ( "payload",
                `Assoc
                  [
                    ("title", `String "Injected task");
                    ("description", `String "created by operator");
                    ("priority", `Int 1);
                  ] );
            ])
      in
      let action_json =
        match action_json with
        | Ok json -> json
        | Error err -> Alcotest.fail err
      in
      Alcotest.(check bool) "confirm required" true
        Yojson.Safe.Util.(action_json |> member "confirm_required" |> to_bool);
      let confirm_token =
        Yojson.Safe.Util.(action_json |> member "confirm_token" |> to_string)
      in
      let snapshot = Operator_control.snapshot_json ~caller:operator_turn ~actor:"operator" config in
      let pending_confirms =
        snapshot |> Yojson.Safe.Util.member "pending_confirm_envelope"
        |> Yojson.Safe.Util.member "items"
        |> Yojson.Safe.Util.to_list
      in
      Alcotest.(check int) "pending confirm count" 1 (List.length pending_confirms);
      Alcotest.(check bool) "result absent before confirmation" true
        (Yojson.Safe.Util.member "result" action_json = `Null);
      let tasks = Workspace.get_tasks_raw config in
      Alcotest.(check int) "task not injected before confirmation" 0
        (List.length tasks);
      let confirm_json =
        Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
          (`Assoc
            [
              ("actor", `String "operator");
              ("confirm_token", `String confirm_token);
              ("decision", `String "confirm");
            ])
      in
      let confirm_json =
        match confirm_json with
        | Ok json -> json
        | Error err -> Alcotest.fail (Operator_control.confirm_error_to_string err)
      in
      Alcotest.(check string) "confirmation decision" "confirm"
        Yojson.Safe.Util.(confirm_json |> member "decision" |> to_string);
      Alcotest.(check bool) "result present after confirmation" true
        (Yojson.Safe.Util.member "result" confirm_json <> `Null);
      let snapshot = Operator_control.snapshot_json ~caller:operator_turn ~actor:"operator" config in
      let pending_confirms =
        snapshot |> Yojson.Safe.Util.member "pending_confirm_envelope"
        |> Yojson.Safe.Util.member "items"
        |> Yojson.Safe.Util.to_list
      in
      Alcotest.(check int) "pending confirm removed" 0
        (List.length pending_confirms);
      let tasks = Workspace.get_tasks_raw config in
      Alcotest.(check int) "task injected after confirmation" 1
        (List.length tasks))

let test_a_task_that_was_not_stored_is_an_error () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      let staged =
        Operator_control.action_json ctx
          (`Assoc
            [ "action_type", `String "task_inject"
            ; ( "target_type"
              , `String Operator_action_constants.workspace_target_type )
            ; "payload", `Assoc [ "title", `String "Injected task" ]
            ])
        |> Result.get_ok
      in
      Workspace.write_json config (Workspace.backlog_path config) (`String "corrupt");
      (match
         Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
           (`Assoc
             [ "confirm_token", Yojson.Safe.Util.member "confirm_token" staged
             ; "decision", `String "confirm"
             ])
       with
       | Error _ -> ()
       | Ok answer ->
         Alcotest.failf "a Task that was not stored was answered as done: %s"
           (Yojson.Safe.to_string answer));
      let open Yojson.Safe.Util in
      Alcotest.(check (list (pair string string)))
        "the action log keeps the failure"
        [ "confirmed", "error" ]
        (Operator_control.snapshot_json ~caller:operator_turn ~actor:"operator" config
         |> member "recent_actions" |> to_list
         |> List.filter (fun row -> member "confirmation_state" row = `String "confirmed")
         |> List.map (fun row ->
           ( row |> member "confirmation_state" |> to_string
           , row |> member "result_status" |> to_string ))))

let test_the_snapshot_follows_pending_confirmations () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      let snapshot () =
        Operator_control.snapshot_json ~caller:operator_turn ~actor:"operator" ~view:"summary"
          ~include_messages:false ~include_keepers:false config
      in
      let pending snapshot =
        snapshot |> Yojson.Safe.Util.member "pending_confirm_envelope"
        |> Yojson.Safe.Util.member "items" |> Yojson.Safe.Util.to_list
      in
      let action payload =
        Operator_control.action_json ctx
          (`Assoc
            [ "actor", `String "operator"
            ; "action_type", `String "task_inject"
            ; ( "target_type"
              , `String Operator_action_constants.workspace_target_type )
            ; "payload", payload
            ])
        |> Result.get_ok
      in
      let token json =
        Yojson.Safe.Util.(json |> member "confirm_token" |> to_string)
      in
      let confirm token decision =
        Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
          (`Assoc
            [ "actor", `String "operator"
            ; "confirm_token", `String token
            ; "decision", `String decision
            ])
      in
      Alcotest.(check int) "the queue starts empty" 0
        (List.length (pending (snapshot ())));

      let valid =
        action
          (`Assoc
            [ "title", `String "Injected task"
            ; "description", `String "created by operator"
            ])
      in
      Alcotest.(check int) "a preview appears" 1
        (List.length (pending (snapshot ())));
      ignore (confirm (token valid) "deny" |> Result.get_ok);
      Alcotest.(check int) "a denied preview disappears" 0
        (List.length (pending (snapshot ())));

      let confirmed = action (`Assoc [ "title", `String "Injected task" ]) in
      Alcotest.(check int) "the next preview appears" 1
        (List.length (pending (snapshot ())));
      ignore (confirm (token confirmed) "confirm" |> Result.get_ok);
      Alcotest.(check int) "a confirmed preview disappears" 0
        (List.length (pending (snapshot ()))))

(* The payload was read only after the confirmation was spent, with a default
   for a value it could not read. What an action cannot run with is refused
   where the request is read, and the preview shows what will run. *)
let test_a_payload_is_read_before_the_action_is_staged () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      let stage ?target_id action_type payload =
        Operator_control.action_json ctx
          (`Assoc
            ([ "action_type", `String action_type; "payload", `Assoc payload ]
             @
             match target_id with
             | Some target_id -> [ "target_id", `String target_id ]
             | None -> []))
      in
      let title = "title", `String "Fix login" in
      List.iter
        (fun (what, staged) ->
           Alcotest.(check bool) what true (Result.is_error staged))
        [ "a priority that is no number", stage "task_inject" [ title; "priority", `String "high" ]
        ; "a priority outside 1 to 5", stage "task_inject" [ title; "priority", `Int 9 ]
        ; "a misspelled priority", stage "task_inject" [ title; "prioritty", `Int 1 ]
        ; "a description that is no text", stage "task_inject" [ title; "description", `Int 1 ]
        ; "a misspelled message", stage "broadcast" [ "msg", `String "hello" ]
        ; "a blank message", stage "broadcast" [ "message", `String " " ]
        ; ( "a broadcast with a target"
          , stage ~target_id:"beta" "broadcast" [ "message", `String "hello" ] )
        ; "a message for nobody", stage "keeper_message" [ "message", `String "hello" ]
        ; ( "a target that is no Keeper name"
          , stage ~target_id:"no/keeper" "keeper_probe" [] )
        ; ( "a field that a probe does not take"
          , stage ~target_id:"beta" "keeper_probe" [ "reason", `String "slow" ] )
        ];
      Alcotest.(check int) "a refused request stages nothing" 0
        (List.length (Operator_pending_confirm.raw_pending_confirms config));
      let staged = stage "task_inject" [ title ] |> Result.get_ok in
      let previewed = Yojson.Safe.Util.(staged |> member "preview" |> member "payload") in
      ignore
        (Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
           (`Assoc
             [ "confirm_token", Yojson.Safe.Util.member "confirm_token" staged
             ; "decision", `String "confirm"
             ])
         |> Result.get_ok);
      match Workspace.get_tasks_raw config with
      | [ task ] ->
        Alcotest.(check string) "the preview is the Task that was created"
          (Yojson.Safe.to_string
             (`Assoc
               [ "title", `String task.Masc_domain.title
               ; "priority", `Int task.priority
               ; "description", `String task.description
               ]))
          (Yojson.Safe.to_string previewed)
      | tasks -> Alcotest.failf "expected one Task, got %d" (List.length tasks))

(* A staged action says what the operator is about to do, and its token does it.
   Only an administrator confirms one. Nobody else reads it, is told that one
   waits, or is told what a broken store of them says. *)
let test_a_staged_action_is_for_an_administrator () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      let words = "paint the quartz lantern by the pier" in
      let staged =
        Operator_control.action_json ctx
          (`Assoc
            [ "action_type", `String "task_inject"
            ; ( "target_type"
              , `String Operator_action_constants.workspace_target_type )
            ; "payload", `Assoc [ "title", `String words ]
            ])
        |> Result.get_ok
      in
      let open Yojson.Safe.Util in
      let token = staged |> member "confirm_token" |> to_string in
      let read role name =
        let keeper_caller =
          Keeper_access.Caller
            { (Masc_test_deps.operator_caller ()) with Auth_gate.role = role }
        in
        match Operator_tool.dispatch ~keeper_caller ctx ~name ~args:(`Assoc []) with
        | Some result when Tool_result.is_success result -> Tool_result.data result
        | Some result -> Alcotest.fail (Tool_result.message result)
        | None -> Alcotest.fail (name ^ " was not dispatched")
      in
      let snapshot role = read role "masc_operator_snapshot" in
      let holds role text =
        String_util.contains_substring (Yojson.Safe.to_string (snapshot role)) text
      in
      let waiting role =
        let total summary = summary |> member "total_count" |> to_int in
        let digest = read role "masc_operator_digest" in
        [ total (snapshot role |> member "pending_confirm_envelope" |> member "summary")
        ; total (digest |> member "pending_confirm_summary")
        ; digest |> member "attention_items" |> to_list |> List.length
        ]
      in
      List.iter
        (fun (what, text) ->
           Alcotest.(check bool) ("an administrator reads " ^ what) true
             (holds Masc_domain.Admin text);
           Alcotest.(check bool) ("a member does not read " ^ what) false
             (holds Masc_domain.Worker text))
        [ "the action's words", words; "its token", token ];
      Alcotest.(check (list int)) "an administrator is told that one waits" [ 1; 1; 1 ]
        (waiting Masc_domain.Admin);
      Alcotest.(check (list int)) "a member is told of none" [ 0; 0; 0 ]
        (waiting Masc_domain.Worker);
      write_text (Operator_control.pending_confirms_path config) "{broken";
      Alcotest.(check (list int)) "a member's answer does not depend on the store" [ 0; 0; 0 ]
        (waiting Masc_domain.Worker))

let test_digest_defaults_to_workspace_target () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let digest_json =
        match Operator_control.digest_json ~caller:operator_turn config with
        | Ok json -> json
        | Error err -> Alcotest.fail err
      in
      Alcotest.(check string)
        "default target_type"
        Operator_action_constants.workspace_target_type
        Yojson.Safe.Util.(digest_json |> member "target_type" |> to_string))

let test_digest_refuses_a_target_that_is_not_the_workspace () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      let refused when_ =
        Alcotest.(check bool) when_ true
          (Result.is_error
             (Operator_control.digest_json ~target_type:"keeper" ~caller:operator_turn
                config))
      in
      refused "before the workspace is set up";
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      refused "afterwards")

(* A Keeper whose metadata does not read has no attention row. Without its name
   here the digest would say the workspace is ok. *)
let test_digest_names_the_keeper_it_could_not_read () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let read_errors () =
        match Operator_control.digest_json ~caller:operator_turn config with
        | Ok json ->
          Yojson.Safe.Util.(json |> member "read_errors" |> to_list |> List.map to_string)
        | Error err -> Alcotest.fail err
      in
      Alcotest.(check (list string)) "nothing to read, nothing unread" [] (read_errors ());
      Workspace_utils.mkdir_p (Workspace.keepers_runtime_dir config);
      List.iter
        (fun (what, content) ->
           write_text (Keeper_types_profile.keeper_meta_path config "unread") content;
           Alcotest.(check (list string)) what [ "Keeper unread metadata" ] (read_errors ()))
        [ "a file that is not JSON", "{"; "a file of another format", "{}" ])

let test_operator_action_rejects_legacy_action_aliases () =
  let retired_actions =
    [
      "autonomy_tick";
      "keeper_msg";
      "team_note";
      "team_broadcast";
      "team_task_inject";
      "team_worker_spawn_batch";
      "team_stop";
    ]
  in
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      List.iter
        (fun action_type ->
          match
            Operator_control.action_json ctx
              (`Assoc
                [
                  ("actor", `String "operator");
                  ("action_type", `String action_type);
                  ("payload", `Assoc []);
                ])
          with
          | Ok _ -> Alcotest.failf "%s should be rejected" action_type
          | Error message ->
              Alcotest.(check string)
                (action_type ^ " rejection")
                ("unsupported action_type: " ^ action_type)
                message)
        retired_actions)

(* An action addresses one kind of target. A request may leave the target
   type out; one that names another kind is refused where the request is
   read, before anything is staged. *)
let test_operator_action_target_type_follows_the_action () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let ctx = operator_ctx env sw config "operator" in
      let staged () =
        List.length (Operator_pending_confirm.raw_pending_confirms config)
      in
      List.iter
        (fun (action_type, target_type, expected) ->
          match
            Operator_control.action_json ctx
              (`Assoc
                [ "action_type", `String action_type
                ; "target_type", `String target_type
                ; "target_id", `String "some-keeper"
                ; "payload", `Assoc [ "message", `String "hello" ]
                ])
          with
          | Ok _ ->
            Alcotest.failf "%s aimed at a %s should be refused" action_type target_type
          | Error message ->
            Alcotest.(check string)
              (action_type ^ " aimed at a " ^ target_type)
              (Printf.sprintf
                 "invalid target_type for %s (expected %s)"
                 action_type
                 expected)
              message)
        [ "broadcast", "keeper", "workspace"
        ; "broadcast", "goal", "workspace"
        ; "keeper_probe", "workspace", "keeper"
        ];
      Alcotest.(check int) "a refused request stages nothing" 0 (staged ());
      (match
         Operator_control.action_json ctx
           (`Assoc
             [ "action_type", `String "broadcast"
             ; "payload", `Assoc [ "message", `String "hello" ]
             ])
       with
       | Error err -> Alcotest.fail err
       | Ok json ->
         Alcotest.(check string)
           "an omitted target type is the action's own"
           Operator_action_constants.workspace_target_type
           Yojson.Safe.Util.(
             json |> member "preview" |> member "target_type" |> to_string));
      Alcotest.(check int) "the accepted request is staged" 1 (staged ()))

let test_operator_task_recovery_tool_is_strict_and_executes_exact_cas () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Eio.Switch.on_release sw (fun () -> cleanup_dir base_dir);
  let config = Workspace.default_config base_dir in
  ignore (Workspace.init config ~agent_name:(Some "claude"));
  let claude =
    match Workspace.get_agents_raw config with
    | [ agent ] -> agent.Masc_domain.name
    | agents ->
      Alcotest.failf "expected one initialized agent, got %d" (List.length agents)
  in
  ignore
    (Masc_test_deps.add_task
       config
       ~title:"Operator tool recovery"
       ~priority:1
       ~description:"");
  let ctx : _ Operator_tool.context =
    { config
    ; agent_name = "operator"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = Some (Eio.Stdenv.process_mgr env)
    ; net = Some (Eio.Stdenv.net env)
    ; delegated_dispatch = None
    ; mcp_session_id = None
    }
  in
  (* A snapshot read before the claim must not answer the one after it. *)
  ignore
    (Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
       ctx
       ~name:"masc_operator_snapshot"
       ~args:(`Assoc []));
  (match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
  let snapshot =
    match
      Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ctx
        ~name:"masc_operator_snapshot"
        ~args:(`Assoc [])
    with
    | Some result when Tool_result.is_success result -> Tool_result.data result
    | Some result -> Alcotest.fail (Tool_result.message result)
    | None -> Alcotest.fail "operator snapshot dispatch missing"
  in
  let task_ownership =
    Yojson.Safe.Util.(snapshot |> member "workspace" |> member "task_ownership")
  in
  let observed_version =
    Yojson.Safe.Util.(task_ownership |> member "backlog_version" |> to_int)
  in
  let observed_assignee =
    match Yojson.Safe.Util.(task_ownership |> member "items" |> to_list) with
    | [ item ] -> Yojson.Safe.Util.(item |> member "assignee" |> to_string)
    | items ->
      Alcotest.failf
        "expected one operator-visible owned task, got %d"
        (List.length items)
  in
  Alcotest.(check string) "snapshot exposes exact persisted owner" claude
    observed_assignee;
  let command extra_fields =
    `Assoc
      ([ "task_id", `String "task-001"
       ; "expected_assignee", `String observed_assignee
       ; "expected_version", `Int observed_version
       ; "reason", `String "owner runtime cannot resume"
       ]
       @ extra_fields)
  in
  let invalid =
    match
      Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ctx
        ~name:"masc_operator_task_recovery_resolve"
        ~args:(command [ "heuristic_timeout_sec", `Int 300 ])
    with
    | Some result -> result
    | None -> Alcotest.fail "operator task recovery dispatch missing"
  in
  Alcotest.(check bool) "unknown heuristic field rejected" true
    (Tool_result.is_failed invalid);
  let retired_schema =
    match
      Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ctx
        ~name:"masc_operator_task_recovery_resolve"
        ~args:
          (command
             [ "schema", `String "workspace.task.operator_recovery.command.v1" ])
    with
    | Some result -> result
    | None -> Alcotest.fail "operator task recovery dispatch missing"
  in
  Alcotest.(check bool) "retired schema field rejected" true
    (Tool_result.is_failed retired_schema);
  let valid =
    match
      Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ctx
        ~name:"masc_operator_task_recovery_resolve"
        ~args:(command [])
    with
    | Some result -> result
    | None -> Alcotest.fail "operator task recovery dispatch missing"
  in
  Alcotest.(check bool) "exact recovery succeeds" true
    (Tool_result.is_success valid);
  Alcotest.(check string) "tool reports todo" "todo"
    Yojson.Safe.Util.(Tool_result.data valid |> member "status" |> to_string);
  Alcotest.(check int) "no post-commit errors" 0
    Yojson.Safe.Util.
      (Tool_result.data valid |> member "post_commit_errors" |> to_list |> List.length);
  Alcotest.(check bool) "operator recovery audit recorded" true
    Yojson.Safe.Util.
      (Tool_result.data valid |> member "audit" |> member "recorded" |> to_bool);
  let task =
    match Workspace.get_tasks_raw config with
    | [ task ] -> task
    | tasks ->
      Alcotest.failf "expected one task after recovery, got %d" (List.length tasks)
  in
  Alcotest.(check string) "task recovered to todo" "todo"
    (Masc_domain.task_status_to_string task.task_status)

let test_operator_task_recovery_reconciles_awaiting_verification_repair () =
  let prompts = Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts" in
  Prompt_registry.set_markdown_dir prompts;
  Prompt_registry.load_prompts_from_directory prompts;
  Masc_test_deps.init_unified_tool_registry ();
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.clear_fs ();
      cleanup_dir base_dir;
      Config_dir_resolver.reset ())
    (fun () ->
      Masc_test_deps.with_workspace base_dir (fun () ->
            Eio_main.run @@ fun env ->
            ensure_fs env;
            Eio.Switch.run @@ fun sw ->
            (match
               Runtime_agent_execution_runtime.initialize
                 ~sw
                 ~domain_mgr:(Eio.Stdenv.domain_mgr env)
                 ~domain_count:1
             with
             | Ok () -> ()
             | Error error ->
               Alcotest.fail
                 (Runtime_agent_execution_runtime.initialization_error_to_string error));
            let config = Workspace.default_config base_dir in
            ignore (Workspace.init config ~agent_name:(Some "producer"));
            ignore
              (Masc_test_deps.add_task
                 config
                 ~title:"Awaiting verification repair"
                 ~priority:1
                 ~description:"verify stuck repair resolution");
            let verification_id = "vrf-operator-repair-58498" in
            let task_id = "task-001" in
            let producer = "producer" in
            let backlog =
              match Workspace.read_backlog_r config with
              | Ok b -> b
              | Error detail -> Alcotest.fail detail
            in
            Workspace.write_backlog
              config
              { backlog with
                tasks =
                  List.map
                    (fun (task : Masc_domain.task) ->
                       { task with
                         task_status =
                           Masc_domain.AwaitingVerification
                             { assignee = producer
                             ; started_at = "2026-12-13T00:00:00Z"
                             ; submitted_at = "2026-12-13T00:01:00Z"
                             ; verification_id
                             }
                       })
                    backlog.tasks
              };
            let output =
              `Assoc
                [ "completion_note", `String "submitted evidence"
                ; "evidence_refs", `List []
                ; "required_artifacts", `List []
                ; ( "submitted_evidence"
                  , `List
                      [ Workspace_verification_store.submitted_evidence_item_to_yojson
                          (Workspace_verification_store.Evidence_note "fixture note")
                      ] )
                ]
            in
            (match
               Verification.create_request
                 ~base_path:config.base_path
                 ~task_id
                 ~worker:producer
                 ~request_id:verification_id
                 ~criteria:[]
                 ~output
                 ()
             with
             | Ok _ -> ()
             | Error detail -> Alcotest.fail detail);
            let task =
              match Workspace.get_tasks_raw config with
              | [ task ] -> task
              | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks)
            in
            let registry_path =
              Filename.concat (Workspace.masc_dir config) "operator-recovery-runs.jsonl"
            in
            let registry = Verification_run_registry.replay registry_path in
            let previous_reviewer = Atomic.get Task.Anti_rationalization.run_llm_reviewer_fn in
            let previous_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
            Fun.protect
              ~finally:(fun () ->
                Atomic.set Task.Anti_rationalization.run_llm_reviewer_fn previous_reviewer;
                Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn previous_slots)
              (fun () ->
                Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn (fun () ->
                  Ok [ "fixture-reviewer", Types_core.Catalog_slot ]);
                Atomic.set Task.Anti_rationalization.run_llm_reviewer_fn
                  (fun ~base_path:_ ?sw:_ ?execution_owner ~evaluator_runtime:_ ~candidate_kind:_
                       ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_
                       ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
                    (match execution_owner with
                     | Some owner ->
                       (* The execution is recorded and its journal is gone, so
                          nobody can say what the reviewer reported. *)
                       (match
                          owner.Task.Anti_rationalization.on_execution_ready
                            ~runtime_id:"fixture-native"
                            ~execution:(Types_core.Native_execution { call_id = "lost-journal" })
                        with
                        | Ok () -> ()
                        | Error detail -> Alcotest.fail detail)
                     | None -> Alcotest.fail "attempt 0 missing execution_owner");
                    raise (Eio.Cancel.Cancelled Exit));
                (match
                   Completion_authority_agent.For_testing.process_original_once
                     ~registry
                     ~config
                     ~sw
                     ~clock:(Eio.Stdenv.clock env)
                     ~task
                     ~assignee:producer
                     ~verification_id
                 with
                 | exception Eio.Cancel.Cancelled Exit -> ()
                 | exception exn -> raise exn
                 | Ok () | Error _ -> Alcotest.fail "attempt 0 cancellation did not propagate");
                Atomic.set Task.Anti_rationalization.run_llm_reviewer_fn
                  (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_
                       ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_
                       ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
                    Alcotest.fail "repair-required original must not invoke a reviewer");
                (* Observe the stuck original into both the file-backed registry and
                   the process-global registry read by masc_operator_snapshot. *)
                List.iter
                  (fun target_registry ->
                     match
                       Completion_authority_agent.For_testing.process_original_once
                         ~registry:target_registry
                         ~config
                         ~sw
                         ~clock:(Eio.Stdenv.clock env)
                         ~task
                         ~assignee:producer
                         ~verification_id
                     with
                     | Error _ -> ()
                     | Ok () -> Alcotest.fail "stuck verification unexpectedly committed")
                  [ registry; Verification_run_registry.global () ];
                let ctx : _ Operator_tool.context =
                  { config
                  ; agent_name = "operator"
                  ; sw
                  ; clock = Eio.Stdenv.clock env
                  ; proc_mgr = Some (Eio.Stdenv.process_mgr env)
                  ; net = Some (Eio.Stdenv.net env)
                  ; delegated_dispatch = None
                  ; mcp_session_id = None
                  }
                in
                let snapshot =
                  match
                    Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
                      ctx ~name:"masc_operator_snapshot" ~args:(`Assoc [])
                  with
                  | Some result when Tool_result.is_success result -> Tool_result.data result
                  | Some result -> Alcotest.fail (Tool_result.message result)
                  | None -> Alcotest.fail "operator snapshot dispatch missing"
                in
                let awaiting =
                  Yojson.Safe.Util.(snapshot |> member "workspace" |> member "awaiting_verification")
                in
                let observed_version =
                  Yojson.Safe.Util.(awaiting |> member "backlog_version" |> to_int)
                in
                let observed_item =
                  match Yojson.Safe.Util.(awaiting |> member "items" |> to_list) with
                  | [ item ] -> item
                  | items ->
                    Alcotest.failf
                      "expected one awaiting_verification item, got %d"
                      (List.length items)
                in
                Alcotest.(check string) "snapshot exposes stuck verification_id" verification_id
                  Yojson.Safe.Util.(observed_item |> member "verification_id" |> to_string);
                Alcotest.(check string) "snapshot exposes execution_repair_required state"
                  "execution_repair_required"
                  Yojson.Safe.Util.(observed_item |> member "review_state" |> to_string);
                let dispatch_resolve args =
                  match
                    Operator_tool.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
                      ctx
                      ~name:"masc_operator_task_recovery_resolve"
                      ~args
                  with
                  | Some result -> result
                  | None -> Alcotest.fail "operator task recovery dispatch missing"
                in
                let omitted_vid =
                  dispatch_resolve
                    (`Assoc
                      [ "task_id", `String task_id
                      ; "expected_assignee", `String producer
                      ; "expected_version", `Int observed_version
                      ; "reason", `String "missing verification id for awaiting_verification"
                      ])
                in
                Alcotest.(check bool)
                  "awaiting_verification refused without expected_verification_id"
                  true
                  (Tool_result.is_failed omitted_vid);
                let blank_vid =
                  dispatch_resolve
                    (`Assoc
                      [ "task_id", `String task_id
                      ; "expected_assignee", `String producer
                      ; "expected_version", `Int observed_version
                      ; "expected_verification_id", `String "   "
                      ; "reason", `String "blank verification id"
                      ])
                in
                Alcotest.(check bool) "blank expected_verification_id rejected" true
                  (Tool_result.is_failed blank_vid);
                let resolved =
                  dispatch_resolve
                    (`Assoc
                      [ "task_id", `String task_id
                      ; "expected_assignee", `String producer
                      ; "expected_version", `Int observed_version
                      ; "expected_verification_id", `String verification_id
                      ; "reason", `String "server hard exit left unsettled review original"
                      ])
                in
                Alcotest.(check bool) "exact verification reconciliation succeeds" true
                  (Tool_result.is_success resolved);
                let data = Tool_result.data resolved in
                Alcotest.(check string) "result schema names verification reconciliation"
                  "workspace.task.operator_verification_reconciliation.result.v1"
                  Yojson.Safe.Util.(data |> member "schema" |> to_string);
                Alcotest.(check string) "task remains awaiting_verification until re-verified"
                  "awaiting_verification"
                  Yojson.Safe.Util.(data |> member "status" |> to_string);
                Alcotest.(check int) "reconciled attempt is 0" 0
                  Yojson.Safe.Util.(data |> member "reconciled_attempt" |> to_int);
                Alcotest.(check bool) "audit recorded" true
                  Yojson.Safe.Util.(data |> member "audit" |> member "recorded" |> to_bool);
                Atomic.set Task.Anti_rationalization.run_llm_reviewer_fn
                  (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_
                       ~prompt:_ ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_
                       ~on_tool_result:_ ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
                    Ok
                      { Task.Anti_rationalization.selected_runtime_id = "fixture-reviewer"
                      ; evaluator_execution = None
                      ; verdict = Some (Task.Anti_rationalization.Approve "re-verified cleanly")
                      });
                (match
                   Completion_authority_agent.For_testing.process_original_once
                     ~registry
                     ~config
                     ~sw
                     ~clock:(Eio.Stdenv.clock env)
                     ~task
                     ~assignee:producer
                     ~verification_id
                 with
                 | Ok () -> ()
                 | Error detail -> Alcotest.fail detail);
                let final_task =
                  match Workspace.get_tasks_raw config with
                  | [ t ] -> t
                  | tasks -> Alcotest.failf "expected one task, got %d" (List.length tasks)
                in
                Alcotest.(check string)
                  "task cleanly left awaiting_verification after fresh review"
                  "done"
                  (Masc_domain.task_status_to_string final_task.task_status);
                (match
                   Verification_run_registry.get
                     (Verification_run_registry.replay registry_path)
                     ~verification_id
                 with
                 | Some
                     { status =
                         Verification_run_registry.Completed
                           { outcome = Verification_run_registry.Approved { reason }; _ }
                     ; _
                     } ->
                   Alcotest.(check string)
                     "durable registry recorded approval after reconciliation"
                     "re-verified cleanly"
                     reason
                 | Some _ | None ->
                   Alcotest.fail "durable registry missing Approved run after reconciliation"))))

(* review_queue / deferred_queue / review_summary fields were emitted for
   a retired dashboard surface; the producers (split_review_items,
   *_review_item) were also removed. Review decisions still reach the UI
   via [recent_reviews]. *)

(* A confirm acts as the caller it authenticated as. Naming the stager in the
   request body used to pass the owner check, so a caller that read the token
   from a digest could run an action another actor staged. *)
let test_a_body_actor_cannot_confirm_another_actors_action () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_dir)
    (fun () ->
      let config = Workspace.default_config base_dir in
      ignore (Workspace.init config ~agent_name:(Some "operator"));
      let operator = operator_ctx env sw config "operator" in
      let worker = operator_ctx env sw config "worker" in
      let staged =
        Operator_control.action_json operator
          (`Assoc
            [ "action_type", `String "task_inject"
            ; ( "target_type"
              , `String Operator_action_constants.workspace_target_type )
            ; ( "payload"
              , `Assoc
                  [ "title", `String "Injected task"
                  ; "description", `String "staged by operator"
                  ] )
            ])
        |> Result.get_ok
      in
      let confirm_token =
        Yojson.Safe.Util.(staged |> member "confirm_token" |> to_string)
      in
      let confirm ctx =
        Operator_control.confirm_json ~keeper_caller:Keeper_access.Operator_keeper_turn ctx
          (`Assoc
            [ "actor", `String "operator"
            ; "confirm_token", `String confirm_token
            ; "decision", `String "confirm"
            ])
      in
      Alcotest.(check bool) "the worker naming the operator is refused" true
        (Result.is_error (confirm worker));
      Alcotest.(check bool) "the operator still confirms its own action" true
        (Result.is_ok (confirm operator)))

let () =
  Alcotest.run
    "operator_control_actions"
    [ ( "actions"
      , [ Alcotest.test_case
            "task inject executes after confirmation"
            `Quick
            test_task_inject_executes_after_confirmation
        ; Alcotest.test_case
            "a task that was not stored is an error"
            `Quick
            test_a_task_that_was_not_stored_is_an_error
        ; Alcotest.test_case
            "a body actor cannot confirm another actor's action"
            `Quick
            test_a_body_actor_cannot_confirm_another_actors_action
        ; Alcotest.test_case
            "the snapshot follows pending confirmations"
            `Quick
            test_the_snapshot_follows_pending_confirmations
        ; Alcotest.test_case
            "a payload is read before the action is staged"
            `Quick
            test_a_payload_is_read_before_the_action_is_staged
        ; Alcotest.test_case
            "a staged action is for an administrator"
            `Quick
            test_a_staged_action_is_for_an_administrator
        ; Alcotest.test_case
            "snapshot preserves backlog failure contract"
            `Quick
            test_snapshot_preserves_backlog_failure_contract
        ; Alcotest.test_case
            "snapshot marks recovery as non-authoritative"
            `Quick
            test_snapshot_marks_recovery_as_non_authoritative
        ; Alcotest.test_case
            "digest defaults to workspace target"
            `Quick
            test_digest_defaults_to_workspace_target
        ; Alcotest.test_case
            "the digest refuses a target that is not the workspace"
            `Quick
            test_digest_refuses_a_target_that_is_not_the_workspace
        ; Alcotest.test_case
            "the digest names the Keeper it could not read"
            `Quick
            test_digest_names_the_keeper_it_could_not_read
        ; Alcotest.test_case
            "legacy action aliases are rejected"
            `Quick
            test_operator_action_rejects_legacy_action_aliases
        ; Alcotest.test_case
            "a request's target type follows its action"
            `Quick
            test_operator_action_target_type_follows_the_action
        ; Alcotest.test_case
            "task recovery tool is strict and exact"
            `Quick
            test_operator_task_recovery_tool_is_strict_and_executes_exact_cas
        ; Alcotest.test_case
            "task recovery tool reconciles repair-required awaiting_verification"
            `Quick
            test_operator_task_recovery_reconciles_awaiting_verification_repair
        ] )
    ; ( "confirmation"
      , [ Alcotest.test_case
            "expired token is rejected"
            `Quick
            Test_operator_control_confirm.test_confirm_rejects_expired_token
        ; Alcotest.test_case
            "unknown decision value is rejected"
            `Quick
            Test_operator_control_confirm.test_confirm_rejects_unknown_decision
        ; Alcotest.test_case
            "a confirmed keeper message delegates by Keeper name"
            `Quick
            Test_operator_control_confirm.test_confirmed_keeper_message_delegates_by_keeper_name
        ; Alcotest.test_case
            "unauthorized keeper confirm returns typed Policy_rejected"
            `Quick
            Test_operator_control_confirm.test_confirm_keeper_policy_rejection_is_typed
        ] )
    ]
;;
