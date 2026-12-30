open Masc
open Test_workspace_fixture

let cancelled_reason config task_id =
  match find_task config task_id with
  | Some { task_status = Masc_domain.Cancelled { reason; _ }; _ } -> reason
  | Some _ | None -> Alcotest.fail (task_id ^ " must be cancelled")

let message_log_has config content =
  List.exists
    (fun (message : Masc_domain.message) -> String.equal message.content content)
    (Workspace.get_all_messages_raw config ~since_seq:0)

(* The holder's cancel ends the Task at once, with the reason on the record
   and in the message log. Driven through the real hooks installed at the top
   of this file. *)
let test_holder_cancel_ends_the_task () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Stop me" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Cancel ~reason:"the defect no longer reproduces" ()
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "a cancel with a reason must be accepted");
    Alcotest.(check (option string)) "the Cancelled record carries the reason"
      (Some "the defect no longer reproduces")
      (cancelled_reason config "task-001");
    Alcotest.(check bool) "the message log carries the reason" true
      (message_log_has config "Cancelled task-001 - the defect no longer reproduces"))

(* A submission waiting on its verdict is the producer's own, so withdrawing
   it ends the Task the same way. The verdict that would have answered it has
   nothing left to answer. *)
let test_holder_cancel_of_a_pending_submission_ends_the_task () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Stop me" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Submit_for_verification ~notes:"evidence"
         ~prepare_verification_request:(Verification_protocol.prepare_submit_request ~config)
         ()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let verification_id = verification_id_for_task config "task-001" in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Cancel ~reason:"the defect no longer reproduces" ()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    Alcotest.(check (option string)) "the Cancelled record carries the reason"
      (Some "the defect no longer reproduces")
      (cancelled_reason config "task-001");
    Alcotest.(check bool) "a verdict on the withdrawn submission does not commit" true
      (Result.is_error
         (Workspace.commit_verdict_r config ~task_id:"task-001" ~verification_id
            ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
            ~verdict:Masc_domain.Verdict_approved ()));
    Alcotest.(check (option string)) "and the Task stays cancelled"
      (Some "the defect no longer reproduces")
      (cancelled_reason config "task-001"))

(* [reason] is optional on this entry point while handoff_context.summary is
   required for every exit-class action, so a caller can put the whole
   explanation in the summary — the tool schema tells it to. Reading only
   [reason] refused exactly that call while the message log would have
   announced it with the summary as its reason. *)
let test_cancel_takes_its_reason_from_the_handoff_summary () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Stop me" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (match
       Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
         ~action:Masc_domain.Cancel
         ~handoff_context:
           { summary = "the premise this rests on is gone"
           ; reason = None
           ; next_step = None
           ; failure_mode = None
           ; evidence_refs = []
           ; updated_at = None
           ; updated_by = None
           }
         ()
     with
     | Ok _ -> ()
     | Error e ->
       Alcotest.fail
         ("a cancellation explained in its summary must be accepted: "
          ^ Masc_domain.masc_error_to_string e));
    Alcotest.(check (option string)) "the summary is the Cancelled record's reason"
      (Some "the premise this rests on is gone")
      (cancelled_reason config "task-001");
    Alcotest.(check bool) "the summary is what the message log announces" true
      (message_log_has config "Cancelled task-001 - the premise this rests on is gone"))

let operator_cancel_body config =
  [ "task_id", `String "task-001"
  ; "reason", `String "wrong scope"
  ; "expected_workspace", `Assoc
      [ "base_path", `String (Unix.realpath config.Workspace.base_path)
      ; "masc_root", `String (Unix.realpath (Workspace.masc_dir config)) ] ]

let test_operator_cancel_clears_owner_and_is_idempotent () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"Operator cancel" ~priority:1 ~description:"");
    ignore (Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] ());
    ignore (Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" ());
    let require_ok = function
      | Ok value -> value
      | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
    in
    ignore (require_ok (Workspace.transition_task_r config ~agent_name:test_agent_a
      ~task_id:"task-001" ~action:Masc_domain.Start ()));
    (* An ordinary different agent still cannot cancel this Task. *)
    Alcotest.(check bool) "agent ownership is preserved" true
      (Result.is_error (Workspace.transition_task_r config ~agent_name:"masc-tui"
        ~task_id:"task-001" ~action:Masc_domain.Cancel ~reason:"wrong scope" ()));
    let body = `Assoc (operator_cancel_body config) in
    let commit () =
      Server_routes_http_routes_verification.For_testing.commit_operator_cancel_json
        ~config ~operator_id:"operator-test" body |> require_ok
    in
    let cancelled_workers = ref [] in
    let previous_hook = Atomic.exchange Workspace_hooks.hebbian_on_task_cancelled_fn
      (fun _config ~agent_name ~active_agents:_ ->
        cancelled_workers := agent_name :: !cancelled_workers) in
    let outcome = Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.hebbian_on_task_cancelled_fn previous_hook)
      commit in
    Alcotest.(check (list string)) "worker cleanup targets the former owner"
      [test_agent_a] !cancelled_workers;
    let open Yojson.Safe.Util in
    Alcotest.(check bool) "cancellation committed" false (outcome |> member "noop" |> to_bool);
    Alcotest.(check string) "receipt identifies the Task" "task-001" (outcome |> member "task_id" |> to_string);
    Alcotest.(check string) "receipt identifies cancellation" "cancel" (outcome |> member "action" |> to_string);
    (match find_task config "task-001" with
     | Some { task_status = Masc_domain.Cancelled { cancelled_by; reason; _ }; _ } ->
       Alcotest.(check string) "actual operator" "operator-test" cancelled_by;
       Alcotest.(check (option string)) "operator reason" (Some "wrong scope") reason
     | Some _ | None -> Alcotest.fail "Task was not cancelled");
    let owner_path = Filename.concat (Workspace.agents_dir config)
      (Workspace.safe_filename test_agent_a ^ ".json") in
    (match Workspace.read_json config owner_path |> Masc_domain.agent_of_yojson with
     | Ok owner -> Alcotest.(check (option string)) "former owner released" None owner.current_task
     | Error message -> Alcotest.fail message);
    let committed = Workspace.read_backlog config in
    let retry = commit () in
    Alcotest.(check bool) "retry is a no-op" true (retry |> member "noop" |> to_bool);
    Alcotest.(check int) "retry does not write" committed.version
      (Workspace.read_backlog config).version)

let test_operator_cancel_refuses_invalid_requests_without_write () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"Keep me" ~priority:1 ~description:"");
    let fields = operator_cancel_body config in
    let before = Workspace.read_backlog config in
    List.iter (fun fields ->
      let result = Server_routes_http_routes_verification.For_testing.commit_operator_cancel_json
        ~config ~operator_id:"operator-test" (`Assoc fields) in
      Alcotest.(check bool) "request refused" true (Result.is_error result);
      Alcotest.(check int) "refusal has no write" before.version
        (Workspace.read_backlog config).version)
      [ List.remove_assoc "expected_workspace" fields
      ; ("operator_id", `String test_agent_a) :: fields
      ; ("agent_name", `String test_agent_a) :: fields
      ; ("task_id", `String "task-002") :: fields
      ; ("expected_workspace", `Assoc [ "base_path", `String "/different";
           "masc_root", `String "/different/.masc" ]) ::
          List.remove_assoc "expected_workspace" fields ])

let test_operator_cancel_pending_submission_refuses_late_verdict () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"Withdraw evidence" ~priority:1 ~description:"");
    ignore (Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] ());
    ignore (Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" ());
    (match Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
      ~action:Masc_domain.Submit_for_verification ~notes:"evidence"
      ~handoff_context:{ summary = "owner evidence"; reason = None; next_step = None;
        failure_mode = None; evidence_refs = [];
        updated_at = Some "2026-10-21T00:00:00Z"; updated_by = Some test_agent_a }
      ~prepare_verification_request:(Verification_protocol.prepare_submit_request ~config) () with
     | Ok _ -> () | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let verification_id = verification_id_for_task config "task-001" in
    let before = find_task config "task-001" in
    (match Workspace.cancel_task_as_operator_r config ~operator_id:"operator-test"
      ~task_id:"task-001" ~reason:"wrong scope" () with
     | Ok _ -> () | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    Alcotest.(check bool) "owner handoff evidence is preserved" true
      (Option.map (fun (task : Masc_domain.task) -> task.handoff_context) before
       = Option.map (fun (task : Masc_domain.task) -> task.handoff_context)
           (find_task config "task-001"));
    Alcotest.(check bool) "late verdict cannot undo cancellation" true
      (Result.is_error (Workspace.commit_verdict_r config ~task_id:"task-001" ~verification_id
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:Masc_domain.Verdict_approved ())))

let suites =
  [ ( "cancel"
    , [ Alcotest.test_case "operator cancel clears owner and is idempotent" `Quick
        test_operator_cancel_clears_owner_and_is_idempotent
      ; Alcotest.test_case "operator cancel rejects invalid requests without writes" `Quick
        test_operator_cancel_refuses_invalid_requests_without_write
      ; Alcotest.test_case "operator cancel pending evidence refuses late verdict" `Quick
        test_operator_cancel_pending_submission_refuses_late_verdict
      ; Alcotest.test_case "holder cancel ends the task" `Quick
        test_holder_cancel_ends_the_task
      ; Alcotest.test_case "holder cancel of a pending submission ends the task" `Quick
        test_holder_cancel_of_a_pending_submission_ends_the_task
      ; Alcotest.test_case "cancel takes its reason from the handoff summary" `Quick
        test_cancel_takes_its_reason_from_the_handoff_summary
      ] )
  ]
