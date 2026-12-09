open Alcotest

module Calibration = Masc.Eval_calibration
module Review = Masc.Task.Anti_rationalization

let query_harness_health ~base_path query =
  let resp =
    Masc.Graphql_api.handle_query
      ~config:(Masc.Workspace.default_config base_path)
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> Alcotest.failf "expected OK response, got 400: %s" resp.body);
  let json = Yojson.Safe.from_string resp.body in
  check bool "no GraphQL errors" true
    (Yojson.Safe.Util.member "errors" json = `Null);
  Yojson.Safe.Util.(json |> member "data" |> member "harnessHealth")

let temp_dir_counter = ref 0

let with_temp_dir prefix f =
  incr temp_dir_counter;
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "%s-%d-%06d"
         prefix
         (Unix.getpid ())
         !temp_dir_counter)
  in
  Unix.mkdir dir 0o755;
  let rec rm_rf path =
    if Sys.file_exists path then
      if Sys.is_directory path
      then (
        Sys.readdir path
        |> Array.iter (fun name -> rm_rf (Filename.concat path name));
        Unix.rmdir path)
      else Sys.remove path
  in
  Fun.protect
    ~finally:(fun () ->
      Masc.Graphql_api.invalidate_harness_health_cache ~base_path:dir ();
      rm_rf dir)
    (fun () -> f dir)

let sample_hash = String.concat "" (List.init 8 (fun _ -> "0123abcd"))

let test_model_identity_gaps_reach_the_dashboard_without_a_zero_rate () =
  with_temp_dir "harness-model-identities" @@ fun dir ->
  let assert_observation ~verdict_count ~runtime_rate =
    let json =
      query_harness_health ~base_path:dir
        {|{
            harnessHealth {
              overview {
                distinctRuntimeRate
                modelIdentityObservation {
                  observedVerdictCount
                  unobservedVerdictCount
                  sameModelIdentityCount
                  distinctModelIdentityCount
                  distinctModelIdentityRate
                  unobservedCauses { producer evaluator both }
                }
              }
              calibration {
                modelIdentityObservation {
                  observedVerdictCount
                  unobservedVerdictCount
                  sameModelIdentityCount
                  distinctModelIdentityCount
                  distinctModelIdentityRate
                  unobservedCauses { producer evaluator both }
                }
              }
            }
          }|}
    in
    let overview = Yojson.Safe.Util.member "overview" json in
    let calibration = Yojson.Safe.Util.member "calibration" json in
    let observation = Yojson.Safe.Util.member "modelIdentityObservation" overview in
    check int "no complete model pair was observed" 0
      Yojson.Safe.Util.(observation |> member "observedVerdictCount" |> to_int);
    check int "the missing coverage reaches the overview" verdict_count
      Yojson.Safe.Util.(observation |> member "unobservedVerdictCount" |> to_int);
    check bool "the overview preserves the ledger's nullable runtime rate" true
      (Yojson.Safe.Util.member "distinctRuntimeRate" overview = runtime_rate);
    check bool "the ledger and overview retain the same identity observation" true
      (observation = Yojson.Safe.Util.member "modelIdentityObservation" calibration);
    check bool "the obsolete model-rate claim is absent" false
      (List.mem_assoc "crossModelRate" (Yojson.Safe.Util.to_assoc overview))
  in
  assert_observation ~verdict_count:0 ~runtime_rate:`Null;
  let req : Review.review_request =
    { task_title = "bound output"; task_description = "review"; task_id = "task-model-gap"
    ; completion_notes = "filed"; agent_name = "producer"; evidence_refs = []; evidence_images = [] } in
  let result : Review.review_result =
    { verdict = Some (Review.Approve "")
    ; evaluator_runtime = "judge-alias"; generator_runtime = Some "producer-alias"
    ; evaluator_execution = None
    ; gate = Review.Structured_tool; fallback_reason = None
    ; retryable_runtimes = []; model_absent_runtimes = [] } in
  Calibration.record_verdict ~base_path:dir ~task_id:"task-model-gap" ~req ~result ();
  Masc.Graphql_api.invalidate_harness_health_cache ~base_path:dir ();
  assert_observation ~verdict_count:1 ~runtime_rate:(`Float 1.0)

(* The recent list goes through the store's one decoder: a row the current
   writer does not produce is not listed, and the envelope says how many rows
   were passed over. The row here is a written one whose runtime key carries
   the name an earlier writer used. *)
let test_recent_verdicts_list_only_rows_the_writer_produces () =
  with_temp_dir "harness-recent-verdicts" @@ fun dir ->
  let req : Review.review_request =
    { task_title = "listed"; task_description = "review"; task_id = "task-listed"
    ; completion_notes = "filed"; agent_name = "producer"; evidence_refs = []; evidence_images = [] } in
  let result : Review.review_result =
    { verdict = Some (Review.Reject "no evidence")
    ; evaluator_runtime = "judge-alias"; generator_runtime = None
    ; evaluator_execution = None
    ; gate = Review.Invalid_verdict; fallback_reason = Some "bad shape"
    ; retryable_runtimes = []; model_absent_runtimes = [] } in
  Calibration.record_verdict ~base_path:dir ~task_id:"task-listed" ~req ~result ();
  let store = Calibration.store ~base_path:dir in
  let written =
    match Dated_jsonl.read_recent store 10 with
    | [ `Assoc fields ] -> fields
    | _ -> Alcotest.fail "expected the one written verdict row"
  in
  let renamed =
    List.map
      (fun (name, value) ->
         if String.equal name "evaluator_runtime" then "evaluator_cascade", value
         else name, value)
      written
  in
  Dated_jsonl.append store (`Assoc renamed);
  let json =
    query_harness_health ~base_path:dir
      {|{
          harnessHealth {
            calibration { totalVerdicts }
            recentVerdicts {
              taskId
              gate
              decision
              reason
              evaluatorRuntime
              fallbackReason
            }
            recentVerdictsUnreadableCount
          }
        }|}
  in
  (match Yojson.Safe.Util.(json |> member "recentVerdicts" |> to_list) with
   | [ row ] ->
     let text name = Yojson.Safe.Util.(row |> member name |> to_string) in
     check string "task" "task-listed" (text "taskId");
     check string "gate" "INVALID_VERDICT" (text "gate");
     check string "decision" "REJECT" (text "decision");
     check string "reason" "no evidence" (text "reason");
     check string "evaluator" "judge-alias" (text "evaluatorRuntime");
     check string "fallback reason" "bad shape" (text "fallbackReason")
   | rows -> Alcotest.failf "expected one listed verdict, got %d" (List.length rows));
  check int "the envelope reports the passed-over row" 1
    Yojson.Safe.Util.(json |> member "recentVerdictsUnreadableCount" |> to_int);
  check int "the statistics count the written verdict only" 1
    Yojson.Safe.Util.(json |> member "calibration" |> member "totalVerdicts" |> to_int)

let test_label_body_approve_parses () =
  match
    Dashboard_harness_health.parse_label_body
      (Printf.sprintf
         {|{"notes_hash": "%s", "verdict": "approve", "reason": ""}|}
         sample_hash)
  with
  | Ok { label_notes_hash; label_verdict; label_reason } ->
      Alcotest.(check string) "hash" sample_hash label_notes_hash;
      Alcotest.(check bool) "approve side" true
        (match label_verdict with
         | Masc.Eval_calibration.Approve_label -> true
         | Masc.Eval_calibration.Reject_label -> false);
      Alcotest.(check string) "reason" "" label_reason
  | Error e -> Alcotest.failf "expected Ok, got: %s" e

let test_label_body_reject_parses () =
  match
    Dashboard_harness_health.parse_label_body
      (Printf.sprintf
         {|{"notes_hash": "%s", "verdict": "reject", "reason": " evidence was sufficient "}|}
         sample_hash)
  with
  | Ok { label_verdict; label_reason; _ } ->
      Alcotest.(check bool) "reject side" true
        (match label_verdict with
         | Masc.Eval_calibration.Reject_label -> true
         | Masc.Eval_calibration.Approve_label -> false);
      Alcotest.(check string) "reason trimmed" "evidence was sufficient"
        label_reason
  | Error e -> Alcotest.failf "expected Ok, got: %s" e

let test_label_body_bad_hash_refused () =
  match
    Dashboard_harness_health.parse_label_body
      {|{"notes_hash": "SHOUTY", "verdict": "approve", "reason": ""}|}
  with
  | Ok _ -> Alcotest.fail "a malformed hash must be refused"
  | Error e ->
      Alcotest.(check bool) "names the hash rule" true
        (Astring.String.is_infix ~affix:"hex" e)

let test_label_body_unknown_verdict_refused () =
  match
    Dashboard_harness_health.parse_label_body
      (Printf.sprintf
         {|{"notes_hash": "%s", "verdict": "maybe", "reason": ""}|}
         sample_hash)
  with
  | Ok _ -> Alcotest.fail "an unknown verdict word must be refused"
  | Error e ->
      Alcotest.(check bool) "names the vocabulary" true
        (Astring.String.is_infix ~affix:"approve" e)

let () =
  Eio_main.run @@ fun _env ->
  run
    "dashboard_harness_health"
    [
      ( "model_identity",
        [ test_case "identity gaps reach the dashboard without a zero rate" `Quick
            test_model_identity_gaps_reach_the_dashboard_without_a_zero_rate ] );
      ( "recent_verdicts",
        [ test_case "only rows the writer produces are listed" `Quick
            test_recent_verdicts_list_only_rows_the_writer_produces ] );
      ( "operator_labels",
        [
          test_case "a well-formed approve label parses" `Quick
            test_label_body_approve_parses;
          test_case "a reject label parses with its reason" `Quick
            test_label_body_reject_parses;
          test_case "a malformed notes hash is refused" `Quick
            test_label_body_bad_hash_refused;
          test_case "an unknown verdict word is refused" `Quick
            test_label_body_unknown_verdict_refused;
        ] );
    ]
