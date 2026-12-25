open Masc
open Test_workspace_tasks_fixture

(* Every commit must advance [version] by exactly one, stamped at the single
   commit point rather than by caller convention. A caller that kept a manual
   bump would surface here as a +2 jump. *)
let test_backlog_version_monotonic_per_commit () =
  with_test_env
  @@ fun config ->
  let v0 = (Workspace.read_backlog config).version in
  write_tasks config [];
  let v1 = (Workspace.read_backlog config).version in
  Alcotest.(check int) "first commit bumps by exactly one" (v0 + 1) v1;
  write_tasks config [];
  let v2 = (Workspace.read_backlog config).version in
  Alcotest.(check int) "second commit bumps by exactly one" (v1 + 1) v2;
  ignore
    (Masc_test_deps.add_task config ~title:"revision probe" ~priority:1
       ~description:"edge clock");
  let v3 = (Workspace.read_backlog config).version in
  Alcotest.(check int) "task creation commits exactly one revision" (v2 + 1) v3
;;

(* [version] is the compare-and-swap token. A missing or malformed value fails
   the decode; it does not rewind the clock to 1. *)
let test_backlog_version_decode_contract () =
  let decode version =
    Masc_domain.backlog_of_yojson
      (`Assoc
        ((match version with
          | None -> []
          | Some value -> [ "version", value ])
         @ [ "tasks", `List []
           ; "last_updated", `String "2026-08-03T00:00:00Z"
           ; "pending_completion_rejections", `List []
           ; "delivered_completion_rejections", `List []
           ]))
  in
  (match decode (Some (`Int 899)) with
   | Ok backlog -> Alcotest.(check int) "a stated version is kept" 899 backlog.version
   | Error error -> Alcotest.failf "valid version must decode: %s" error);
  List.iter
    (fun (label, version) ->
       match decode version with
       | Ok backlog -> Alcotest.failf "%s decoded as %d" label backlog.version
       | Error _ -> ())
    [ "no version", None
    ; "a string", Some (`String "899")
    ; "a float", Some (`Float 899.0)
    ; "null", Some `Null
    ; "zero", Some (`Int 0)
    ; "a negative number", Some (`Int (-5))
    ]
;;

let assert_claimed_by config task_id agent_name =
  let task = task_by_id config task_id in
  match task.task_status with
  | Masc_domain.Claimed { assignee; _ } ->
    Alcotest.(check string) "claimed assignee" agent_name assignee
  | status ->
    Alcotest.failf
      "expected %s to be claimed, got %s"
      task_id
      (Masc_domain.task_status_to_string status)
;;

let test_cancel_task_claimed_by_self () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"claude" "task-001";
    ignore (ok (cancel config ~agent_name:"claude" ~reason:"Changed plans" "task-001"));
    match (task_by_id config "task-001").task_status with
    | Masc_domain.Cancelled { cancelled_by; reason; _ } ->
      Alcotest.(check string) "the holder is the canceller" "claude" cancelled_by;
      Alcotest.(check (option string)) "the reason is recorded" (Some "Changed plans") reason
    | status ->
      Alcotest.failf "task-001 is %s, not cancelled"
        (Masc_domain.task_status_to_string status))
;;

let test_cancel_task_claimed_by_other () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"gemini" "task-001";
    (match cancel config ~agent_name:"claude" ~reason:"not mine" "task-001" with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "another agent cancelled the holder's Task");
    assert_claimed_by config "task-001" "gemini")
;;

let test_cancel_task_nonexistent () =
  with_test_env (fun config ->
    match cancel config ~agent_name:"claude" ~reason:"no such Task" "task-999" with
    | Error (Masc_domain.Task (Masc_domain.Task_error.NotFound _)) -> ()
    | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
    | Ok _ -> Alcotest.fail "a Task that does not exist was cancelled")
;;

let test_cancel_done_task () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"claude" "task-001";
    complete config ~agent_name:"claude" "task-001";
    match cancel config ~agent_name:"claude" ~reason:"too late" "task-001" with
    | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
    | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
    | Ok _ -> Alcotest.fail "a finished Task was cancelled")
;;

let status_name config task_id =
  Masc_domain.task_status_to_string (task_by_id config task_id).task_status
;;

let test_transition_claim_then_start () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let move action =
      ignore
        (ok
           (Workspace.transition_task_r config ~agent_name:"claude" ~task_id:"task-001"
              ~action ()));
      status_name config "task-001"
    in
    Alcotest.(check string) "claimed" "claimed" (move Masc_domain.Claim);
    Alcotest.(check string) "started" "in_progress" (move Masc_domain.Start))
;;

let test_transition_release () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"claude" "task-001";
    ignore
      (ok (Workspace.release_task_r config ~agent_name:"claude" ~task_id:"task-001" ()));
    Alcotest.(check string) "back to todo" "todo" (status_name config "task-001"))
;;

let test_transition_release_rejects_non_owner () =
  with_test_env (fun config ->
    ignore
      (Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[ "test" ] ());
    let claude = find_agent_name_by_prefix config "claude" in
    let gemini = find_agent_name_by_prefix config "gemini" in
    let _ = Masc_test_deps.add_task config ~title:"Owned task" ~priority:1 ~description:"" in
    claim config ~agent_name:claude "task-001";
    (match Workspace.release_task_r config ~agent_name:gemini ~task_id:"task-001" () with
     | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { reason = Current_owner_required _; _ })) -> ()
     | Ok _ -> Alcotest.fail "non-owner released another agent's task"
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    assert_claimed_by config "task-001" claude)
;;

let test_operator_task_recovery_requires_exact_owner_and_version () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ =
      Masc_test_deps.add_task config ~title:"Operator recovery task" ~priority:1 ~description:""
    in
    claim config ~agent_name:claude "task-001";
    let observed_version = (Workspace.read_backlog config).version in
    (match
       Workspace.recover_owned_task_to_todo_r
         config
         ~operator_actor:"operator"
         ~task_id:"task-001"
         ~expected_assignee:claude
         ~expected_version:(observed_version + 1)
         ~reason:"owner session is irrecoverable"
         ()
     with
     | Error
         (Masc_domain.Task
            (Masc_domain.Task_error.BacklogVersionConflict { expected; actual })) ->
       Alcotest.(check int) "version the operator named" (observed_version + 1) expected;
       Alcotest.(check int) "version the backlog is at" observed_version actual
     | Ok _ -> Alcotest.fail "recovery accepted a stale backlog version"
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    assert_claimed_by config "task-001" claude;
    (match
       Workspace.recover_owned_task_to_todo_r
         config
         ~operator_actor:"operator"
         ~task_id:"task-001"
         ~expected_assignee:"different-owner"
         ~expected_version:observed_version
         ~reason:"owner session is irrecoverable"
         ()
     with
     | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
     | Ok _ -> Alcotest.fail "recovery accepted a different persisted owner"
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err));
    assert_claimed_by config "task-001" claude;
    let recovered =
      match
        Workspace.recover_owned_task_to_todo_r
          config
          ~operator_actor:"operator"
          ~task_id:"task-001"
          ~expected_assignee:claude
          ~expected_version:observed_version
          ~reason:"owner session is irrecoverable"
          ()
      with
      | Ok recovered -> recovered
      | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
    in
    Alcotest.(check string) "recovered task id" "task-001" recovered.task_id;
    Alcotest.(check string) "recovered exact owner" claude recovered.previous_assignee;
    Alcotest.(check int)
      "backlog version advanced exactly once"
      (observed_version + 1)
      recovered.backlog_version;
    let task = task_by_id config "task-001" in
    Alcotest.(check string)
      "recovered task is claimable"
      "todo"
      (Masc_domain.task_status_to_string task.task_status))
;;

let test_transition_release_rejects_name_shape_aliases () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"claude" "task-001";
    List.iter
      (fun alias ->
         match
           Workspace.release_task_r config ~agent_name:alias ~task_id:"task-001" ()
         with
         | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { reason = Current_owner_required _; _ })) -> ()
         | Ok _ -> Alcotest.failf "name-shape alias %s gained owner authority" alias
         | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e))
      [ "keeper-claude-agent"; "claude-happy-shark" ];
    assert_claimed_by config "task-001" "claude")
;;

(* A move that changes nothing answers [Ok] and commits nothing. *)
let commits_nothing config label move =
  let before = Workspace.read_backlog config in
  ignore (ok (move ()));
  Alcotest.(check int) label before.version (Workspace.read_backlog config).version
;;

let test_transition_release_todo_noop () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    commits_nothing config "releasing a Task nobody holds" (fun () ->
      Workspace.release_task_r config ~agent_name:"claude" ~task_id:"task-001" ()))
;;

let test_transition_invalid () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    (* Try to start without claiming first *)
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Start
        ()
    in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
    | _ -> Alcotest.fail "Expected TaskInvalidState")
;;

let test_transition_submit_typed_refusals () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"Submission ownership" ~priority:1 ~description:"");
    let refuse agent_name =
      Workspace.transition_task_r config ~agent_name ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ~notes:"reviewable evidence" ()
    in
    (match refuse "claude" with
     | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { task_id = "task-001"; requested_agent = "claude"; task_status = Todo
         ; action = Submit_for_verification; reason = Claim_required
         ; valid_next_actions })) ->
       Alcotest.(check bool) "Todo submission offers real lifecycle actions" true
         (valid_next_actions = [ Masc_domain.Claim; Masc_domain.Cancel ])
     | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
     | Ok _ -> Alcotest.fail "unclaimed submission was accepted");
    let now = Masc_domain.now_iso () in
    List.iter
      (fun status ->
         update_task config "task-001" (fun task -> { task with task_status = status });
         let before = Workspace.read_backlog config in
         (match refuse "intruder" with
          | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
              { task_id = "task-001"; requested_agent = "intruder"; task_status
              ; action = Submit_for_verification
              ; reason = Current_owner_required { current_assignee = "claude" }
              ; valid_next_actions = [] })) ->
            Alcotest.(check bool) "refusal describes the authoritative status" true
              (task_status = status)
          | Error err -> Alcotest.fail (Masc_domain.masc_error_to_string err)
          | Ok _ -> Alcotest.fail "another actor submitted the holder's work");
         Alcotest.(check bool) "refusal leaves the backlog unchanged" true
           (Workspace.read_backlog config = before))
      [ Masc_domain.Claimed { assignee = "claude"; claimed_at = now }
      ; Masc_domain.InProgress { assignee = "claude"; started_at = now }
      ; Masc_domain.AwaitingVerification
          { assignee = "claude"; started_at = now; submitted_at = now
          ; verification_id = "vrf-held" }
      ])
;;

let test_transition_submit_for_verification_requires_notes () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"claude" "task-001";
    let submit ?notes () =
      Workspace.transition_task_r config ~agent_name:"claude" ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ?notes ()
    in
    (match submit () with
     | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) -> ()
     | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
     | Ok _ -> Alcotest.fail "a submission without notes was accepted");
    ignore (ok (submit ~notes:"what was done" ()));
    Alcotest.(check string) "the notes were all it lacked" "awaiting_verification"
      (status_name config "task-001"))
;;

let test_transition_version_mismatch () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let observed_version = (Workspace.read_backlog config).version in
    (* Pass wrong expected version *)
    let result =
      Workspace.transition_task_r
        config
        ~agent_name:"claude"
        ~task_id:"task-001"
        ~action:Masc_domain.Claim
        ~expected_version:999
        ()
    in
    match result with
    | Error (Masc_domain.Task
               (Masc_domain.Task_error.BacklogVersionConflict { expected; actual })) ->
      Alcotest.(check int) "requested backlog version" 999 expected;
      Alcotest.(check int) "authoritative backlog version" observed_version actual;
      Alcotest.(check int) "rejected transition did not commit" observed_version
        (Workspace.read_backlog config).version
    | _ -> Alcotest.fail "Expected typed backlog version conflict")
;;

let test_transition_done_idempotent () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"claude" "task-001";
    complete config ~agent_name:"claude" "task-001";
    Alcotest.(check string) "done" "done" (status_name config "task-001");
    commits_nothing config "a second completion" (fun () ->
      Workspace.transition_task_r config ~agent_name:"claude" ~task_id:"task-001"
        ~action:Masc_domain.Done_action ()))
;;

let test_transition_cancel_idempotent () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    ignore (ok (cancel config ~agent_name:"claude" ~reason:"no longer needed" "task-001"));
    Alcotest.(check string) "cancelled" "cancelled" (status_name config "task-001");
    commits_nothing config "a second cancel" (fun () ->
      cancel config ~agent_name:"claude" "task-001"))
;;

let suites =
  [ ( "transitions and cancels"
    , [ Alcotest.test_case "the holder cancels" `Quick test_cancel_task_claimed_by_self
      ; Alcotest.test_case "another agent cannot cancel" `Quick test_cancel_task_claimed_by_other
      ; Alcotest.test_case "cancel of a missing Task" `Quick test_cancel_task_nonexistent
      ; Alcotest.test_case "cancel of a finished Task" `Quick test_cancel_done_task
      ; Alcotest.test_case "claim then start" `Quick test_transition_claim_then_start
      ; Alcotest.test_case "release" `Quick test_transition_release
      ; Alcotest.test_case
            "release rejects non-owner"
            `Quick
            test_transition_release_rejects_non_owner
      ; Alcotest.test_case
            "operator recovery requires exact owner and version"
            `Quick
            test_operator_task_recovery_requires_exact_owner_and_version
      ; Alcotest.test_case
            "release rejects name-shape aliases"
            `Quick
            test_transition_release_rejects_name_shape_aliases
      ; Alcotest.test_case "release todo no-op" `Quick test_transition_release_todo_noop
      ; Alcotest.test_case "start needs a claim" `Quick test_transition_invalid
      ; Alcotest.test_case
            "submit_for_verification requires notes"
            `Quick
            test_transition_submit_for_verification_requires_notes
      ; Alcotest.test_case "submit refusal retains typed lifecycle authority" `Quick
            test_transition_submit_typed_refusals
      ; Alcotest.test_case "version mismatch" `Quick test_transition_version_mismatch
      ; Alcotest.test_case "done idempotent" `Quick test_transition_done_idempotent
      ; Alcotest.test_case "cancel idempotent" `Quick test_transition_cancel_idempotent
      ; Alcotest.test_case
            "version bumps exactly once per commit"
            `Quick
            test_backlog_version_monotonic_per_commit
      ; Alcotest.test_case
            "decode: missing or corrupt version fails closed"
            `Quick
            test_backlog_version_decode_contract
      ] )
  ]
