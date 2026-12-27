(** TUI GraphQL harness-health contract tests
    (RFC a-client-asks-by-name-and-the-shape-is-written-once §3.4 & §5).

    Exercises the exact query generated from
    [lib/masc_tui/protocol/harness_health_graphql.atd] against live
    [Masc_test_graphql.handle_query] and decodes the server's JSON responses
    through [Masc_tui_protocol.Wire_verification.decode_harness_health]. *)

module Graphql_harness_health = Masc.Graphql_harness_health
module Workspace = Masc.Workspace
module Wire_verification = Masc_tui_protocol.Wire_verification
module Hh_query = Masc_tui_protocol.Harness_health_graphql_query
module Calibration = Masc.Eval_calibration
module Review = Masc.Task.Anti_rationalization

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_hh_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~base_path ~config)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let harness_decision_testable =
  let pp fmt = function
    | Wire_verification.Harness_approve -> Format.pp_print_string fmt "Harness_approve"
    | Wire_verification.Harness_reject -> Format.pp_print_string fmt "Harness_reject"
  in
  let equal a b =
    match (a, b) with
    | Wire_verification.Harness_approve, Wire_verification.Harness_approve
    | Wire_verification.Harness_reject, Wire_verification.Harness_reject ->
        true
    | Wire_verification.Harness_approve, Wire_verification.Harness_reject
    | Wire_verification.Harness_reject, Wire_verification.Harness_approve ->
        false
  in
  Alcotest.testable pp equal

let test_generated_path () =
  Alcotest.(check bool)
    "harness_health_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_verification.harness_health_path);
  Alcotest.(check bool)
    "harness_health_path under 7500-char GET limit" true
    (String.length Wire_verification.harness_health_path < 7500)

let test_live_harness_health_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let empty_resp =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Hh_query.query ()
  in
  let empty =
    ok_or_fail "empty harnessHealth"
      (Wire_verification.decode_harness_health (Yojson.Safe.from_string empty_resp.body))
  in
  Alcotest.(check (option (float 1e-6))) "no verdict yet" None
    empty.last_signal_at;
  Alcotest.(check int) "empty total_verdicts" 0 empty.calibration.total_verdicts;
  Alcotest.(check int) "empty recent_verdicts" 0
    (List.length empty.recent_verdicts);
  let req_ok : Review.review_request =
    {
      task_title = "Ship feature";
      task_description = "desc";
      task_id = "task-hh-ok";
      completion_notes = "done";
      agent_name = "alpha";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res_ok : Review.review_result =
    {
      verdict = Some (Review.Approve "");
      evaluator_runtime = "judge-1";
      generator_runtime = Some "prod-1";
      evaluator_execution = None;
      gate = Review.Structured_tool;
      fallback_reason = None;
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Calibration.record_verdict ~base_path ~task_id:"task-hh-ok" ~req:req_ok
    ~result:res_ok ();
  let req_ok_reason : Review.review_request =
    {
      task_title = "Ship verified patch";
      task_description = "desc";
      task_id = "task-hh-ok-reason";
      completion_notes = "verified";
      agent_name = "gamma";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res_ok_reason : Review.review_result =
    {
      verdict = Some (Review.Approve "all checks green");
      evaluator_runtime = "judge-1";
      generator_runtime = Some "prod-2";
      evaluator_execution = None;
      gate = Review.Structured_tool;
      fallback_reason = None;
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  let module Original = Masc.Verifier_review_original in
  let verification_id = "verification-hh-reason" in
  let question : Review.verdict_question =
    { completion_contract = None; required_evidence = []; evidence_posture = Review.Note_only
    ; few_shot_block = ""; confirmation = None }
  in
  let lookup : Original.lookup =
    { granted_root = Review.Producer_tree [ "docs" ]; granted_tools = [ "lookup_read" ]
    ; question_digest = String.make 64 'a'; authority_digest = String.make 64 'b' }
  in
  let original =
    Original.prepare ~generator_runtime:None ~verification_id ~attempt:1
      ~question ~lookup req_ok_reason
    |> ok_or_fail "prepare original review"
  in
  Calibration.record_review_verdict ~base_path ~original ~result:res_ok_reason;
  let req_rej : Review.review_request =
    {
      task_title = "Missing evidence";
      task_description = "desc";
      task_id = "task-hh-rej";
      completion_notes = "wip";
      agent_name = "beta";
      evidence_refs = [];
      evidence_images = [];
    }
  in
  let res_rej : Review.review_result =
    {
      verdict = Some (Review.Reject { reason = "missing:proof"; flaws = None });
      evaluator_runtime = "judge-1";
      generator_runtime = None;
      evaluator_execution = None;
      gate = Review.Structured_tool;
      fallback_reason = None;
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Calibration.record_verdict ~base_path ~task_id:"task-hh-rej" ~req:req_rej
    ~result:res_rej ();
  (* The evaluator then fails. Nobody judged, so the answer below is the one
     the three verdicts give. *)
  Calibration.record_verdict ~base_path ~task_id:"task-hh-failed" ~req:req_rej
    ~result:
      { res_rej with
        verdict = None
      ; gate = Review.Evaluator_unavailable
      ; fallback_reason = Some "timeout"
      } ();
  Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
  List.iter
    (fun (label, query_text) ->
      let resp =
        Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
          ~allow_mutations:false ~query:query_text ()
      in
      (match resp.status with
      | `OK -> ()
      | `Bad_request ->
          Alcotest.failf "%s returned 400: %s" label resp.body);
      let snap =
        ok_or_fail label
          (Wire_verification.decode_harness_health (Yojson.Safe.from_string resp.body))
      in
      Alcotest.(check int) "total_verdicts" 3 snap.calibration.total_verdicts;
      Alcotest.(check int) "approve_count" 2 snap.calibration.approve_count;
      Alcotest.(check int) "reject_count" 1 snap.calibration.reject_count;
      let find_row tid =
        match
          List.find_opt
            (fun (r : Wire_verification.harness_verdict_row) ->
              String.equal r.task_id tid)
            snap.recent_verdicts
        with
        | Some r -> r
        | None -> Alcotest.failf "%s missing row %s" label tid
      in
      let r_ok = find_row "task-hh-ok" in
      Alcotest.(check (option string)) "standalone verdict has no request" None r_ok.review_request_id;
      Alcotest.(check harness_decision_testable) "ok decision"
        Wire_verification.Harness_approve r_ok.decision;
      Alcotest.(check string) "ok reason empty" "" r_ok.reason;
      Alcotest.(check string) "ok verdict empty reason" "approve"
        (Wire_verification.harness_verdict_label r_ok);
      let r_ok_reason = find_row "task-hh-ok-reason" in
      Alcotest.(check (option string)) "request from the recorded review"
        (Some verification_id) r_ok_reason.review_request_id;
      Alcotest.(check harness_decision_testable) "ok-reason decision"
        Wire_verification.Harness_approve r_ok_reason.decision;
      Alcotest.(check string) "ok-reason reason" "all checks green"
        r_ok_reason.reason;
      Alcotest.(check string) "ok-reason verdict" "approve:all checks green"
        (Wire_verification.harness_verdict_label r_ok_reason);
      let r_rej = find_row "task-hh-rej" in
      Alcotest.(check harness_decision_testable) "rej decision"
        Wire_verification.Harness_reject r_rej.decision;
      Alcotest.(check string) "rej reason preserves colon" "missing:proof"
        r_rej.reason;
      Alcotest.(check string)
        "rej verdict preserves colon in reason" "reject:missing:proof"
        (Wire_verification.harness_verdict_label r_rej);
      Alcotest.(check string) "rej verdict empty reason" "reject"
        (Wire_verification.format_harness_verdict Wire_verification.Harness_reject "");
      Alcotest.(check (option (float 1e-6))) "the last verdict is the newest one"
        (Some
           (List.fold_left
              (fun newest (r : Wire_verification.harness_verdict_row) ->
                Float.max newest r.timestamp)
              0. snap.recent_verdicts))
        snap.last_signal_at)
    [ ("formatted query", Hh_query.query)
    ; ("compact query", Hh_query.compact_query)
    ]

let test_fail_closed_on_errors_blank_task_id_and_malformed () =
  let err_env =
    `Assoc
      [ ("data", `Null)
      ; ("errors", `List [ `Assoc [ ("message", `String "denied") ] ])
      ]
  in
  (match Wire_verification.decode_harness_health err_env with
  | Ok _ -> Alcotest.fail "expected GraphQL errors to fail closed"
  | Error msg -> Alcotest.(check string) "error message" "denied" msg);
  let blank_task =
    Yojson.Safe.from_string
      {|{"data":{"harnessHealth":{
          "generatedAt":1700000000.0,
          "scopeNote":"note",
          "overview":{"lastSignalAt":null},
          "calibration":{"totalVerdicts":1,"approveCount":1,"rejectCount":0,"labeledCount":0,
            "falsePositiveCount":0,"falseNegativeCount":0,"agreementRate":0.0,
            "distinctRuntimeCount":0,"verdictsWithGeneratorRuntime":0,"distinctRuntimeRate":null,
            "unreadableRecordCount":0},
          "recentVerdicts":[{"timestamp":1.0,"taskId":"   ","taskTitle":"t","agentName":"a",
            "decision":"APPROVE","reason":"","evaluatorRuntime":"r","notesHash":"","verificationId":null}],
          "recentVerdictsUnreadableCount":0}}}|}
  in
  (match Wire_verification.decode_harness_health blank_task with
  | Ok _ -> Alcotest.fail "expected blank taskId to fail closed"
  | Error _ -> ());
  let unknown_enum =
    Yojson.Safe.from_string
      {|{"data":{"harnessHealth":{
          "generatedAt":1700000000.0,
          "scopeNote":"note",
          "overview":{"lastSignalAt":null},
          "calibration":{"totalVerdicts":1,"approveCount":0,"rejectCount":0,"labeledCount":0,
            "falsePositiveCount":0,"falseNegativeCount":0,"agreementRate":0.0,
            "distinctRuntimeCount":0,"verdictsWithGeneratorRuntime":0,"distinctRuntimeRate":null,
            "unreadableRecordCount":0},
          "recentVerdicts":[{"timestamp":1.0,"taskId":"t-1","taskTitle":"t","agentName":"a",
            "decision":"MAYBE","reason":"","evaluatorRuntime":"r","notesHash":"","verificationId":null}],
          "recentVerdictsUnreadableCount":0}}}|}
  in
  (match Wire_verification.decode_harness_health unknown_enum with
  | Ok _ -> Alcotest.fail "expected unknown HarnessVerdictDecision to fail closed"
  | Error _ -> ());
  let bad_shape = Yojson.Safe.from_string {|{"data":{"harnessHealth":{}}}|} in
  match Wire_verification.decode_harness_health bad_shape with
  | Ok _ -> Alcotest.fail "expected malformed harnessHealth to fail closed"
  | Error _ -> ()

let () =
  Alcotest.run "tui_graphql_harness_health"
    [ ( "graphql"
      , [ Alcotest.test_case "generated GET path fits budget" `Quick
            test_generated_path
        ; Alcotest.test_case "live harnessHealth query round-trip" `Quick
            test_live_harness_health_roundtrip
        ; Alcotest.test_case "fail closed on GraphQL errors, blank taskId, malformed JSON"
            `Quick test_fail_closed_on_errors_blank_task_id_and_malformed
        ] )
    ]
