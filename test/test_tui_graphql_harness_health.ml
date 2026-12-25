(** TUI GraphQL harness-health contract tests
    (RFC a-client-asks-by-name-and-the-shape-is-written-once §3.4 & §5).

    Exercises the exact query generated from
    [lib/masc_tui/protocol/harness_health_graphql.atd] against live
    [Masc.Graphql_api.handle_query] and decodes the server's JSON responses
    through [Masc_tui_protocol.Wire_verification.decode_harness_health]. *)

module Graphql_harness_health = Masc.Graphql_harness_health
module Graphql_api = Masc.Graphql_api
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
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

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

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 then true
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.equal (String.sub haystack i nlen) needle then true
      else loop (i + 1)
    in
    loop 0

let test_generated_path_and_omitted_fields () =
  Alcotest.(check bool)
    "harness_health_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_verification.harness_health_path);
  Alcotest.(check bool)
    "harness_health_path under 7500-char GET limit" true
    (String.length Wire_verification.harness_health_path < 7500);
  Alcotest.(check bool)
    "harnessHealth query omits gateDistribution" false
    (contains_substring ~needle:"gateDistribution" Hh_query.query);
  Alcotest.(check bool)
    "harnessHealth query omits modelIdentityObservation" false
    (contains_substring ~needle:"modelIdentityObservation" Hh_query.query)

let test_live_harness_health_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let empty_resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Hh_query.query ()
  in
  let empty =
    ok_or_fail "empty harnessHealth"
      (Wire_verification.decode_harness_health (Yojson.Safe.from_string empty_resp.body))
  in
  Alcotest.(check string) "empty status idle" "idle" empty.evaluator_status;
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
  Calibration.record_verdict ~base_path ~task_id:"task-hh-ok-reason"
    ~req:req_ok_reason ~result:res_ok_reason ();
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
      gate = Review.Evaluator_unavailable;
      fallback_reason = Some "timeout";
      retryable_runtimes = [];
      model_absent_runtimes = [];
    }
  in
  Calibration.record_verdict ~base_path ~task_id:"task-hh-rej" ~req:req_rej
    ~result:res_rej ();
  Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
  List.iter
    (fun (label, query_text) ->
      let resp =
        Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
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
      Alcotest.(check string) "status healthy" "healthy" snap.evaluator_status;
      Alcotest.(check (option (float 1e-6))) "fallback_ratio"
        (Some (1.0 /. 3.0)) snap.fallback_ratio;
      Alcotest.(check int) "total_verdicts" 3 snap.calibration.total_verdicts;
      Alcotest.(check int) "approve_count" 2 snap.calibration.approve_count;
      Alcotest.(check int) "reject_count" 1 snap.calibration.reject_count;
      Alcotest.(check int) "fallback_count" 1 snap.calibration.fallback_count;
      Alcotest.(check (list string))
        "recent_fallback_reasons" [ "timeout" ]
        snap.calibration.recent_fallback_reasons;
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
      Alcotest.(check string) "ok gate" "structured_tool" r_ok.gate;
      Alcotest.(check harness_decision_testable) "ok decision"
        Wire_verification.Harness_approve r_ok.decision;
      Alcotest.(check string) "ok reason empty" "" r_ok.reason;
      Alcotest.(check string) "ok verdict empty reason" "approve"
        (Wire_verification.harness_verdict_label r_ok);
      Alcotest.(check (option string)) "ok fallback_reason" None
        r_ok.fallback_reason;
      let r_ok_reason = find_row "task-hh-ok-reason" in
      Alcotest.(check string) "ok-reason gate" "structured_tool"
        r_ok_reason.gate;
      Alcotest.(check harness_decision_testable) "ok-reason decision"
        Wire_verification.Harness_approve r_ok_reason.decision;
      Alcotest.(check string) "ok-reason reason" "all checks green"
        r_ok_reason.reason;
      Alcotest.(check string) "ok-reason verdict" "approve:all checks green"
        (Wire_verification.harness_verdict_label r_ok_reason);
      Alcotest.(check (option string)) "ok-reason fallback_reason" None
        r_ok_reason.fallback_reason;
      let r_rej = find_row "task-hh-rej" in
      Alcotest.(check string) "rej gate" "evaluator_unavailable" r_rej.gate;
      Alcotest.(check harness_decision_testable) "rej decision"
        Wire_verification.Harness_reject r_rej.decision;
      Alcotest.(check string) "rej reason preserves colon" "missing:proof"
        r_rej.reason;
      Alcotest.(check string)
        "rej verdict preserves colon in reason" "reject:missing:proof"
        (Wire_verification.harness_verdict_label r_rej);
      Alcotest.(check string) "rej verdict empty reason" "reject"
        (Wire_verification.format_harness_verdict Wire_verification.Harness_reject "");
      Alcotest.(check (option string))
        "rej fallback_reason" (Some "timeout") r_rej.fallback_reason)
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
  let answer ~task_id ~notes_hash =
    Printf.sprintf
      {|{"data":{"harnessHealth":{
          "generatedAt":1700000000.0,
          "scopeNote":"note",
          "overview":{"evaluatorStatus":"HEALTHY","fallbackRatio":0.0,"lastSignalAt":null},
          "calibration":{"totalVerdicts":1,"approveCount":1,"rejectCount":0,"labeledCount":0,
            "falsePositiveCount":0,"falseNegativeCount":0,"agreementRate":0.0,"fallbackCount":0,
            "distinctRuntimeCount":0,"verdictsWithGeneratorRuntime":0,"distinctRuntimeRate":null,
            "recentFallbackReasons":[],"unreadableRecordCount":0},
          "recentVerdicts":[{"timestamp":1.0,"taskId":"%s","taskTitle":"t","agentName":"a",
            "gate":"STRUCTURED_TOOL","decision":"APPROVE","reason":"","evaluatorRuntime":"r",
            "fallbackReason":null,"notesHash":"%s"}],
          "recentVerdictsUnreadableCount":0}}}|}
      task_id notes_hash
    |> Yojson.Safe.from_string |> Wire_verification.decode_harness_health
  in
  let digest = String.make 64 'a' in
  Alcotest.(check bool) "one verdict is read" true
    (Result.is_ok (answer ~task_id:"task" ~notes_hash:digest));
  Alcotest.(check bool) "blank taskId fails closed" true
    (Result.is_error (answer ~task_id:"   " ~notes_hash:digest));
  Alcotest.(check bool) "a notesHash that is no SHA-256 fails closed" true
    (Result.is_error (answer ~task_id:"task" ~notes_hash:"aaaa"));
  let unknown_enum =
    Yojson.Safe.from_string
      {|{"data":{"harnessHealth":{
          "generatedAt":1700000000.0,
          "scopeNote":"note",
          "overview":{"evaluatorStatus":"BROKEN","fallbackRatio":0.0,"lastSignalAt":null},
          "calibration":{"totalVerdicts":0,"approveCount":0,"rejectCount":0,"labeledCount":0,
            "falsePositiveCount":0,"falseNegativeCount":0,"agreementRate":0.0,"fallbackCount":0,
            "distinctRuntimeCount":0,"verdictsWithGeneratorRuntime":0,"distinctRuntimeRate":null,
            "recentFallbackReasons":[],"unreadableRecordCount":0},
          "recentVerdicts":[],
          "recentVerdictsUnreadableCount":0}}}|}
  in
  (match Wire_verification.decode_harness_health unknown_enum with
  | Ok _ -> Alcotest.fail "expected unknown HarnessRailStatus to fail closed"
  | Error _ -> ());
  let bad_shape = Yojson.Safe.from_string {|{"data":{"harnessHealth":{}}}|} in
  match Wire_verification.decode_harness_health bad_shape with
  | Ok _ -> Alcotest.fail "expected malformed harnessHealth to fail closed"
  | Error _ -> ()

let () =
  Alcotest.run "tui_graphql_harness_health"
    [ ( "graphql"
      , [ Alcotest.test_case "generated GET path fits budget and omits unused fields"
            `Quick test_generated_path_and_omitted_fields
        ; Alcotest.test_case "live harnessHealth query round-trip" `Quick
            test_live_harness_health_roundtrip
        ; Alcotest.test_case "fail closed on GraphQL errors, blank taskId, malformed JSON"
            `Quick test_fail_closed_on_errors_blank_task_id_and_malformed
        ] )
    ]
