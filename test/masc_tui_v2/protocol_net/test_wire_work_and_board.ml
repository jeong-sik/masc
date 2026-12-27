open Masc_tui_core
open Masc_tui_protocol
open Test_protocol_net_fixture

(* One verification request as [Query.verificationRequests] answers it. *)
let verification_graphql_row ?(evidence = []) ?evidence_error ?aggregate state =
  let nullable = function None -> `Null | Some text -> `String text in
  `Assoc
    [ "requestId", `String "v"
    ; "taskId", `String "t"
    ; "taskTitle", `String "Change tempo"
    ; "createdAt", `String "2026-11-21T18:30:00Z"
    ; "submittedBy", `String "composer"
    ; "completionContract", `List []
    ; "requiredArtifacts", `List []
    ; "submittedEvidence", `List (List.map (fun line -> `String line) evidence)
    ; "submittedEvidenceError", nullable evidence_error
    ; "evidenceProjectionError", nullable aggregate
    ; "review",
      `Assoc [ "state", `String state; "detail", `String ""; "actor", `String "reviewer" ]
    ]

let verification_graphql_page
    ?(requests = []) ?backlog_error ?backlog_recovery ?awaiting_unresolved_total
    ?(unreadable_total = 0) ?(truncated = false) () =
  let nullable = function None -> `Null | Some text -> `String text in
  `Assoc
    [ "data",
      `Assoc
        [ "verificationRequests",
          `Assoc
            [ "truncated", `Bool truncated
            ; "requests", `List requests
            ; "backlogError", nullable backlog_error
            ; "backlogRecovery", nullable backlog_recovery
            ; "awaitingUnresolvedTotal",
              (match awaiting_unresolved_total with None -> `Null | Some n -> `Int n)
            ; "unreadableTotal", `Int unreadable_total
            ]
        ]
    ]

(* 3. Goal phase, Task strict priority, Verification, Schedules, Asks, Approvals, 15 Candle events *)
let test_verification_outcome_and_evidence () =
  let open Wire_verification in
  let request ?evidence ?evidence_error ?aggregate state =
    match
      (expect_ok "verification snapshot"
         (decode_verification_snapshot
            (verification_graphql_page
               ~requests:[ verification_graphql_row ?evidence ?evidence_error ?aggregate state ]
               ()))).requests
    with
    | [ request ] -> request
    | other -> Alcotest.failf "expected one request, got %d" (List.length other)
  in
  let aggregate = "required artifacts unreadable" in
  let known = request ~aggregate "APPROVED" in
  Alcotest.(check bool) "other field failed, submission still known empty" true
    (known.submitted_evidence = Submitted []);
  Alcotest.(check bool) "approval survives the evidence warning" true
    (verification_outcome known = Verification_passed);
  Alcotest.(check bool) "a running review remains pending" true
    (verification_outcome (request ~aggregate "RUNNING") = Verification_pending);
  let rejected = request ~evidence_error:"cannot read" "REJECTED" in
  Alcotest.(check bool) "explicit rejection and unreadable evidence coexist" true
    (verification_outcome rejected = Verification_rejected
     && rejected.submitted_evidence = Submission_gap (Submission_unavailable "cannot read"));
  List.iter (fun state ->
    Alcotest.(check bool) state true
      (verification_outcome (request ~aggregate state) = Verification_without_verdict))
    ["FAILED"; "COMMIT_FAILED"; "EXECUTION_REPAIR_REQUIRED"; "UNAVAILABLE"; "NOT_REVIEWED";
     "CANCELLED"];
  Alcotest.(check bool) "a verdict that came after the Task was closed is not a stopped review" true
    (verification_outcome (request ~aggregate "SUPERSEDED") = Verification_superseded)

(* The answer to the read of one Goal whose verification record says
   [completion]. *)
let goal_completion_answer ?(phase = "AWAITING_CONFIRMATION") completion =
  parse_json
    (Printf.sprintf
       {|{ "data": { "node": {
             "__typename": "Goal",
             "id": "node-goal-1",
             "phase": { "kind": "%s" },
             "verification": {
               "__typename": "GoalVerificationRecord",
               "completion": %s
             }
         } } }|}
       phase completion)

let goal_verdict_json =
  {|{
      "requestId": "req-1",
      "verificationRunId": "run-1",
      "criterion": { "revision": "rev-3" },
      "actor": "verifier",
      "recordedAt": "2026-12-25T01:02:03Z",
      "evidence": { "__typename": "EvidenceNote", "reference": "All 12 checks passed." }
    }|}

let goal_proof : Wire_goal_confirmation.proof =
  {
    goal_node_id = "node-goal-1";
    criterion_revision = "rev-3";
    request_id = "req-1";
    verification_run_id = "run-1";
    actor = "verifier";
    recorded_at = "2026-12-25T01:02:03Z";
    evidence = "All 12 checks passed.";
  }

let test_goal_standing () =
  let check_standing ?phase label expected completion =
    Alcotest.(check bool) label true
      (expect_ok label
         (Wire_goal_confirmation.decode_standing
            (goal_completion_answer ?phase completion))
      = expected)
  in
  check_standing "a proof of the criterion the Goal has"
    (Wire_goal_confirmation.Proven goal_proof)
    (Printf.sprintf {|{ "__typename": "GoalProofProven", "verdict": %s }|}
       goal_verdict_json);
  check_standing "a recorded confirmation keeps the proof it named"
    (Wire_goal_confirmation.Confirmed_unfinished goal_proof)
    (Printf.sprintf {|{ "__typename": "GoalHumanConfirmed", "verdict": %s }|}
       goal_verdict_json);
  List.iter
    (fun (label, completion) ->
      check_standing label Wire_goal_confirmation.Unproven completion)
    [
      ("no review was asked for", {|{ "__typename": "GoalCompletionIdle", "idle": true }|});
      ( "the review is not finished",
        {|{ "__typename": "GoalProofPending", "requestedAt": "2026-12-25T01:00:00Z" }|} );
      ( "the verifier refuted the Goal",
        {|{ "__typename": "GoalProofRefuted", "reason": "2 checks failed" }|} );
      ( "the proof is of an older criterion",
        {|{ "__typename": "GoalStaleCriterion",
            "historicalCompletion": {
              "__typename": "GoalHistoricalProofProven",
              "verdict": { "recordedAt": "2026-12-25T01:02:03Z" } } }|} );
      ( "an older criterion with no verdict",
        {|{ "__typename": "GoalStaleCriterion", "historicalCompletion": null }|} );
    ];
  (* The dialog opens on a row of the list, and the Goal may have moved since. *)
  check_standing ~phase:"COMPLETED" "another person confirmed the Goal"
    Wire_goal_confirmation.Not_waiting
    (Printf.sprintf {|{ "__typename": "GoalHumanConfirmed", "verdict": %s }|}
       goal_verdict_json);
  check_standing ~phase:"PAUSED" "the proven Goal was paused"
    Wire_goal_confirmation.Not_waiting
    (Printf.sprintf {|{ "__typename": "GoalProofProven", "verdict": %s }|}
       goal_verdict_json);
  List.iter
    (fun (label, answer) ->
      ignore
        (expect_err label (Wire_goal_confirmation.decode_standing answer)
          : string))
    [
      ("the server has no such Goal", parse_json {|{ "data": { "node": null } }|});
      ( "the server cannot read the ledger",
        parse_json
          {|{ "data": { "node": {
                "__typename": "Goal",
                "id": "node-goal-1",
                "phase": { "kind": "AWAITING_CONFIRMATION" },
                "verification": {
                  "__typename": "GoalVerificationLedgerError",
                  "detail": "goal_verifications.json is not JSON"
                }
            } } }|} );
      ( "a completion this client does not know",
        goal_completion_answer {|{ "__typename": "GoalProofDisputed" }|} );
    ]

let test_goal_confirmation_names_the_proof () =
  let input =
    Wire_goal_confirmation.confirm_body goal_proof
    |> json_field "variables" |> json_field "input"
  in
  Alcotest.(check string) "the input holds the ids of the proof"
    {|{"criterionRevision":"rev-3","goalId":"node-goal-1","requestId":"req-1","verificationRunId":"run-1"}|}
    (Yojson.Safe.to_string (Yojson.Safe.sort input));
  expect_ok "the Goal is completed"
    (Wire_goal_confirmation.decode_confirmed
       (parse_json
          {|{ "data": { "confirmGoal": {
                "__typename": "GoalConfirmed", "goal": { "id": "node-goal-1" }
            } } }|}));
  let reason = "the Goal has another proof" in
  Alcotest.(check string) "a refusal answers the server's reason" reason
    (expect_err "a refusal"
       (Wire_goal_confirmation.decode_confirmed
          (parse_json
             (Printf.sprintf
                {|{ "data": { "confirmGoal": {
                      "__typename": "GoalConfirmationFailed", "detail": %S
                  } } }|}
                reason))))

let test_wire_work () =
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let read_goal kind resume =
    let resume_phase = match resume with None -> `Null | Some name -> `String name in
    let json = Printf.sprintf
      {|{
        "data": {
          "planning": {
            "__typename": "PlanningSnapshot",
            "goals": [
              {
                "id": "node-goal-1",
                "goalId": "goal-1",
                "criterionRevision": "rev-3",
                "measurement": { "__typename": "GoalMeasurementNotRecorded", "criterionRevision": "rev-3" },
                "title": "Ship MASC TUI v2",
                "measure": { "__typename": "GoalDoneWhenMeasure", "condition": "All 6 workspaces pass visual gate" },
                "procedure": "Run capture_tui.py",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": %S, "resumePhase": %s },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewViable", "reason": "explicit" },
                "verification": { "__typename": "GoalVerificationRecord", "completion": { "__typename": "GoalCompletionIdle", "idle": true } }
              }
            ],
            "taskBacklog": { "todo": 0, "claimed": 0, "inProgress": 0, "awaitingVerification": 0, "done": 0, "cancelled": 0 }
          }
        }
      }|} kind (Yojson.Safe.to_string resume_phase)
    in
    Wire_planning.decode_planning_graphql (parse_json json)
  in
  let check_resume kind expected =
    let snapshot, _ = expect_ok kind (read_goal kind (Some "VERIFYING")) in
    match snapshot.goals with
    | [ goal ] ->
        Alcotest.(check string) "id for transitions" "goal-1" goal.id;
        Alcotest.(check string) "node for confirmation" "node-goal-1" goal.node_id;
        Alcotest.(check bool) "resume verification" true (goal.phase = expected)
    | _ -> Alcotest.fail "expected the queried Goal"
  in
  check_resume "PAUSED" (Wire_goals.Paused Wire_goals.Resume_verifying);
  check_resume "BLOCKED" (Wire_goals.Blocked Wire_goals.Resume_verifying);
  List.iter
    (fun (kind, resume) ->
       ignore (expect_err ("invalid resumePhase for " ^ kind) (read_goal kind resume) : string))
    [ "PAUSED", None; "BLOCKED", None; "EXECUTING", Some "VERIFYING" ];
  (* Task missing priority MUST fail (zero silent default) *)
  ignore
    (expect_err "reject task missing priority"
       (Wire_tasks.decode_task (parse_json {|{ "id": "t-1", "title": "No prio", "status": "todo" }|}))
      : string);
  let task_linked =
    expect_ok "linked task"
      (Wire_tasks.decode_task
         (parse_json
            {|{
              "id": "task-10", "title": "Verify", "priority": 2, "goal_id": "goal-1",
              "contract": { "completion_contract": ["설치, 재실행 성공"] },
              "status": "awaiting_verification", "assignee": "m2", "started_at": "2026-11-21T18:00:00Z", "submitted_at": "2026-11-21T18:30:00Z", "verification_id": "ver-99"
            }|}))
  in
  ignore (expect_err "already linked refused" (Wire_tasks.check_goal_link_assignable task_linked) : string);
  (match task_linked.contract with
   | Some { completion_contract; required_evidence = [] } ->
       Alcotest.(check (list string)) "criteria in the task row"
         [ "설치, 재실행 성공" ] completion_contract
   | Some _ | None -> Alcotest.fail "An omitted evidence list needs no entries");
  ignore
    (expect_err "malformed task evidence"
       (Wire_tasks.decode_task
          (parse_json
             {|{"id":"task-12","title":"Verify","priority":2,"status":"todo",
                "contract":{"required_evidence":[false]}}|})) : string);
  (* A row's unanswered rejection. Absent and null are none; the commit time
     and the delivery are read; any other shape does not decode. *)
  Alcotest.(check bool) "a row without the field carries no rejection" true
    (Option.is_none task_linked.Wire_tasks.unanswered_rejection);
  let row_with rejection =
    Wire_tasks.decode_task
      (parse_json
         (Printf.sprintf
            {|{ "id": "task-11", "title": "Sent back", "priority": 2,
                "status": "in_progress", "assignee": "m2",
                "started_at": "2026-11-21T18:00:00Z",
                "unanswered_rejection": %s }|}
            rejection))
  in
  let rejection_of label rejection =
    (expect_ok label (row_with rejection)).Wire_tasks.unanswered_rejection
  in
  Alcotest.(check bool) "null is no rejection" true
    (Option.is_none (rejection_of "null rejection" "null"));
  Alcotest.(check bool) "a delivered rejection" true
    (rejection_of "delivered rejection"
       {|{ "verification_id": "vrf-1",
           "authority": { "kind": "system_llm_agent", "actor": "run-1" },
           "committed_at": "2026-11-22T00:00:00Z", "delivery": "delivered" }|}
     = Some
         { Wire_tasks.committed_at = "2026-11-22T00:00:00Z"
         ; delivery = Wire_tasks.Delivered
         });
  Alcotest.(check bool) "a rejection still to be delivered" true
    (rejection_of "waiting rejection"
       {|{ "committed_at": "2026-11-22T00:00:00Z", "delivery": "awaiting_delivery" }|}
     = Some
         { Wire_tasks.committed_at = "2026-11-22T00:00:00Z"
         ; delivery = Wire_tasks.Awaiting_delivery
         });
  List.iter
    (fun (label, rejection) ->
      ignore (expect_err label (row_with rejection) : string))
    [ ( "reject an unknown delivery"
      , {|{ "committed_at": "2026-11-22T00:00:00Z", "delivery": "read" }|} )
    ; "reject a rejection without a delivery", {|{ "committed_at": "2026-11-22T00:00:00Z" }|}
    ; "reject a rejection without a commit time", {|{ "delivery": "delivered" }|}
    ; "reject a blank commit time", {|{ "committed_at": " ", "delivery": "delivered" }|}
    ; "reject a rejection that is not an object", {|"delivered"|}
    ];
  (* Verification requests with review state + strict verdict allowlist *)
  let ver_reqs =
    expect_ok "verification requests"
      (Wire_verification.decode_verification_snapshot
         (verification_graphql_page
            ~requests:[ verification_graphql_row ~evidence:[ "test.log" ] "RUNNING" ]
            ()))
  in
  Alcotest.(check int) "1 verification req" 1 (List.length ver_reqs.requests);
  Alcotest.(check (option int)) "no unreadable record is a count of zero" (Some 0)
    ver_reqs.coverage.unreadable_total;
  let recovered =
    expect_ok "recovered verification backlog"
      (Wire_verification.decode_verification_snapshot
         (verification_graphql_page ~backlog_recovery:"last durable backlog"
            ~awaiting_unresolved_total:7 ~unreadable_total:2 ~truncated:true ()))
  in
  Alcotest.(check bool) "recovery provenance" true
    (recovered.coverage.backlog_issue = Some (Wire_verification.Backlog_recovered "last durable backlog"));
  Alcotest.(check (option int)) "exact unresolved total outside the current page"
    (Some 7) recovered.coverage.awaiting_unresolved_total;
  Alcotest.(check (option int)) "unreadable records" (Some 2) recovered.coverage.unreadable_total;
  Alcotest.(check bool) "additional rows exist" true recovered.coverage.truncated;
  let verdict_json =
    Wire_verification.encode_verification_verdict ~task_id:"task-10"
      ~verification_id:"ver-99"
      ~verdict:(Wire_verification.Verdict_reject { reason = "missing test" })
      ~notes:(Some "please add")
  in
  Alcotest.(check (list string)) "verdict allowlist"
    [ "notes"; "reason"; "task_id"; "verdict"; "verification_id" ]
    (assoc_keys verdict_json);
  Alcotest.(check string) "verdict reject" "reject"
    (expect_ok "verdict" (Wire_common.required_nonblank_string verdict_json "verdict"));
  (* Schedules via GraphQL Query.scheduledAutomation page *)
  let scheds, next_cur =
    expect_ok "schedules"
      (Wire_schedules.decode_schedules_snapshot
         (parse_json
            {|{
              "data": {
                "scheduledAutomation": {
                  "__typename": "ScheduledAutomationPage",
                  "requestCount": 2,
                  "nextCursor": "cur-2",
                  "counts": { "due": 0 },
                  "wakeCounts": { "succeeded": 1, "failed": 0 },
                  "fsm": { "activeCount": 2 },
                  "requests": [
                    {
                      "scheduleInstanceId": "si-1",
                      "scheduleId": "sched-daily",
                      "status": "SCHEDULED",
                      "source": "OPERATOR_REQUEST",
                      "scheduledBy": { "actorId": "op-1" },
                      "requestedAt": 1795173500.0,
                      "createdAt": 1795173500.0,
                      "editedAt": null,
                      "dueAt": 1795260000.0,
                      "nextDueAt": 1795260000.0,
                      "recurrenceKind": "cron",
                      "recurrenceSummary": "0 9 * * *",
                      "payloadKind": "masc.keeper_wake",
                      "payloadSupport": "SUPPORTED",
                      "payloadTarget": "wkbl-growth",
                      "payloadKeeperName": "wkbl-growth",
                      "payloadSummary": "Daily standup",
                      "definition": {
                        "__typename": "ScheduleKeeperWakeDefinition",
                        "message": "Run the daily standup"
                      },
                      "lastWake": {
                        "dueAt": 1795173600.0,
                        "startedAt": 1795173600.0,
                        "finishedAt": 1795173605.0,
                        "status": "SUCCEEDED",
                        "error": null,
                        "keeperReactionEvidence": null
                      },
                      "keeperQueueEvidence": null,
                      "runnerHold": null
                    },
                    {
                      "scheduleInstanceId": "si-2",
                      "scheduleId": "sched-no-preview",
                      "status": "SCHEDULED",
                      "source": "OPERATOR_REQUEST",
                      "scheduledBy": { "actorId": "op-1" },
                      "requestedAt": 1795173500.0,
                      "createdAt": null,
                      "editedAt": null,
                      "dueAt": 1795260000.0,
                      "nextDueAt": null,
                      "recurrenceKind": "one_shot",
                      "recurrenceSummary": "once",
                      "payloadKind": "masc.keeper_wake",
                      "payloadSupport": "SUPPORTED",
                      "payloadTarget": null,
                      "payloadKeeperName": null,
                      "payloadSummary": null,
                      "definition": {
                        "__typename": "ScheduleOpaquePayloadDefinition",
                        "kind": "masc.keeper_wake"
                      },
                      "lastWake": null,
                      "keeperQueueEvidence": null,
                      "runnerHold": null
                    }
                  ]
                }
              }
            }|}))
  in
  Alcotest.(check (list string)) "both schedule identities survive an opaque payload definition"
    [ "sched-daily"; "sched-no-preview" ]
    (List.map (fun (row : Wire_schedules.schedule_row) -> row.schedule_id) scheds);
  let previews =
    List.map
      (fun (row : Wire_schedules.schedule_row) ->
        Option.bind row.observation (fun observation -> observation.payload_text))
      scheds
  in
  Alcotest.(check bool) "only KeeperWakeDefinition payloads have a prompt preview" true
    (previews = [ Some (Wire_schedules.Schedule_prompt "Run the daily standup"); None ]);
  Alcotest.(check (option string)) "next cursor" (Some "cur-2") next_cur;
  (* GraphQL ScheduledAutomationUnavailable is a failed read, not "no schedules". *)
  Alcotest.(check string) "unreadable schedule store is an error"
    "schedule store read failed: lock timeout"
    (expect_err "schedule store unavailable"
       (Wire_schedules.decode_schedules_snapshot
          (parse_json
             {|{
               "data": {
                 "scheduledAutomation": {
                   "__typename": "ScheduledAutomationUnavailable",
                   "detail": "schedule store read failed: lock timeout"
                 }
               }
             }|})));
  let unreadable =
    expect_ok "unreadable backlog receipt"
      (Wire_verification.decode_verification_snapshot
         (verification_graphql_page ~backlog_error:"backlog file corrupt"
            ~awaiting_unresolved_total:0 ~unreadable_total:2 ()))
  in
  Alcotest.(check bool) "unreadable backlog keeps the reason and independent scan count" true
    (unreadable.coverage.backlog_issue = Some (Wire_verification.Backlog_unreadable "backlog file corrupt")
     && unreadable.coverage.unreadable_total = Some 2);
  (* Ask answer uses "name" and tagged response *)
  let ask_ans =
    Wire_approvals.encode_ask_answer ~keeper:"wkbl-growth" ~ask_id:"ask-1"
      ~answers:[ ("q1", Wire_approvals.Ask_chose [ "c1" ]); ("q2", Wire_approvals.Ask_wrote "yes") ]
      ()
  in
  Alcotest.(check string) "ask answer name" "wkbl-growth"
    (expect_ok "name" (Wire_common.required_nonblank_string ask_ans "name"));
  (* Tool approvals GET reads the GraphQL answer, POST uses name + tool_call_id + approval_id + decision *)
  let approvals =
    expect_ok "tool approvals"
      (Wire_approvals.decode_tool_approvals
         (parse_json
            {|{
              "data": { "keeperToolApprovals": [
                { "keeperName": "k1", "toolCallId": "tc-1", "approvalId": "ap-1", "tool": "bash", "args": "{}", "question": "ok?", "because": "shell", "askedAt": 1795252000.0, "timeoutSec": 60.0, "viewerCanAnswer": false }
              ] }
            }|}))
  in
  Alcotest.(check (list bool)) "one approval, for another to answer" [ false ]
    (List.map (fun (row : Wire_approvals.held_tool_approval) -> row.viewer_can_answer) approvals);
  let ap_dec =
    Wire_approvals.encode_tool_approval_decision ~keeper:"k1" ~tool_call_id:"tc-1"
      ~approval_id:"ap-1" ~decision:Wire_approvals.Tool_deny ()
  in
  Alcotest.(check string) "decision deny" "deny"
    (expect_ok "decision" (Wire_common.required_nonblank_string ap_dec "decision"));
  (* The tool-approval answer, with the fields the route writes in
     server_routes_http_keeper_control.ml. *)
  let approval_answer ~settled ~remembered =
    Wire_approvals.decode_tool_approval_outcome
      (`Assoc
        [
          ("settled", `Bool settled);
          ("remembered", `Bool remembered);
          ("decision", `String "approve");
          ("actor", `String "operator");
        ])
  in
  Alcotest.(check bool) "settled answer" true
    (match
       expect_ok "settled" (approval_answer ~settled:true ~remembered:false)
     with
    | Wire_approvals.Tool_approval_settled -> true
    | Wire_approvals.Tool_approval_remembered | Wire_approvals.Tool_approval_no_waiting_call
      ->
        false);
  Alcotest.(check bool) "remembered answer" true
    (match
       expect_ok "remembered" (approval_answer ~settled:false ~remembered:true)
     with
    | Wire_approvals.Tool_approval_remembered -> true
    | Wire_approvals.Tool_approval_settled | Wire_approvals.Tool_approval_no_waiting_call
      ->
        false);
  Alcotest.(check bool) "answer no call took" true
    (match
       expect_ok "no waiting call"
         (approval_answer ~settled:false ~remembered:false)
     with
    | Wire_approvals.Tool_approval_no_waiting_call -> true
    | Wire_approvals.Tool_approval_settled | Wire_approvals.Tool_approval_remembered ->
        false);
  ignore
    (expect_err "settled and remembered"
       (approval_answer ~settled:true ~remembered:true));
  (* Real Candle Ledger (GraphQL Query.candleLedger): MISSING, no decay, all 15 event kinds *)
  let candle_path = Wire_candle.candle_ledger_path ~limit:50 () in
  Alcotest.(check bool) "candle_ledger_path uses GET /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" candle_path);
  Alcotest.(check bool) "candle_ledger_path <= 7500B" true
    (String.length candle_path <= 7500);
  let mk_candle_ev ~seq ~at_unix ~kind ?(goal_id = "null") ?(title = "null")
      ?(keeper = "null") ?(from_keeper = "null") ?(to_keeper = "null")
      ?(item = "null") ?(slot = "null") ?(choice = "null")
      ?(equipped = "null") ?(amount_milli = "null") ?(total_milli = "null")
      ?(reason = "null") ?(unattributed_reason = "null") ?(due_date = "null")
      ?(observation = "null") ?(diagnostic_hint = "null")
      ?(linked_task_count = "null") ?(candidate_task_count = "null")
      ?(candidate_keeper_count = "null") ?(task_count = "null")
      ?(half_life = "null") ?(allocations = "[]") () =
    Printf.sprintf
      {|{
        "seq": %d, "atUnix": %.1f, "kind": %S,
        "goalId": %s, "title": %s, "keeper": %s,
        "fromKeeper": %s, "toKeeper": %s, "item": %s,
        "slot": %s, "choice": %s, "equipped": %s,
        "amountMilli": %s, "totalMilli": %s, "reason": %s,
        "unattributedReason": %s, "dueDate": %s, "observation": %s,
        "diagnosticHint": %s, "linkedTaskCount": %s,
        "candidateTaskCount": %s, "candidateKeeperCount": %s,
        "taskCount": %s, "halfLife": %s, "allocations": %s
      }|}
      seq at_unix kind goal_id title keeper from_keeper to_keeper item slot
      choice equipped amount_milli total_milli reason unattributed_reason
      due_date observation diagnostic_hint linked_task_count
      candidate_task_count candidate_keeper_count task_count half_life
      allocations
  in
  let candle_events_json =
    String.concat ","
      [ mk_candle_ev ~seq:1 ~at_unix:1.0 ~kind:"PAID" ~goal_id:{|"g1"|}
          ~total_milli:{|"500"|}
          ~allocations:
            {|[{"keeper":"k1","amountMilli":"500","weight":1}]|} ()
      ; mk_candle_ev ~seq:2 ~at_unix:2.0 ~kind:"PURCHASED" ~keeper:{|"k1"|}
          ~item:{|"hat"|} ~amount_milli:{|"100"|} ~equipped:"true" ()
      ; mk_candle_ev ~seq:3 ~at_unix:3.0 ~kind:"GRANTED" ~keeper:{|"k1"|}
          ~amount_milli:{|"500"|} ~reason:{|"bonus"|} ()
      ; mk_candle_ev ~seq:4 ~at_unix:4.0 ~kind:"GIFTED" ~from_keeper:{|"k1"|}
          ~to_keeper:{|"k2"|} ~amount_milli:{|"50"|} ()
      ; mk_candle_ev ~seq:5 ~at_unix:5.0 ~kind:"GIFTED_ITEM"
          ~from_keeper:{|"k1"|} ~to_keeper:{|"k2"|} ~item:{|"hat"|} ()
      ; mk_candle_ev ~seq:6 ~at_unix:6.0 ~kind:"EQUIPPED" ~keeper:{|"k2"|}
          ~slot:{|"head"|} ~choice:{|"hat"|} ()
      ; mk_candle_ev ~seq:7 ~at_unix:7.0 ~kind:"HALF_LIFE_SET"
          ~half_life:
            {|{"mode":"DECAY","halfLifeHours":168}|} ()
      ; mk_candle_ev ~seq:8 ~at_unix:8.0 ~kind:"SNAPSHOT" ~goal_id:{|"g1"|}
          ~title:{|"Goal 1"|} ~linked_task_count:"2" ()
      ; mk_candle_ev ~seq:9 ~at_unix:9.0 ~kind:"PAYOUT_OWED" ~goal_id:{|"g1"|}
          ()
      ; mk_candle_ev ~seq:10 ~at_unix:10.0 ~kind:"CANDIDATES" ~goal_id:{|"g1"|}
          ~observation:{|"candidates"|} ~candidate_task_count:"2"
          ~candidate_keeper_count:"1" ()
      ; mk_candle_ev ~seq:11 ~at_unix:11.0 ~kind:"CANDIDATES_FENCED"
          ~goal_id:{|"g2"|} ~observation:{|"backlog_fenced"|}
          ~candidate_task_count:"0" ~candidate_keeper_count:"0" ()
      ; mk_candle_ev ~seq:12 ~at_unix:12.0 ~kind:"CANDIDATE_WINDOW_HELD"
          ~goal_id:{|"g1"|} ~task_count:"1" ()
      ; mk_candle_ev ~seq:13 ~at_unix:13.0 ~kind:"CANDIDATE_WINDOW_RELEASED"
          ~goal_id:{|"g1"|} ()
      ; mk_candle_ev ~seq:14 ~at_unix:14.0 ~kind:"UNATTRIBUTED"
          ~goal_id:{|"g2"|} ~unattributed_reason:{|"NO_CANDIDATES"|}
          ~observation:{|"backlog_fenced"|}
          ~diagnostic_hint:{|"0 tasks linked"|} ()
      ; mk_candle_ev ~seq:15 ~at_unix:15.0 ~kind:"PAYOUT_FAILED"
          ~goal_id:{|"g2"|} ~reason:{|"unreadable_due_date"|}
          ~due_date:{|"2026-11-22"|} ()
      ]
  in
  let candle_json events =
    parse_json
      (Printf.sprintf
         {|{
           "data": {
             "candleLedger": {
               "__typename": "CandleLedgerReady",
               "ledgerState": "MISSING",
               "totalEvents": 15,
               "balanceError": null,
               "policy": {
                 "configuration": "ENABLED",
                 "disabledReason": null,
                 "pricingMode": "FIXED",
                 "halfLife": { "mode": "OFF", "halfLifeHours": null }
               },
               "supply": {
                 "issuedMilli": "1000",
                 "burnedMilli": "200",
                 "circulatingMilli": "800",
                 "totalSupplyMilli": "800",
                 "activeKeepers": 1
               },
               "diagnostics": {
                 "unattributedCount": 1,
                 "backlogFencedCount": 1,
                 "zeroLinkedTasksGoals": 1,
                 "heldWindowsCount": 0
               },
               "balances": [
                 { "keeper": "k1", "balanceMilli": "800", "decayedMilli": "800", "lastEventUnix": null, "ownedItems": [] }
               ],
               "recentEvents": [%s]
             }
           }
         }|}
         events)
  in
  let cl =
    expect_ok "candle ledger 15 events"
      (Wire_candle.decode_candle_ledger (candle_json candle_events_json))
  in
  Alcotest.(check bool) "ledger_state missing" true (cl.ledger_state = Wire_candle.Ledger_missing);
  Alcotest.(check bool) "candles on, balances not decaying" true
    (cl.policy_configuration = Wire_candle.Configuration_enabled
     && cl.half_life = Wire_candle.Half_life_off);
  Alcotest.(check bool) "a recorded half-life keeps its hours" true
    (List.exists
       (fun (ev : Wire_candle.candle_event) ->
         ev.kind = Wire_candle.Candle_half_life_set (Wire_candle.Half_life_hours 168))
       cl.recent_events);
  Alcotest.(check int) "all 15 candle event kinds decoded" 15 (List.length cl.recent_events);
  let refused =
    expect_ok "candle payout with a refused judgment"
      (Wire_candle.decode_candle_ledger
         (candle_json
            (mk_candle_ev ~seq:1 ~at_unix:1.0 ~kind:"PAYOUT_FAILED" ~goal_id:{|"g1"|}
               ~reason:{|"judgment_refused"|} ())))
  in
  Alcotest.(check bool) "a refused judgment has no due date to name" true
    (List.map (fun (ev : Wire_candle.candle_event) -> ev.kind) refused.recent_events
     = [ Wire_candle.Candle_payout_failed
           { goal_id = "g1"; failure = Wire_candle.Candle_judgment_refused } ]);
  let unavail_candle_json =
    parse_json
      {|{ "data": { "candleLedger": { "__typename": "CandleLedgerUnavailable", "reason": "ledger corrupt" } } }|}
  in
  (match
     expect_ok "candle ledger unavailable union"
       (Wire_candle.decode_candle_ledger_read unavail_candle_json)
   with
   | Wire_candle.Candle_ledger_unavailable { reason } ->
       Alcotest.(check string) "unavailable reason" "ledger corrupt" reason
   | Wire_candle.Candle_ledger_ready _ ->
       Alcotest.fail "expected Candle_ledger_unavailable")

(* 4. Wiki (all 5 endpoints), World Memory, Keeper+World Memory Diff, Act_skip_line *)
let test_wire_knowledge () =
  (* The index as the GraphQL field answers: a count row for every lint kind *)
  let wiki_index_json ?(pages_total = 2) ?(first_kind = "BROKEN_LINK") () =
    let counts =
      String.concat ","
        (List.map
           (fun k ->
             Printf.sprintf {|{ "kind": %S, "count": %d }|} k
               (if String.equal k "UNREADABLE_PAGE" then 1 else 0))
           [ first_kind; "UNSUPPORTED_LINK"; "BROKEN_MEDIA_EMBED"; "BROKEN_WIKI_EMBED"
           ; "BROKEN_ARTIFACT_EMBED"; "INVALID_EMBED"; "UNSUPPORTED_EMBED"; "ORPHAN"
           ; "ORPHAN_UNCONFIRMED"; "MISSING_SOURCES"; "HEARSAY_ONLY"; "UNREADABLE_PAGE"
           ; "REVISION_LOG_GAP"; "REVISION_LOG_HOLE" ])
    in
    parse_json
      (Printf.sprintf
         {|{ "data": { "wikiIndex": {
           "pagesTotal": %d,
           "pages": {
             "edges": [
               { "cursor": "V2lraVBhZ2U6b3BzLXJ1bmJvb2s=", "node": {
                 "slug": "ops-runbook", "file": "ops-runbook.md", "title": "Ops Runbook",
                 "summary": "Steps", "source": "DIRECT_EXPERIENCE", "author": "k1",
                 "created": "2026-11-01", "updated": "2026-11-21", "revision": 3,
                 "tags": ["ops"], "backlinkCount": 2, "outgoingLinkCount": 1,
                 "sourcesCount": 1, "hearsayCount": 0, "sha256": "abc123"
               } }
             ]
           },
           "lint": {
             "counts": [%s],
             "orphans": ["lonely"],
             "duplicateTitleCandidates": []
           }
         } } }|}
         pages_total counts)
  in
  let wi = expect_ok "wiki index" (Wire_wiki.decode_wiki_index (wiki_index_json ())) in
  Alcotest.(check string) "wiki slug" "ops-runbook" (List.hd wi.pages).slug;
  Alcotest.(check bool) "the source reads as its constructor" true
    ((List.hd wi.pages).source = Wire_wiki.Source_direct_experience);
  Alcotest.(check int) "unreadable finding count" 1 wi.lint.counts.unreadable_page;
  Alcotest.(check int) "zero row stays zero" 0 wi.lint.counts.broken_link;
  Alcotest.(check (list string)) "orphans" [ "lonely" ] wi.lint.orphans;
  Alcotest.(check bool) "a negative page total is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_index (wiki_index_json ~pages_total:(-1) ())));
  Alcotest.(check bool) "a lint kind the TUI does not know is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_index
          (wiki_index_json ~first_kind:"KIND_FROM_A_NEWER_SERVER" ())));
  Alcotest.(check bool) "index read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_wiki.wiki_index_path);
  (* Wiki page detail as the GraphQL field answers it: an external link and an
     unchecked embed carry a null [exists] *)
  let wiki_page_json ?(link_kind = "EXTERNAL") ?(link_exists = "null")
      ?(link_shape = "null") () =
    parse_json
      (Printf.sprintf
         {|{ "data": { "wikiPage": {
           "slug": "ops-runbook", "file": "ops-runbook.md", "title": "Ops Runbook",
           "summary": "Steps", "source": "DIRECT_EXPERIENCE", "author": "k1",
           "created": "2026-11-01", "updated": "2026-11-21", "revision": 3,
           "tags": ["ops"], "sha256": "abc123",
           "detail": { "bodyMarkdown": "# Ops",
           "outgoingLinks": [
             { "text": "Docs", "kind": %S, "target": "https://example.com",
               "raw": "[Docs](https://example.com)", "line": 4,
               "exists": %s, "shape": %s }
           ],
           "embeds": [
             { "kind": "ARTIFACT", "target": "artifact-0123456789abcdef0123456789abcdef", "label": null, "syntax": "OBSIDIAN", "raw": "![[artifact:artifact-0123456789abcdef0123456789abcdef]]", "exists": null, "path": null },
             { "kind": "UNSUPPORTED", "target": "x", "label": null, "syntax": "OBSIDIAN", "raw": "![[nope:x]]", "exists": null, "path": null },
             { "kind": "MEDIA", "target": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "label": null, "syntax": "OBSIDIAN", "raw": "![[media:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa]]", "exists": null, "path": null }
           ],
           "backlinks": ["home"],
           "lintFindings": [
             { "kind": "BROKEN_LINK", "subject": "ops-runbook", "page": "ops-runbook",
               "file": null, "line": 4, "target": "gone.md", "form": null, "reason": null,
               "logRevision": null, "pageRevision": null, "missingRevision": null }
           ] }
         } } }|}
         link_kind link_exists link_shape)
  in
  let wp =
    expect_ok "wiki page"
      (Wire_wiki.decode_wiki_page_detail (wiki_page_json ()))
  in
  Alcotest.(check string) "the page name is the slug" "ops-runbook" wp.page;
  Alcotest.(check (list string)) "backlinks" [ "home" ] wp.backlinks;
  (match wp.lint_findings with
  | [ f ] ->
      Alcotest.(check bool) "a finding's kind reads as its constructor" true
        (f.kind = Wire_wiki.Broken_link)
  | findings -> Alcotest.failf "expected 1 finding, got %d" (List.length findings));
  (match List.map (fun (e : Wire_wiki.wiki_embed) -> e.target) wp.embeds with
  | [ artifact; unsupported; media ] ->
      (match artifact with
      | Wire_wiki.Embed_artifact { exists; _ } ->
          Alcotest.(check (option bool))
            "an artifact embed the server could not check keeps exists unknown" None exists
      | Wire_wiki.Embed_media _ | Wire_wiki.Embed_wiki _
      | Wire_wiki.Embed_invalid | Wire_wiki.Embed_unsupported ->
          Alcotest.fail "the first embed decodes as an artifact");
      (match unsupported with
      | Wire_wiki.Embed_unsupported -> ()
      | Wire_wiki.Embed_media _ | Wire_wiki.Embed_wiki _
      | Wire_wiki.Embed_artifact _ | Wire_wiki.Embed_invalid ->
          Alcotest.fail "an unknown scheme decodes as unsupported");
      (match media with
      | Wire_wiki.Embed_media { media = Media_unavailable; _ } -> ()
      | Wire_wiki.Embed_media _ ->
          Alcotest.fail "an unchecked media embed stays unavailable"
      | Wire_wiki.Embed_wiki _ | Wire_wiki.Embed_artifact _
      | Wire_wiki.Embed_invalid | Wire_wiki.Embed_unsupported ->
          Alcotest.fail "the third embed decodes as media")
  | targets -> Alcotest.failf "expected 3 embeds, got %d" (List.length targets));
  (match (List.hd wp.outgoing_links).target with
  | Wire_wiki.Link_external url ->
      Alcotest.(check string) "external link keeps its url" "https://example.com" url
  | Wire_wiki.Link_page _ | Wire_wiki.Link_own_file _
  | Wire_wiki.Link_invalid_name _ | Wire_wiki.Link_unsupported _ ->
      Alcotest.fail "an external link decodes as Link_external");
  Alcotest.(check bool) "a page link with no [exists] is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_page_detail (wiki_page_json ~link_kind:"PAGE" ())));
  Alcotest.(check bool) "an unsupported link of an unknown shape is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_page_detail
          (wiki_page_json ~link_kind:"UNSUPPORTED" ~link_shape:{|"banana"|} ())));
  (match
     Wire_wiki.decode_wiki_page_detail
       (wiki_page_json ~link_kind:"UNSUPPORTED" ~link_shape:{|"anchor"|} ())
   with
  | Ok page ->
      (match (List.hd page.outgoing_links).target with
      | Wire_wiki.Link_unsupported Wire_wiki.Unsupported_anchor -> ()
      | Wire_wiki.Link_unsupported _ | Wire_wiki.Link_page _
      | Wire_wiki.Link_own_file _ | Wire_wiki.Link_external _
      | Wire_wiki.Link_invalid_name _ ->
          Alcotest.fail "the anchor shape reads as Unsupported_anchor")
  | Error e -> Alcotest.fail ("an unsupported anchor link was refused: " ^ e));
  Alcotest.(check bool) "page read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_wiki.wiki_page_path ~page:"ops-runbook"));
  Alcotest.(check string) "the write stays on the REST route"
    "/api/v1/wiki/ops-runbook" (Wire_wiki.wiki_put_path ~page:"ops-runbook");
  (* Wiki log, search, put *)
  let wl =
    expect_ok "wiki log"
      (Wire_wiki.decode_wiki_log
         (parse_json
            {|{ "data": { "wikiLog": {
              "totalLines": 1, "unknownAction": 0, "unreadableLine": 0, "limit": 50,
              "entries": [{ "idx": 0, "writtenAt": 1795252000.0, "action": "create", "revision": 1, "page": "ops-runbook", "author": null, "note": "  " }]
            } } }|}))
  in
  Alcotest.(check (option string)) "log nullable author" None (List.hd wl.entries).author;
  Alcotest.(check (option string)) "log blank note reads as absent" None (List.hd wl.entries).note;
  Alcotest.(check (float 0.0)) "log written_at" 1795252000.0
    (List.hd wl.entries).written_at_unix;
  Alcotest.(check bool) "log with a negative revision is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_log
          (parse_json
             {|{ "data": { "wikiLog": {
               "totalLines": 1, "unknownAction": 0, "unreadableLine": 0, "limit": 50,
               "entries": [{ "idx": 0, "writtenAt": 1.0, "action": "create", "revision": -1, "page": "p", "author": null, "note": null }]
             } } }|})));
  Alcotest.(check bool) "wiki log read names its limit as a variable" true
    (String.ends_with ~suffix:"&variables=%7B%22limit%22%3A30%7D"
       (Wire_wiki.wiki_log_path ~limit:30));
  let ws =
    expect_ok "wiki search"
      (Wire_wiki.decode_wiki_search
         (parse_json
            {|{ "data": { "wikiSearch": {
              "query": "ops", "limit": 30,
              "results": [{
                "page": {
                  "slug": "ops-runbook", "title": "Ops Runbook", "summary": "Steps", "source": "DIRECT_EXPERIENCE",
                  "updated": "2026-11-21", "revision": 3, "tags": ["ops"]
                },
                "score": 1.5, "matchTier": "WHOLE_QUERY",
                "snippets": [{ "line": 1, "text": "# Ops" }]
              }]
            } } }|}))
  in
  Alcotest.(check int) "search results" 1 (List.length ws.results);
  Alcotest.(check bool) "search source and tier are read from the enums" true
    (match ws.results with
     | [ r ] ->
         r.source = Wire_wiki.Source_direct_experience
         && r.match_tier = Wire_wiki.Tier_whole_query
     | _ -> false);
  Alcotest.(check bool) "search refuses a negative revision" true
    (Result.is_error
       (Wire_wiki.decode_wiki_search
          (parse_json
             {|{ "data": { "wikiSearch": {
               "query": "ops", "limit": 30,
               "results": [{
                 "page": {
                   "slug": "ops-runbook", "title": "Ops Runbook", "summary": "", "source": "RESEARCH",
                   "updated": "2026-11-21", "revision": -1, "tags": []
                 },
                 "score": 1.5, "matchTier": "EVERY_TERM",
                 "snippets": []
               }]
             } } }|})));
  Alcotest.(check bool) "search path asks for the query and the limit" true
    (let path = Wire_wiki.wiki_search_path ~query:"ops runbook" ~limit:30 in
     String.length path > 9
     && String.sub path 0 9 = "/graphql?"
     && String.ends_with ~suffix:"%7B%22limit%22%3A30%2C%22query%22%3A%22ops%20runbook%22%7D" path);
  let put_create =
    Wire_wiki.encode_wiki_put_request
      {
        expected_revision = None;
        expected_sha256 = None;
        title = "New";
        summary = "S";
        source = Wire_wiki.Source_research;
        tags = [];
        body = "hello";
        note = "create";
      }
  in
  Alcotest.(check bool) "put create omits expected_revision" false
    (Wire_common.has_field put_create "expected_revision");
  (* Real World Memory *)
  let world_claim_json id claim stage keeper category =
    Printf.sprintf
      {|{ "claimId": "%s", "claim": "%s", "stage": "%s", "supportingKeepers": ["%s"], "supportCount": 1, "category": "%s", "scope": "workspace" }|}
      id claim stage keeper category
  in
  let writer_json keeper state =
    Printf.sprintf
      {|{ "keeper": "%s", "state": "%s", "stopReason": null, "availableActs": [], "snapshotFile": null }|}
      keeper state
  in
  let world_mem =
    expect_ok "world memory"
      (Wire_world_memory.decode_world_memory
         (parse_json
            (Printf.sprintf
               {|{ "data": { "worldMemory": {
                "state": "AVAILABLE",
                "digest": null,
                "claims": [ %s, %s ],
                "edges": [],
                "conflicts": [{
                  "fromFactId": "c1", "toFactId": "c2", "reason": "Port conflict",
                  "members": [ %s, %s ]
                }],
                "writers": {
                  "errorCount": 0, "warnCount": 1,
                  "keepers": [ %s, %s, %s, %s ]
                }
              } } }|}
               (world_claim_json "c1" "OCaml 5.5" "CONSOLIDATED" "k1" "fact")
               (world_claim_json "c2" "8935" "WORKING" "k2" "net")
               (world_claim_json "c1" "OCaml 5.5" "CONSOLIDATED" "k1" "fact")
               (world_claim_json "c2" "8935" "WORKING" "k2" "net")
               (writer_json "k1" "IDLE") (writer_json "k2" "ASKING")
               (writer_json "k3" "RESTING") (writer_json "k4" "REFUSED_AT_BOTTOM"))))
  in
  Alcotest.(check int) "claims_count" 2 world_mem.claims_count;
  Alcotest.(check int) "no edges" 0 (List.length world_mem.edges);
  Alcotest.(check bool) "no digest is a missing briefing" true
    (world_mem.briefing.status = Wire_world_memory.Briefing_missing
     && world_mem.ledger_sha256 = None);
  (match world_mem.active_conflicts with
  | [ { conflict_id = "c1:c2"; description = "Port conflict"; member_count = 2;
        competing_claims =
          [ { keeper_id = "k1"; claim_sha256 = "c1"; claim = "OCaml 5.5";
              origin = "consolidated" };
            { keeper_id = "k2"; _ } ] } ] -> ()
  | _ -> Alcotest.fail "expected one conflict between c1 and c2");
  (* World Memory with a digest, edges and a stopped writer *)
  let world_mem_mvcc =
    expect_ok "world memory mvcc edges"
      (Wire_world_memory.decode_world_memory
         (parse_json
            (Printf.sprintf
               {|{ "data": { "worldMemory": {
                "state": "AVAILABLE",
                "digest": { "sha256": "dead", "text": "ok", "factCount": 2 },
                "claims": [ %s, %s ],
                "edges": [
                  { "fromFactId": "w1", "toFactId": "w2", "kind": "CONTRADICTS", "reason": "conflict" },
                  { "fromFactId": "w2", "toFactId": "w1", "kind": "REFINES", "reason": "narrows" }
                ],
                "conflicts": [],
                "writers": { "errorCount": 1, "warnCount": 0, "keepers": [{
                  "keeper": "k5", "state": "STOPPED", "stopReason": "log diverged",
                  "availableActs": ["RESUME", "ADOPT"],
                  "snapshotFile": { "kind": "PRESENT", "sha": "abc", "bytes": 12 }
                }] }
              } } }|}
               (world_claim_json "w1" "Policy A" "CANONICAL" "k1" "constraint")
               (world_claim_json "w2" "Policy B" "WORKING" "k2" "lesson"))))
  in
  Alcotest.(check string) "claim0 category" "constraint"
    (List.hd world_mem_mvcc.claims).category;
  Alcotest.(check string) "claim0 scope" "workspace"
    (List.hd world_mem_mvcc.claims).scope;
  Alcotest.(check int) "decoded 2 world edges" 2 (List.length world_mem_mvcc.edges);
  Alcotest.(check bool) "edge0 kind contradicts" true
    (Wire_world_memory.equal_world_edge_kind
       (List.hd world_mem_mvcc.edges).kind
       Wire_world_memory.World_edge_contradicts);
  Alcotest.(check bool) "a digest is the current briefing" true
    (world_mem_mvcc.briefing
     = { status = Wire_world_memory.Briefing_current; text = Some "ok";
         source_ids_count = 2 }
     && world_mem_mvcc.ledger_sha256 = Some "dead");
  (match world_mem_mvcc.librarian_writers with
  | Wire_world_memory.Writers_running
      { error_count = 1; keepers =
          [ { keeper = "k5"; state = Wire_world_memory.Writer_stopped "log diverged";
              available_act_tokens = [ "resume"; "adopt" ];
              snapshot_file =
                Some (Wire_world_memory.Snapshot_file_present { sha = "abc"; bytes = 12 }) } ];
        _ } -> ()
  | Wire_world_memory.Writers_none_in_process | Wire_world_memory.Writers_running _ ->
      Alcotest.fail "expected one stopped writer with its acts and snapshot file");
  ignore
    (expect_err "reject unknown world edge kind"
       (Wire_world_memory.decode_world_memory
          (parse_json
             {|{ "data": { "worldMemory": {
               "state": "AVAILABLE", "digest": null, "claims": [],
               "edges": [{ "fromFactId": "w1", "toFactId": "w2", "kind": "INVENTED_EDGE", "reason": "bad" }],
               "conflicts": [], "writers": null
             } } }|})));
  ignore
    (expect_err "reject a stopped writer without its reason"
       (Wire_world_memory.decode_world_memory
          (parse_json
             {|{ "data": { "worldMemory": {
               "state": "AVAILABLE", "digest": null, "claims": [], "edges": [],
               "conflicts": [],
               "writers": { "errorCount": 0, "warnCount": 0, "keepers": [{
                 "keeper": "k5", "state": "STOPPED", "stopReason": null,
                 "availableActs": [], "snapshotFile": null }] }
             } } }|})));
  (match world_mem.librarian_writers with
  | Wire_world_memory.Writers_running
      {
        keepers =
          [
            { state = Wire_world_memory.Writer_idle; _ };
            { state = Wire_world_memory.Writer_asking; _ };
            { state = Wire_world_memory.Writer_resting; _ };
            { state = Wire_world_memory.Writer_refused_at_bottom; _ };
          ];
        _;
      } ->
      ()
  | Wire_world_memory.Writers_none_in_process | Wire_world_memory.Writers_running _ ->
      Alcotest.fail "expected live idle/asking/resting/refused_at_bottom writer states");
  (* Real Keeper Memory Diff: nullable range, updated/retracted, retrieval_count, relation=revision, writer_status object *)
  let keeper_diff_fixture = parse_json
            {|{
              "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.45,
              "data": {
                "scope": { "kind": "keeper", "keeper": "k1" },
                "range": { "window": "24h", "from_rev": null, "to_rev": 3828, "from_unix": 1795165692.0, "to_unix": 1795252092.0 },
                "counts": { "total_facts_now": 10, "added": 1, "updated": 1, "retracted": 1, "invalidated": 0, "journal_failures_in_window": 0, "journal_quarantines_in_window": 0, "undecodable_journal_lines": 0 },
                "retrieval_heat": { "status": "complete", "hot": 4, "warm": 3, "cold": 2, "never_retrieved": 1, "total_events": 20, "unreadable_event_lines": 0 },
                "revisions": [{ "rev": 3828, "at_unix": 1795249100.0, "source": "librarian", "added": 1, "removed": 1, "invalidated": 0 }],
                "added": [{ "added_at_rev": 3828, "memory_id": "m1", "category": "ci", "origin": "derived", "text": "Fact A", "first_seen_unix": 1795249100.0, "last_seen_unix": 1795249100.0, "retrieval_count": 6, "last_retrieved_at_unix": null, "heat": "hot" }],
                "updated": [{
                  "relation": "revision", "at_rev": 3825,
                  "before": { "memory_id": "m0", "category": "ci", "origin": "derived", "text": "old", "first_seen_unix": 100.0, "last_seen_unix": 100.0, "retrieval_count": 0, "last_retrieved_at_unix": null, "heat": "never_retrieved" },
                  "after": { "memory_id": "m1", "category": "ci", "origin": "derived", "text": "new", "first_seen_unix": 200.0, "last_seen_unix": 200.0, "retrieval_count": 1, "last_retrieved_at_unix": 201.0, "heat": "hot" }
                }],
                "retracted": [{ "memory_id": "m-old", "category": "lane", "text": "gone", "removed_at_rev": 3821, "removed_by": "librarian", "drop_reason": null }],
                "invalidated": [],
                "writer_status": { "kind": "writer", "row": { "state": "resting" } }
              }
            }|} in
  let decode body = expect_ok "keeper memory diff" (Wire_memory_diff.decode_memory_diff body) in
  let kdiff = decode keeper_diff_fixture in
  let covered coverage =
    match keeper_diff_fixture with
    | `Assoc envelope -> (match List.assoc "data" envelope with
      | `Assoc data -> (decode (`Assoc (("data", `Assoc (("coverage", coverage) :: data)) :: List.remove_assoc "data" envelope))).body
      | _ -> Alcotest.fail "expected data object")
    | _ -> Alcotest.fail "expected envelope" in
  let folded = `Assoc ["through_seq", `Int 3; "min_revision", `Int 1; "max_revision", `Int 2;
                       "min_at", `Float 1.; "max_at", `Float 3.] in
  (match covered (`Assoc ["status", `String "complete"; "folded_detail", folded]) with
   | Wire_memory_diff.Keeper_diff { counts = { history_coverage = Some (Complete_with_retention f); _ }; _ } ->
     Alcotest.(check int) "recent complete response retains its historical boundary" 3 f.through_seq
   | _ -> Alcotest.fail "missing retention boundary");
  let partial = `Assoc ["status", `String "partial"; "folded_detail", folded; "retention_applies", `Bool true;
    "input_limited", `Bool true; "output_limited", `Bool true;
    "limit_causes", `List [`String "archive_bytes"; `String "result_rows"]; "conflicting_sequences", `Int 2;
    "missing_sequences", `List []; "unsequenced_in_window", `Int 0; "unplaced_in_revision_range", `Int 0;
    "unreadable_lines", `Int 1; "unresolved_successors", `Int 0; "snapshot_ahead", `Bool false; "snapshot_behind", `Bool false] in
  (match covered partial with
   | Wire_memory_diff.Keeper_diff { counts = { history_coverage = Some (Partial_history p); _ }; _ } ->
     Alcotest.(check bool) "range, cause and damaged versus conflicting records remain distinguishable" true
       (p.retention_applies && p.limit_causes = [Archive_bytes; Result_rows] && p.missing_sequences = []
        && p.unreadable_lines = 1 && p.conflicting_sequences = 2)
   | _ -> Alcotest.fail "missing partial history");
  (match kdiff.retrieval_heat with
   | Some heat -> Alcotest.(check int) "heat_hot" 4 heat.hot
   | None -> Alcotest.fail "expected observed retrieval heat");
  let incomplete_fixture =
    parse_json {|{
      "scope": { "kind": "keeper", "keeper": "k1" },
      "range": { "window": "24h" },
      "counts": { "total_facts_now": 1, "added": 1, "updated": 0, "retracted": 0, "invalidated": 0, "journal_failures_in_window": 0, "journal_quarantines_in_window": 0, "undecodable_journal_lines": 0 },
      "retrieval_heat": { "status": "incomplete", "inventory_unavailable": false, "failed_event_sources": 1, "failed_snapshots": 0, "unreadable_event_lines": 0 },
      "revisions": [],
      "added": [{ "added_at_rev": 1, "memory_id": "m1", "category": "ci", "origin": "derived", "text": "Fact A", "first_seen_unix": 1750000000.0, "retrieval_count": null, "last_retrieved_at_unix": null, "heat": null }],
      "updated": [],
      "retracted": [],
      "invalidated": []
    }|}
  in
  (match decode incomplete_fixture with
   | { retrieval_heat = None;
       body = Keeper_diff { added = [{ retrieval = None; _ }]; _ }; _ } -> ()
   | _ -> Alcotest.fail "the diff keeps the fact and leaves retrieval unobserved");
  (match kdiff.body with
  | Wire_memory_diff.Keeper_diff
      {
        writer_status =
          Some (Wire_memory_diff.Keeper_writer_active { state = Wire_world_memory.Writer_resting; _ });
        _;
      } ->
      ()
  | Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _ ->
      Alcotest.fail "expected Keeper_writer_active Writer_resting");
  (* POST /memory/act still decodes "store": "open" *)
  let act_ans =
    expect_ok "memory act open"
      (Wire_world_memory.decode_memory_act_answer ~status_code:200
         (parse_json {|{ "store": "open" }|}))
  in
  Alcotest.(check bool) "memory act done open" true
    (act_ans = Wire_world_memory.Memory_act_done Wire_world_memory.Writer_open);
  (* World scope diff *)
  let wdiff =
    expect_ok "world memory diff"
      (Wire_memory_diff.decode_memory_diff
         (parse_json
            {|{
              "scope": { "kind": "world" },
              "range": { "window": "24h", "from_rev": null, "to_rev": 5, "from_unix": 100.0, "to_unix": 200.0 },
              "counts": { "total_claims_now": 3, "added": 1, "updated": 1, "retracted": 0, "incomplete_batches": 0, "aborted_batches": 0 },
              "history": { "edge_changes": 2, "index_updates": 3, "digest_commits": 4, "missing_evidence": 5, "retained_from_seq": 2 },
              "retrieval_heat": { "status": "complete", "hot": 1, "warm": 0, "cold": 0, "never_retrieved": 2, "total_events": 1, "unreadable_event_lines": 0 },
              "unparseable_timestamps": 0,
              "revisions": [
                { "rev": 4, "batch_id": "b1", "fact_id": "f1", "recorded_at": "2026-11-21T18:00:00Z", "op": "added" },
                { "rev": 5, "batch_id": "b2", "fact_id": "f1", "recorded_at": "2026-11-21T18:10:00Z", "op": "updated" }
              ],
              "added": [{ "seq": 4, "batch_id": "b1", "fact_id": "f1", "summary": "New claim", "claim_text": "Original claim", "recorded_at": "2026-11-21T18:00:00Z", "payload": {} }],
              "updated": [{ "seq": 5, "fact_id": "f1", "summary": "Revised claim", "before_text": "Original claim", "claim_text": "Current claim", "recorded_at": "2026-11-21T18:10:00Z", "before": null, "after": {} }],
              "retracted": []
            }|}))
  in
  (match wdiff.body with
  | Wire_memory_diff.World_diff
      { counts = { total_claims_now = 3; added = 1; _ }
      ; history = Some { edge_changes = 2; index_updates = 3; digest_commits = 4; missing_evidence = 5; retained_from_seq = Some 2 }
      ; added = [{ claim_text = Some "Original claim"; _ }]
      ; updated = [{ before_text = Some "Original claim"; claim_text = Some "Current claim"; _ }]
      ; _
      } -> ()
  | Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _ ->
      Alcotest.fail "expected World_diff");
  (* Act_skip_line sends integer offset, NOT target *)
  let skip_req = Wire_world_memory.encode_memory_act_request (Wire_world_memory.Act_skip_line { offset = 128 }) in
  Alcotest.(check (list string)) "skip_line keys" [ "action"; "offset" ] (assoc_keys skip_req);
  Alcotest.(check int) "skip_line offset" 128
    (match json_field "offset" skip_req with
    | `Int n -> n
    | _ -> Alcotest.fail "expected int offset")

(* The server's embed lint kinds reach the TUI as GraphQL enum values, and the
   header counts an embed to nothing as broken. A kind the TUI has no value for
   fails the whole read instead of becoming a finding of an unknown kind. *)
let test_wiki_lint_embed_kinds_and_tally () =
  let lint_of body =
    parse_json
      (Printf.sprintf
         {|{ "data": { "wikiLint": {
           "pagesTotal": 1, "pagesUnreadable": 0, "logHoleSuppressed": false,
           "logUnknownAction": 0, "logUnreadableLine": 0,
           "counts": %s,
           "duplicateTitleCandidates": [
             { "pageA": "a", "titleA": "A", "pageB": "b", "titleB": "a", "reason": "exact_normalized_title" }
           ],
           "findings": %s
         } } }|}
         (fst body) (snd body))
  in
  let finding kind =
    Printf.sprintf
      {|{ "kind": %S, "subject": "p", "page": "p", "file": null, "line": 3,
          "target": "t", "form": null, "reason": null, "logRevision": null,
          "pageRevision": null, "missingRevision": null }|}
      kind
  in
  let counts =
    {|[ { "kind": "BROKEN_LINK", "count": 1 }, { "kind": "BROKEN_MEDIA_EMBED", "count": 2 },
        { "kind": "BROKEN_WIKI_EMBED", "count": 1 }, { "kind": "BROKEN_ARTIFACT_EMBED", "count": 1 },
        { "kind": "INVALID_EMBED", "count": 1 }, { "kind": "UNSUPPORTED_LINK", "count": 107 },
        { "kind": "ORPHAN_UNCONFIRMED", "count": 2 }, { "kind": "ORPHAN", "count": 1 } ]|}
  in
  let kinds_json =
    "["
    ^ String.concat ","
        (List.map finding
           [ "BROKEN_MEDIA_EMBED"; "BROKEN_WIKI_EMBED"; "BROKEN_ARTIFACT_EMBED"
           ; "INVALID_EMBED"; "UNSUPPORTED_EMBED" ])
    ^ "]"
  in
  let lint =
    expect_ok "wiki lint report"
      (Wire_wiki.decode_wiki_lint (lint_of (counts, kinds_json)))
  in
  let kinds = List.map (fun (f : Wire_wiki.wiki_lint_finding) -> f.kind) lint.findings in
  Alcotest.(check bool) "every embed kind decodes to its own constructor" true
    (kinds
     = Wire_wiki.
         [
           Broken_media_embed;
           Broken_wiki_embed;
           Broken_artifact_embed;
           Invalid_embed;
           Unsupported_embed;
         ]);
  Alcotest.(check int) "broken media embed count" 2 lint.counts.broken_media_embed;
  Alcotest.(check int) "a kind the list omits counts 0" 0 lint.counts.unsupported_embed;
  Alcotest.(check int) "duplicate count is the candidate list's length" 1
    lint.counts.duplicate_title_candidates;
  let tally = Wire_wiki.wiki_lint_tally lint.counts in
  Alcotest.(check (list int)) "duplicates, orphans, broken, other, informational"
    [ 1; 1; 5; 1; 109 ]
    [ tally.duplicates; tally.orphans; tally.broken; tally.other; tally.informational ];
  Alcotest.(check bool) "unsupported links are informational" true
    (Wire_wiki.wiki_lint_kind_is_informational Wire_wiki.Unsupported_link);
  Alcotest.(check bool) "unconfirmed orphans are informational" true
    (Wire_wiki.wiki_lint_kind_is_informational Wire_wiki.Orphan_unconfirmed);
  Alcotest.(check bool) "broken links are warnings" false
    (Wire_wiki.wiki_lint_kind_is_informational Wire_wiki.Broken_link);
  (* The shape the server sends: a row for every kind, and findings that carry
     the optional fields of a gap, a hole and an unreadable page. *)
  let all_kinds =
    [ "BROKEN_LINK"; "UNSUPPORTED_LINK"; "BROKEN_MEDIA_EMBED"; "BROKEN_WIKI_EMBED"
    ; "BROKEN_ARTIFACT_EMBED"; "INVALID_EMBED"; "UNSUPPORTED_EMBED"; "ORPHAN"
    ; "ORPHAN_UNCONFIRMED"; "MISSING_SOURCES"; "HEARSAY_ONLY"; "UNREADABLE_PAGE"
    ; "REVISION_LOG_GAP"; "REVISION_LOG_HOLE" ]
  in
  let full_counts =
    "["
    ^ String.concat ","
        (List.map
           (fun k ->
             Printf.sprintf {|{ "kind": %S, "count": %d }|} k
               (if String.equal k "REVISION_LOG_GAP" then 3 else 0))
           all_kinds)
    ^ "]"
  in
  let full_findings =
    {|[
      { "kind": "REVISION_LOG_GAP", "subject": "p", "page": "p", "file": null, "line": null,
        "target": null, "form": null, "reason": null, "logRevision": 4, "pageRevision": 2,
        "missingRevision": null },
      { "kind": "REVISION_LOG_HOLE", "subject": "p", "page": " p ", "file": null, "line": null,
        "target": null, "form": null, "reason": null, "logRevision": null, "pageRevision": null,
        "missingRevision": 3 },
      { "kind": "UNREADABLE_PAGE", "subject": "bad.md", "page": null, "file": "bad.md", "line": null,
        "target": null, "form": "  ", "reason": "no frontmatter", "logRevision": null,
        "pageRevision": null, "missingRevision": null }
    ]|}
  in
  let full =
    expect_ok "wiki lint report with a row for every kind"
      (Wire_wiki.decode_wiki_lint (lint_of (full_counts, full_findings)))
  in
  Alcotest.(check int) "log gap count" 3 full.counts.revision_log_gap;
  Alcotest.(check int) "zero rows stay zero" 0 full.counts.broken_link;
  (match full.findings with
   | [ gap; hole; unreadable ] ->
       Alcotest.(check (list (option int))) "gap carries both revisions"
         [ Some 4; Some 2 ] [ gap.log_revision; gap.page_revision ];
       Alcotest.(check (option int)) "hole carries the missing revision"
         (Some 3) hole.missing_revision;
       Alcotest.(check (option string)) "page is trimmed" (Some "p") hole.page;
       Alcotest.(check (option string)) "unreadable carries its file and reason"
         (Some "bad.md") unreadable.file;
       Alcotest.(check (option string)) "reason" (Some "no frontmatter") unreadable.reason;
       Alcotest.(check (option string)) "a blank form is absent" None unreadable.form
   | _ -> Alcotest.fail "expected three findings");
  let refused label body =
    ignore (expect_err label (Wire_wiki.decode_wiki_lint (lint_of body)))
  in
  refused "a blank subject"
    (counts, {|[ { "kind": "ORPHAN", "subject": " ", "page": null, "file": null, "line": null,
        "target": null, "form": null, "reason": null, "logRevision": null,
        "pageRevision": null, "missingRevision": null } ]|});
  refused "a kind from a newer server" (counts, "[" ^ finding "KIND_FROM_A_NEWER_SERVER" ^ "]");
  refused "a repeated count kind"
    ({|[ { "kind": "ORPHAN", "count": 1 }, { "kind": "ORPHAN", "count": 2 } ]|}, "[]");
  refused "a negative count" ({|[ { "kind": "ORPHAN", "count": -1 } ]|}, "[]");
  Alcotest.(check bool) "lint read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_wiki.wiki_lint_path)

let test_live_round1_wire_payloads () =
  (* P1-2: Live GraphQL Query.planning with criterionReview.state,
     GoalMeasure union variants, and taskBacklog counts object *)
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let live_planning_json =
    parse_json
      {|{
        "data": {
          "planning": {
            "__typename": "PlanningSnapshot",
            "goals": [
              {
                "id": "node-g-count",
                "goalId": "g-count",
                "criterionRevision": "rev-1",
                "measurement": {
                  "__typename": "GoalMeasurementReported", "criterionRevision": "rev-1",
                  "observedValue": "2 of 3", "actor": "reviewer", "recordedAt": "2026-11-22T07:00:00Z",
                  "evidence": { "__typename": "EvidenceBoardPost", "reference": "board:p-two" }
                },
                "title": "Ship 3 stacks",
                "measure": { "__typename": "GoalCountMeasure", "noun": "stack", "total": 3 },
                "procedure": "Merge all 3",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": "EXECUTING", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewViable", "reason": "Count target is explicit" },
                "verification": { "__typename": "GoalVerificationRecord", "completion": { "__typename": "GoalCompletionIdle", "idle": true } }
              },
              {
                "id": "node-g-qty",
                "goalId": "g-qty",
                "criterionRevision": "rev-2",
                "measurement": {
                  "__typename": "GoalMeasurementReported", "criterionRevision": "older",
                  "observedValue": "35 ms", "actor": "perf", "recordedAt": "2026-11-19T07:00:00Z",
                  "evidence": { "__typename": "EvidenceNote", "reference": "note:old benchmark" }
                },
                "title": "Cut latency",
                "measure": { "__typename": "GoalQuantityMeasure", "unit": "ms", "direction": "AT_MOST", "target": 50.0 },
                "procedure": "Benchmark p95",
                "dueDate": "2026-11-30",
                "priority": 2,
                "phase": { "kind": "VERIFYING", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewUnchecked", "unchecked": true },
                "verification": { "__typename": "GoalVerificationRecord", "completion": { "__typename": "GoalCompletionIdle", "idle": true } }
              },
              {
                "id": "node-g-donewhen",
                "goalId": "g-donewhen",
                "criterionRevision": "rev-3",
                "measurement": { "__typename": "GoalMeasurementUnavailable", "detail": "ledger unreadable" },
                "title": "Visual QA green",
                "measure": { "__typename": "GoalDoneWhenMeasure", "condition": "All 37 PNGs pass gate" },
                "procedure": "Inspect PNGs",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": "EXECUTING", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewNeedsRevision", "reason": "Add exact viewport list" },
                "verification": { "__typename": "GoalVerificationRecord", "completion": { "__typename": "GoalCompletionIdle", "idle": true } }
              }
            ],
            "taskBacklog": {
              "todo": 2,
              "claimed": 1,
              "inProgress": 1,
              "awaitingVerification": 0,
              "done": 5,
              "cancelled": 0
            }
          }
        }
      }|}
  in
  let snap, live_counts =
    expect_ok "live planning snapshot via GraphQL"
      (Wire_planning.decode_planning_graphql live_planning_json)
  in
  Alcotest.(check int) "live backlog done = 5" 5 live_counts.done_total;
  Alcotest.(check int) "3 live goals decoded" 3 (List.length snap.goals);
  let g0 = List.nth snap.goals 0 in
  let g1 = List.nth snap.goals 1 in
  let g2 = List.nth snap.goals 2 in
  Alcotest.(check bool) "measurement and its author, date and Board reference travel together" true
    (g0.measurement = Wire_goals.Measurement_reported
       { observed_value = "2 of 3"; actor = "reviewer"; recorded_at = "2026-11-22T07:00:00Z";
         evidence = "board:p-two" });
  Alcotest.(check bool) "the old evidence is not a measurement of the new criterion" true
    (g1.measurement = Wire_goals.Measurement_criterion_mismatch);
  Alcotest.(check bool) "an unreadable record is not an absent record" true
    (g2.measurement = Wire_goals.Measurement_unavailable "ledger unreadable");
  Alcotest.(check string) "count measure formatted" "3 stack" g0.measure;
  Alcotest.(check string) "quantity measure formatted" "<= 50 ms" g1.measure;
  Alcotest.(check string) "done_when measure formatted" "All 37 PNGs pass gate" g2.measure;
  (match g0.criterion_verdict with
  | Wire_goals.Criterion_valid -> ()
  | Wire_goals.Criterion_pending | Wire_goals.Criterion_invalid _
  | Wire_goals.Criterion_unavailable _ ->
      Alcotest.fail "expected state=viable -> Criterion_valid");
  (match g1.criterion_verdict with
  | Wire_goals.Criterion_pending -> ()
  | Wire_goals.Criterion_valid | Wire_goals.Criterion_invalid _
  | Wire_goals.Criterion_unavailable _ ->
      Alcotest.fail "expected state=unchecked -> Criterion_pending");
  (match g2.criterion_verdict with
  | Wire_goals.Criterion_invalid reason ->
      Alcotest.(check string) "needs_revision reason" "Add exact viewport list" reason
  | Wire_goals.Criterion_pending | Wire_goals.Criterion_valid
  | Wire_goals.Criterion_unavailable _ ->
      Alcotest.fail "expected state=needs_revision -> Criterion_invalid");

  (* Live GraphQL Query.tasks + linked_task_count enrichment *)
  let live_tasks_graphql_json contract =
    parse_json
      (Printf.sprintf
      {|{
        "data": {
          "tasks": {
            "__typename": "TasksSnapshot",
            "currentTasks": [
              {
                "taskId": "task-101",
                "title": "Fix PTY EAGAIN",
                "description": "",
                "priority": 1,
                "createdAt": "2026-11-22T01:00:00Z",
                "lastTransitionAt": "2026-11-22T05:00:00Z",
                "goalId": "g-count",
                "contract": %s,
                "lifecycle": {
                  "__typename": "TaskInProgress",
                  "assigneeName": "visual-polish-1",
                  "startedAt": "2026-11-22T04:00:00Z"
                },
                "unansweredRejection": null
              },
              {
                "taskId": "task-102",
                "title": "Unlinked task",
                "description": "Details",
                "priority": 2,
                "createdAt": "2026-11-22T02:00:00Z",
                "lastTransitionAt": "2026-11-22T02:00:00Z",
                "goalId": null,
                "contract": null,
                "lifecycle": {
                  "__typename": "TaskTodo",
                  "todo": true
                },
                "unansweredRejection": null
              }
            ]
          }
        }
      }|} contract)
  in
  let tasks =
    expect_ok "live GraphQL tasks"
      (Wire_tasks.decode_tasks_graphql
         (live_tasks_graphql_json
            {|{"completionContract":["PTY 재시도"],"requiredEvidence":["stderr","입력, 응답"]}|}))
  in
  (match tasks with
   | [ { contract = Some criteria; _ }; { contract = None; _ } ] ->
       Alcotest.(check (list string)) "linked task criteria" [ "PTY 재시도" ]
         criteria.completion_contract;
       Alcotest.(check (list string)) "linked task evidence" [ "stderr"; "입력, 응답" ]
         criteria.required_evidence
   | _ -> Alcotest.fail "Expected a task with criteria followed by a task without them");
  ignore
    (expect_err "malformed GraphQL task criteria"
       (Wire_tasks.decode_tasks_graphql
          (live_tasks_graphql_json {|{"completionContract":[false],"requiredEvidence":[]}|}))
      : string);
  let enriched = Wire_planning.enrich_planning_with_tasks ~observed_at:t0 snap tasks in
  Alcotest.(check int) "enriched has 2 tasks" 2 (List.length enriched.tasks);
  let g0_e = List.nth enriched.goals 0 in
  let g1_e = List.nth enriched.goals 1 in
  Alcotest.(check (option int)) "g-count linked_task_count=1" (Some 1)
    (Observed.to_option g0_e.linked_task_count);
  Alcotest.(check (option int)) "g-qty linked_task_count=0" (Some 0)
    (Observed.to_option g1_e.linked_task_count)

let suites =
  [ ( "work_and_board"
    , [ Alcotest.test_case "goal standing" `Quick test_goal_standing
      ; Alcotest.test_case "goal confirmation" `Quick
            test_goal_confirmation_names_the_proof
      ; Alcotest.test_case "goal, task, approval and candle wires" `Quick test_wire_work
      ; Alcotest.test_case "verification outcomes and evidence reads" `Quick
            test_verification_outcome_and_evidence
      ; Alcotest.test_case "board, wiki and memory wires" `Quick test_wire_knowledge
      ; Alcotest.test_case "wiki lint embed kinds and tally" `Quick
            test_wiki_lint_embed_kinds_and_tally
      ; Alcotest.test_case "live_round1_board_and_planning" `Quick
            test_live_round1_wire_payloads
      ] )
  ]
