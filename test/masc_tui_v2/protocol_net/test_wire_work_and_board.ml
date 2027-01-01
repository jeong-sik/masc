open Masc_tui_protocol
open Test_protocol_net_fixture

(* One verification request as [Query.verificationRequests] answers it. *)
let verification_graphql_row ?(evidence = []) ?evidence_error ?required_error ?aggregate state =
  let nullable = function None -> `Null | Some text -> `String text in
  `Assoc
    [ "requestId", `String "v"
    ; "taskId", `String "t"
    ; "taskTitle", `String "Change tempo"
    ; "createdAt", `String "2026-11-21T18:30:00Z"
    ; "submittedBy", `String "composer"
    ; "completionContract", `List []
    ; "requiredArtifacts", `List []
    ; "requiredArtifactsError", nullable required_error
    ; "submittedEvidence", `List (List.map (fun line -> `String line) evidence)
    ; "submittedEvidenceError", nullable evidence_error
    ; "evidenceProjectionError", nullable aggregate
    ; "review",
      `Assoc [ "state", `String state; "detail", `String ""; "actor", `String "reviewer" ]
    ]

let verification_graphql_page
    ?(requests = []) ?backlog_error ?backlog_recovery ?awaiting_unresolved_total
    ?(unreadable_total = 0) ?(truncated = false) ?total () =
  let count = Option.value ~default:(List.length requests) total in
  let nullable = function None -> `Null | Some text -> `String text in
  `Assoc
    [ "data",
      `Assoc
        [ "verificationRequests",
          `Assoc
            [ "total", `Int count
            ; "truncated", `Bool truncated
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
  let request ?evidence ?evidence_error ?required_error ?aggregate state =
    match
      (expect_ok "verification snapshot"
         (decode_verification_snapshot ~view:`All ~offset:0
            (verification_graphql_page
               ~requests:[ verification_graphql_row ?evidence ?evidence_error ?required_error ?aggregate state ]
               ()))).requests
    with
    | [ request ] -> request
    | other -> Alcotest.failf "expected one request, got %d" (List.length other)
  in
  let aggregate = "required artifacts unreadable" in
  let known = request ~aggregate ~required_error:aggregate "APPROVED" in
  Alcotest.(check (result (list string) string)) "required artifacts unavailable"
    (Error aggregate) known.required_artifacts;
  let both = request ~required_error:"unreadable" ~evidence_error:"unreadable"
      ~aggregate:"unreadable; unreadable" "RUNNING" in
  Alcotest.(check bool) "both errors survive even when they have the same wording" true
    (both.required_artifacts = Error "unreadable"
     && both.submitted_evidence = Submission_gap (Submission_unavailable "unreadable")
     && other_evidence_error both = None);
  Alcotest.(check (result (list string) string)) "known empty" (Ok [])
    (request "APPROVED").required_artifacts;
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
         (Wire_goal_confirmation.decode_standing ~node_id:goal_proof.goal_node_id
            (goal_completion_answer ?phase completion))
      = expected)
  in
  let offered = goal_completion_answer (Printf.sprintf
    {|{ "__typename": "GoalProofProven", "verdict": %s }|} goal_verdict_json) in
  ignore (expect_err "the server answered for another Goal"
    (Wire_goal_confirmation.decode_standing ~node_id:"node-goal-2" offered) : string);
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
        (expect_err label (Wire_goal_confirmation.decode_standing ~node_id:goal_proof.goal_node_id answer)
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
  let reply ?(phase = "COMPLETED") ?(completion = "GoalHumanConfirmed") () =
    parse_json (Printf.sprintf
      {|{ "data": { "confirmGoal": {
        "__typename": "GoalConfirmed", "goal": {
          "id":"node-goal-1", "phase":{"kind":%S}, "verification":{
            "__typename":"GoalVerificationRecord", "completion":{
              "__typename":%S, "verdict":%s
            }
          }
        }
      } } }|} phase completion goal_verdict_json)
  in
  expect_ok "the Goal is completed" (Wire_goal_confirmation.decode_confirmed goal_proof (reply ()));
  List.iter (fun (label, expected, answer) ->
    ignore (expect_err label (Wire_goal_confirmation.decode_confirmed expected answer) : string))
    [ "another Goal", {goal_proof with goal_node_id = "other"}, reply ()
    ; "another request", {goal_proof with request_id = "req-2"}, reply ()
    ; "another run", {goal_proof with verification_run_id = "run-2"}, reply ()
    ; "another criterion", {goal_proof with criterion_revision = "rev-2"}, reply ()
    ; "still waiting", goal_proof, reply ~phase:"AWAITING_CONFIRMATION" ()
    ; "not confirmed", goal_proof, reply ~completion:"GoalProofProven" ()
    ];
  let reason = "the Goal has another proof" in
  Alcotest.(check string) "a refusal answers the server's reason" reason
    (expect_err "a refusal"
       (Wire_goal_confirmation.decode_confirmed goal_proof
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
    let goals, _ = expect_ok kind (read_goal kind (Some "VERIFYING")) in
    match goals with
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
  (* Verification requests with review state + strict verdict allowlist *)
  let ver_reqs =
    expect_ok "verification requests"
      (Wire_verification.decode_verification_snapshot ~view:`All ~offset:0
         (verification_graphql_page
            ~requests:[ verification_graphql_row ~evidence:[ "test.log" ] "RUNNING" ]
            ()))
  in
  Alcotest.(check int) "1 verification req" 1 (List.length ver_reqs.requests);
  Alcotest.(check (option int)) "no unreadable record is a count of zero" (Some 0)
    ver_reqs.coverage.unreadable_total;
  let recovered =
    expect_ok "recovered verification backlog"
      (Wire_verification.decode_verification_snapshot ~view:`Pending ~offset:0
         (verification_graphql_page ~backlog_recovery:"last durable backlog"
            ~requests:[ verification_graphql_row "RUNNING" ] ~total:2
            ~awaiting_unresolved_total:7 ~unreadable_total:2 ~truncated:true ()))
  in
  Alcotest.(check bool) "recovery provenance" true
    (recovered.coverage.backlog_issue = Some (Wire_verification.Backlog_recovered "last durable backlog"));
  Alcotest.(check (option int)) "exact unresolved total outside the current page"
    (Some 7) recovered.coverage.awaiting_unresolved_total;
  Alcotest.(check (option int)) "unreadable records" (Some 2) recovered.coverage.unreadable_total;
  Alcotest.(check bool) "additional rows exist" true recovered.coverage.truncated;
  let read ?(offset = 0) view page = Wire_verification.decode_verification_snapshot ~view ~offset page in
  let pending = verification_graphql_page ~awaiting_unresolved_total:0 in
  let row = verification_graphql_row "RUNNING" in
  let invalid label result = ignore (expect_err label result : string) in
  invalid "pending without a join" (read `Pending (verification_graphql_page ()));
  invalid "unexpected join" (read `All (pending ()));
  invalid "more rows than total" (read `Pending (pending ~requests:[row] ~total:0 ()));
  invalid "missing page without truncation" (read `Pending (pending ~total:1 ()));
  invalid "extra page despite complete result" (read `Pending (pending ~truncated:true ()));
  invalid "conflicting backlog markers"
    (read `Pending (pending ~backlog_error:"failed" ~backlog_recovery:"restored" ()));
  invalid "blank recovery cannot make the receipt writable"
    (read `Pending (pending ~backlog_recovery:" " ()));
  invalid "repeated request" (read `Pending (pending ~requests:[row; row] ()));
  invalid "blank artifact error"
    (read `Pending (pending ~requests:[verification_graphql_row ~required_error:" " "RUNNING"] ()));
  let last = expect_ok "last row at a nonzero offset"
      (read ~offset:4 `Pending (pending ~total:5 ~requests:[row] ())) in
  Alcotest.(check int) "one last row" 1 (List.length last.requests);
  ignore (expect_ok "past the end"
            (read ~offset:6 `Pending (pending ~total:5 ())) : Wire_verification.verification_snapshot);
  let verdict_json =
    Wire_verification.encode_verification_verdict ~task_id:"task-10"
      ~expected_workspace:{ base_path = "/repo"; masc_root = "/repo/.masc" }
      ~verification_id:"ver-99"
      ~verdict:(Wire_verification.Verdict_reject { reason = "missing test" })
      ~notes:(Some "please add")
  in
  Alcotest.(check (list string)) "verdict allowlist"
    [ "expected_workspace"; "notes"; "reason"; "task_id"; "verdict"; "verification_id" ]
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
      (Wire_verification.decode_verification_snapshot ~view:`Pending ~offset:0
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
    Wire_approvals.decode_tool_approval_outcome ~keeper:"k1" ~expected_actor:"operator"
      ~expected_workspace:None ~tool_call_id:"tc-1" ~approval_id:"ap-1"
      ~decision:Wire_approvals.Tool_approve
      (`Assoc
        [
          ("keeper", `String "k1");
          ("tool_call_id", `String "tc-1");
          ("approval_id", `String "ap-1");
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
    match expect_ok "wiki page" (Wire_wiki.decode_wiki_page (wiki_page_json ())) with
    | Some page -> page
    | None -> Alcotest.fail "the page decodes as missing"
  in
  Alcotest.(check bool) "a page the server does not have decodes as missing" true
    (Wire_wiki.decode_wiki_page (parse_json {|{ "data": { "wikiPage": null } }|})
     = Ok None);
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
       (Wire_wiki.decode_wiki_page (wiki_page_json ~link_kind:"PAGE" ())));
  Alcotest.(check bool) "an unsupported link of an unknown shape is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_page
          (wiki_page_json ~link_kind:"UNSUPPORTED" ~link_shape:{|"banana"|} ())));
  (match
     Wire_wiki.decode_wiki_page
       (wiki_page_json ~link_kind:"UNSUPPORTED" ~link_shape:{|"anchor"|} ())
   with
  | Ok None -> Alcotest.fail "the page decodes as missing"
  | Ok (Some page) ->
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
  (* Wiki log, search *)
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
  (* Real World Memory *)
  let world_claim_json id claim stage keepers category =
    Printf.sprintf
      {|{ "claimId": "%s", "claim": "%s", "stage": "%s", "supportingKeepers": [%s], "supportCount": %d, "category": "%s", "scope": "workspace" }|}
      id claim stage
      (String.concat ", " (List.map (Printf.sprintf "%S") keepers))
      (List.length keepers) category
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
                "edges": [
                  { "fromFactId": "c1", "toFactId": "c2", "kind": "CONTRADICTS", "reason": "Port conflict" }
                ],
                "writers": {
                  "errorCount": 0, "warnCount": 1,
                  "keepers": [ %s, %s, %s, %s ]
                }
              } } }|}
               (world_claim_json "c1" "The port is 8935" "CONSOLIDATED" [ "k1"; "k3" ] "fact")
               (world_claim_json "c2" "The port is 8936" "WORKING" [ "k2" ] "net")
               (writer_json "k1" "IDLE") (writer_json "k2" "ASKING")
               (writer_json "k3" "RESTING") (writer_json "k4" "REFUSED_AT_BOTTOM"))))
  in
  Alcotest.(check bool) "no digest is a missing briefing" true
    (world_mem.briefing.status = Wire_world_memory.Briefing_missing);
  (match (world_mem.claims, world_mem.conflicts) with
  | [ c1; c2 ], [ { from_claim; to_claim; reason = "Port conflict" } ] ->
      Alcotest.(check bool) "a conflict holds the two claims as they are listed" true
        (from_claim = c1 && to_claim = c2);
      Alcotest.(check (list string)) "and every Keeper that supports each"
        [ "k1"; "k3" ] from_claim.supporting_keepers
  | _ -> Alcotest.fail "expected two claims and one conflict between them");
  (* World Memory with a digest, edges and a stopped writer *)
  let world_mem_mvcc =
    expect_ok "world memory mvcc edges"
      (Wire_world_memory.decode_world_memory
         (parse_json
            (Printf.sprintf
               {|{ "data": { "worldMemory": {
                "state": "AVAILABLE",
                "digest": { "text": "ok", "factCount": 2 },
                "claims": [ %s, %s ],
                "edges": [
                  { "fromFactId": "w1", "toFactId": "w2", "kind": "CONTRADICTS", "reason": "conflict" },
                  { "fromFactId": "w2", "toFactId": "w1", "kind": "REFINES", "reason": "narrows" }
                ],
                "writers": { "errorCount": 1, "warnCount": 0, "keepers": [{
                  "keeper": "k5", "state": "STOPPED", "stopReason": "log diverged",
                  "availableActs": ["RESUME", "ADOPT"],
                  "snapshotFile": { "kind": "PRESENT", "sha": "abc", "bytes": 12 }
                }] }
              } } }|}
               (world_claim_json "w1" "Policy A" "CANONICAL" [ "k1" ] "constraint")
               (world_claim_json "w2" "Policy B" "WORKING" [ "k2" ] "lesson"))))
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
         source_ids_count = 2 });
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
               "writers": null
             } } }|})));
  ignore
    (expect_err "refuse a contradiction with a claim that is not listed"
       (Wire_world_memory.decode_world_memory
          (parse_json
             {|{ "data": { "worldMemory": {
               "state": "AVAILABLE", "digest": null, "claims": [],
               "edges": [{ "fromFactId": "w1", "toFactId": "w2", "kind": "CONTRADICTS", "reason": "gone" }],
               "writers": null
             } } }|})));
  ignore
    (expect_err "reject a stopped writer without its reason"
       (Wire_world_memory.decode_world_memory
          (parse_json
             {|{ "data": { "worldMemory": {
               "state": "AVAILABLE", "digest": null, "claims": [], "edges": [],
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
  (* POST /memory/act still decodes "store": "open" *)
  let act_ans =
    expect_ok "memory act open"
      (Wire_world_memory.decode_memory_act_answer ~keeper:"alice" ~act:Act_resume ~status_code:200
         (parse_json {|{"ok":true,"keeper":"alice","action":"resume","store":"open"}|}))
  in
  Alcotest.(check bool) "memory act done open" true
    (act_ans = Wire_world_memory.Memory_act_done Wire_world_memory.Writer_open);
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
  let goals, live_counts =
    expect_ok "live planning snapshot via GraphQL"
      (Wire_planning.decode_planning_graphql live_planning_json)
  in
  Alcotest.(check int) "live backlog done = 5" 5 live_counts.done_total;
  Alcotest.(check int) "3 live goals decoded" 3 (List.length goals);
  let g0 = List.nth goals 0 in
  let g1 = List.nth goals 1 in
  let g2 = List.nth goals 2 in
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

  (* Live GraphQL Query.tasks with the counts of Query.goals *)
  let counted total done_count =
    Printf.sprintf
      {|{"__typename":"GoalsSnapshot","goals":[{"goalId":"g-count","linkedTaskSummary":{"__typename":"GoalLinkedTasksCounted","total":%d,"done":%d}}]}|}
      total done_count
  in
  let live_tasks_graphql_json ?(goals = counted 9 8) contract =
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
          },
          "goals": %s
        }
      }|} contract goals)
  in
  let read =
    expect_ok "live GraphQL tasks"
      (Wire_tasks.decode_tasks_graphql
         (live_tasks_graphql_json
            {|{"completionContract":["PTY 재시도"],"requiredEvidence":["stderr","입력, 응답"]}|}))
  in
  (match read.tasks with
   | [ ({ contract = Some criteria; _ } as linked)
     ; ({ contract = None; _ } as unlinked)
     ] ->
       ignore
         (expect_err "a linked task takes no second goal"
            (Wire_tasks.check_goal_link_assignable linked)
           : string);
       Alcotest.(check bool) "an unlinked task takes a goal" true
         (Result.is_ok (Wire_tasks.check_goal_link_assignable unlinked));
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
  (* The list holds one row of this Goal. The server counted nine. *)
  let counts goal_id (read : Wire_tasks.tasks_read) =
    Wire_tasks.goal_counts ~goal_id read.linked_counts
    |> Option.map
         (Result.map (fun ({ total; done_count } : Wire_tasks.linked_task_counts) ->
              done_count, total))
  in
  let answer = Alcotest.(option (result (pair int int) string)) in
  Alcotest.check answer "done and total of the Goal" (Some (Ok (8, 9))) (counts "g-count" read);
  Alcotest.check answer "a Goal the server did not name has no count" None (counts "g-qty" read);
  let mixed =
    {|{"__typename":"GoalsSnapshot","goals":[
        {"goalId":"g-count","linkedTaskSummary":{"__typename":"GoalLinkedTasksCounted","total":9,"done":8}},
        {"goalId":"g-qty","linkedTaskSummary":{"__typename":"GoalLinkedTasksUncounted","detail":"row unread"}}]}|}
  in
  let read =
    expect_ok "one Goal uncounted"
      (Wire_tasks.decode_tasks_graphql (live_tasks_graphql_json ~goals:mixed "null"))
  in
  Alcotest.check answer "the other keeps its count" (Some (Ok (8, 9))) (counts "g-count" read);
  Alcotest.check answer "the one says why" (Some (Error "row unread")) (counts "g-qty" read);
  List.iter
    (fun (label, goals, expected) ->
      let read =
        expect_ok label (Wire_tasks.decode_tasks_graphql (live_tasks_graphql_json ~goals "null"))
      in
      Alcotest.(check int) (label ^ ": the Tasks are still read") 2 (List.length read.tasks);
      Alcotest.(check (option string)) (label ^ ": why there is no count") (Some expected)
        (match read.linked_counts with Ok _ -> None | Error reason -> Some reason))
    [ ( "links"
      , {|{"__typename":"GoalTaskLinksUnavailable","detail":"archive is not JSON"}|}
      , "goal task links unavailable: archive is not JSON" )
    ; ( "store"
      , {|{"__typename":"GoalStoreUnavailable","file":"/tmp/goals.json"}|}
      , "goal store unavailable: /tmp/goals.json" )
    ; ( "approvals"
      , {|{"__typename":"ApprovalQueueUnavailable","operatorDetail":"queue locked"}|}
      , "approval queue unavailable: queue locked" )
    ];
  List.iter
    (fun (total, done_count) ->
      ignore
        (expect_err "more Tasks done than there are, or fewer than none"
           (Wire_tasks.decode_tasks_graphql
              (live_tasks_graphql_json ~goals:(counted total done_count) "null"))
          : string))
    [ (1, 2); (3, -1) ]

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
