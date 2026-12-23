(** TUI GraphQL verification-runs and goal-verification-runs contract tests
    (RFC a-client-asks-by-name-and-the-shape-is-written-once §3.4 & §5).

    Exercises the exact queries generated from
    [lib/masc_tui/protocol/verification_runs_graphql.atd] and
    [lib/masc_tui/protocol/goal_verification_runs_graphql.atd] against live
    [Masc.Graphql_api.handle_query] and decodes the server's JSON responses
    through [Masc_tui_protocol.Wire_runtime.decode_verification_runs] and
    [Masc_tui_protocol.Wire_runtime.decode_goal_verification_runs]. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_runtime = Masc_tui_protocol.Wire_runtime
module Vr_query = Masc_tui_protocol.Verification_runs_graphql_query
module Gvr_query = Masc_tui_protocol.Goal_verification_runs_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_vr_" "" in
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
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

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

let test_generated_paths_and_omitted_heavy_fields () =
  Alcotest.(check bool)
    "verification_runs_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query="
       Wire_runtime.verification_runs_path);
  Alcotest.(check bool)
    "verification_runs_path under 7500-char GET limit" true
    (String.length Wire_runtime.verification_runs_path < 7500);
  Alcotest.(check bool)
    "verificationRuns query omits tools" false
    (contains_substring ~needle:"tools" Vr_query.query);
  Alcotest.(check bool)
    "goal_verification_runs_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query="
       Wire_runtime.goal_verification_runs_path);
  Alcotest.(check bool)
    "goal_verification_runs_path under 7500-char GET limit" true
    (String.length Wire_runtime.goal_verification_runs_path < 7500);
  Alcotest.(check bool)
    "goalVerificationRuns query omits tools" false
    (contains_substring ~needle:"tools" Gvr_query.query);
  Alcotest.(check bool)
    "goalVerificationRuns query omits criterion" false
    (contains_substring ~needle:"criterion" Gvr_query.query)

let test_live_verification_runs_roundtrip () =
  with_workspace @@ fun ~config ->
  let module Vrr = Masc.Verification_run_registry in
  let reg = Vrr.global () in
  Vrr.register_running reg ~verification_id:"tui-vr-running"
    ~task_id:"task-run" ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-bot" ~started_at:1700001000.0;
  Vrr.register_running reg ~verification_id:"tui-vr-approved"
    ~task_id:"task-ok" ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-bot" ~started_at:1700001001.0;
  Vrr.mark_completed reg ~verification_id:"tui-vr-approved"
    ~outcome:(Vrr.Approved { reason = "all checks green" })
    ~tools:[] ~evaluator_runtime:"codex:gpt-5" ~elapsed_s:2.5 ();
  Vrr.register_running reg ~verification_id:"tui-vr-superseded"
    ~task_id:"task-sup" ~producer:"keeper-a" ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
    ~authority_actor:"verifier-bot" ~started_at:1700001002.0;
  Vrr.mark_completed reg ~verification_id:"tui-vr-superseded"
    ~outcome:(Vrr.Superseded_by { authority = "human-operator" })
    ~tools:[] ~elapsed_s:0.75 ();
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
          (Wire_runtime.decode_verification_runs
             (Yojson.Safe.from_string resp.body))
      in
      Alcotest.(check int)
        (label ^ " count matches runs length")
        (List.length snap.runs) snap.count;
      let find_row id =
        match
          List.find_opt
            (fun (r : Wire_runtime.verifier_run_row) -> String.equal r.run_id id)
            snap.runs
        with
        | Some r -> r
        | None -> Alcotest.failf "%s missing row %s" label id
      in
      let r_run = find_row "tui-vr-running" in
      Alcotest.(check string) "running status" "running" r_run.status;
      Alcotest.(check (option (float 0.001))) "running elapsed" None r_run.elapsed_s;
      let r_ok = find_row "tui-vr-approved" in
      Alcotest.(check string) "approved status" "approved" r_ok.status;
      Alcotest.(check (option string))
        "approved detail" (Some "all checks green") r_ok.detail;
      Alcotest.(check (option string))
        "approved runtime" (Some "codex:gpt-5") r_ok.evaluator_runtime;
      let r_sup = find_row "tui-vr-superseded" in
      Alcotest.(check string) "superseded status" "superseded_by" r_sup.status;
      Alcotest.(check (option string))
        "superseded detail" (Some "human-operator") r_sup.detail)
    [ ("formatted query", Vr_query.query)
    ; ("compact query", Vr_query.compact_query)
    ]

let test_live_goal_verification_runs_roundtrip () =
  with_workspace @@ fun ~config ->
  let module Gvrr = Masc.Goal_verification_run_registry in
  let reg = Gvrr.global () in
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Verified"))
  in
  let criterion =
    Goal_store.Criterion
      {
        revision = "r1";
        title = "Goal";
        measure;
        procedure = "Verify";
      }
  in
  Gvrr.register_running reg ~run_id:"tui-gvr-committed" ~goal_id:"goal-1"
    ~request_id:"req-1" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-bot" ~started_at:1700002000.0;
  Gvrr.mark_completed reg ~run_id:"tui-gvr-committed" ~outcome:Gvrr.Committed
    ~evaluated_verdict:(Some (Gvrr.Approved { reason = "proof valid" }))
    ~tools:[] ~evaluator_runtime:"claude:sonnet" ~elapsed_s:3.0 ();
  Gvrr.register_running reg ~run_id:"tui-gvr-deferred" ~goal_id:"goal-2"
    ~request_id:"req-2" ~criterion ~review_kind:Gvrr.Proof
    ~authority_actor:"goal-bot" ~started_at:1700002001.0;
  Gvrr.mark_completed reg ~run_id:"tui-gvr-deferred"
    ~outcome:(Gvrr.Deferred { detail = "no sandbox" })
    ~evaluated_verdict:None ~tools:[] ~elapsed_s:1.0 ();
  Gvrr.record_scan_skipped reg ~run_id:"tui-gvr-skipped"
    ~started_at:1700002002.0
    ~unavailable:
      {
        Goal_store.file = "goals.json";
        reason =
          Goal_store.Schema_rejected { field = "status"; detail = "forbidden" };
        mirror = Goal_store.Mirror_absent;
        reset_step = Goal_store.Repair_field "status";
      };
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
          (Wire_runtime.decode_goal_verification_runs
             (Yojson.Safe.from_string resp.body))
      in
      let find_row id =
        match
          List.find_opt
            (fun (r : Wire_runtime.verifier_run_row) -> String.equal r.run_id id)
            snap.runs
        with
        | Some r -> r
        | None -> Alcotest.failf "%s missing row %s" label id
      in
      let committed = find_row "tui-gvr-committed" in
      Alcotest.(check string) "committed status" "committed" committed.status;
      Alcotest.(check (option string))
        "committed verdict reason" (Some "proof valid") committed.detail;
      let deferred = find_row "tui-gvr-deferred" in
      Alcotest.(check string) "deferred status" "deferred" deferred.status;
      Alcotest.(check (option string))
        "deferred detail" (Some "no sandbox") deferred.detail;
      let skipped = find_row "tui-gvr-skipped" in
      Alcotest.(check string) "skipped status" "scan_skipped" skipped.status;
      Alcotest.(check (option string))
        "skipped detail" (Some "schema_rejected") skipped.detail)
    [ ("formatted query", Gvr_query.query)
    ; ("compact query", Gvr_query.compact_query)
    ]

let test_fail_closed_on_errors_and_blank_ids () =
  let err_env =
    `Assoc
      [ ("data", `Null)
      ; ("errors", `List [ `Assoc [ ("message", `String "denied") ] ])
      ]
  in
  (match Wire_runtime.decode_verification_runs err_env with
  | Ok _ -> Alcotest.fail "expected verificationRuns errors to fail closed"
  | Error msg -> Alcotest.(check string) "vr error" "denied" msg);
  (match Wire_runtime.decode_goal_verification_runs err_env with
  | Ok _ -> Alcotest.fail "expected goalVerificationRuns errors to fail closed"
  | Error msg -> Alcotest.(check string) "gvr error" "denied" msg);
  let blank_vr =
    Yojson.Safe.from_string
      {|{"data":{"verificationRuns":{"__typename":"VerificationRunsSnapshot","generatedAt":"2026-12-07T00:00:00Z",
         "runs":[{"verificationId":"  ","taskId":"t-1","authorityActor":"v",
                  "startedAt":1.0,"state":{"__typename":"VerificationRunRunning","running":true}}]}}}|}
  in
  (match Wire_runtime.decode_verification_runs blank_vr with
  | Ok _ -> Alcotest.fail "expected blank verificationId to fail closed"
  | Error _ -> ());
  let blank_gvr =
    Yojson.Safe.from_string
      {|{"data":{"goalVerificationRuns":{"generatedAt":"2026-12-07T00:00:00Z",
         "rows":[{"__typename":"GoalVerificationReviewRun","runId":"r-1","goalId":" ",
                  "authorityActor":"v","startedAt":1.0,
                  "state":{"__typename":"GoalVerificationRunRunning","running":true}}]}}}|}
  in
  (match Wire_runtime.decode_goal_verification_runs blank_gvr with
  | Ok _ -> Alcotest.fail "expected blank goalId to fail closed"
  | Error _ -> ());
  let unavailable_vr =
    Yojson.Safe.from_string
      {|{"data":{"verificationRuns":{"__typename":"VerificationRunsUnavailable","detail":"registry down"}}}|}
  in
  (match Wire_runtime.decode_verification_runs unavailable_vr with
   | Ok _ -> Alcotest.fail "expected unavailable verificationRuns to fail closed"
   | Error msg ->
       Alcotest.(check string)
         "vr unavailable detail surfaces"
         "verificationRuns unavailable: registry down" msg);
  let bad_shape = Yojson.Safe.from_string {|{"data":{"verificationRuns":{}}}|} in
  match Wire_runtime.decode_verification_runs bad_shape with
  | Ok _ -> Alcotest.fail "expected malformed verificationRuns to fail closed"
  | Error _ -> ()

let () =
  Alcotest.run "tui_graphql_verification_runs"
    [ ( "graphql"
      , [ Alcotest.test_case "generated GET paths fit budget and omit heavy fields"
            `Quick test_generated_paths_and_omitted_heavy_fields
        ; Alcotest.test_case "live verificationRuns query round-trip" `Quick
            test_live_verification_runs_roundtrip
        ; Alcotest.test_case "live goalVerificationRuns query round-trip" `Quick
            test_live_goal_verification_runs_roundtrip
        ; Alcotest.test_case "fail closed on GraphQL errors, blank IDs, malformed JSON"
            `Quick test_fail_closed_on_errors_and_blank_ids
        ] )
    ]
