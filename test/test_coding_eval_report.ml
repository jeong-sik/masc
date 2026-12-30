open Alcotest
module Report = Coding_eval_report
module Eval = Masc.Eval_harness

let require = function Ok x -> x | Error reason -> fail reason

let case =
  Coding_eval_case.of_json
    (`Assoc
       [ "id", `String "sample"
       ; "level", `String "L1"
       ; "lang", `String "ocaml"
       ; "timeout_sec", `Int 10
       ; "prompt", `String "Repair the fixture."
       ; "description", `String "Sampling"
       ; "verify", `String "verify.sh"
       ])
  |> require

let episode i passed =
  Report.row_of_json
    (`Assoc
       [ "case_id", `String case.id
       ; "run_id", `String (Printf.sprintf "sample-%d" i)
       ; "run_index", `Int i
       ; "model", `String "model"
       ; "provider", `String "provider"
       ; "experiment_digest", `String (String.make 64 'a')
       ; "memory_mode", `String "off"
       ; "status", `String "ok"
       ; "verify_exit", `Int (if passed then 0 else 1)
       ; "passed", `Bool passed
       ; "recorded_at", `Int (100 + i)
       ; "duration_ms", `Int 200
       ; "tool_calls", `List []
       ; "usage_scope", `Null
       ])
  |> require

let test_comparable_samples () =
  let open Yojson.Safe.Util in
  let rows = List.init 5 (fun i -> episode i (i = 1)) in
  let check_k k probability reliability =
    let report = Report.build_suite ~cases:[case] ~rows ~k |> require in
    let cohort = Report.report_json report |> member "cohorts" |> to_list |> List.hd in
    let result = member "results" cohort |> to_list |> List.hd in
    check int "draw size" k (result |> member "k" |> to_int);
    check int "observed runs" 5 (result |> member "runs" |> to_int);
    check int "oracle passes" 1 (result |> member "passed_runs" |> to_int);
    check (float 1e-10) "run rate" 0.2 (result |> member "run_pass_rate" |> to_number);
    check (float 1e-10) "cohort rate" 0.2 (cohort |> member "overall_pass_rate" |> to_number);
    check (option (float 1e-10)) "probability of any success in the draw"
      probability (result |> member "pass_at_k" |> to_number_option);
    check (option (float 1e-10)) "probability that all draws succeed"
      reliability (result |> member "pass_hat_k" |> to_number_option);
    check (list bool) "changing k preserves each verdict"
      [false; true; false; false; false]
      (Report.runs_of_report report |> List.map (fun (r : Eval.eval_run) -> r.passed))
  in
  check_k 1 (Some 0.2) (Some 0.2);
  check_k 3 (Some 0.6) (Some 0.0);
  check_k 5 (Some 1.) (Some 0.0);
  check_k 6 None None;
  let mostly_passing = List.init 5 (fun i -> episode i (i <> 0)) in
  let report = Report.build_suite ~cases:[case] ~rows:mostly_passing ~k:3 |> require in
  let cohort = Report.report_json report |> member "cohorts" |> to_list |> List.hd in
  let result = member "results" cohort |> to_list |> List.hd in
  check (option (float 1e-10)) "pass@3 with 4/5 passes"
    (Some 1.) (result |> member "pass_at_k" |> to_number_option);
  check (option (float 1e-10)) "pass^3 with 4/5 passes"
    (Some 0.4) (result |> member "pass_hat_k" |> to_number_option);
  check bool "a zero draw is not an evaluation" true
    (Result.is_error (Report.build_suite ~cases:[case] ~rows ~k:0))

let test_sample_boundaries () =
  let prob = check (option (float 1e-10)) in
  prob "all failed" (Some 0.) (Eval.compute_pass_at_k ~n:2 ~c:0 ~k:2);
  prob "no episodes" None (Eval.compute_pass_at_k ~n:0 ~c:0 ~k:1);
  prob "even a passing run cannot fill a two-run draw" None
    (Eval.compute_pass_at_k ~n:1 ~c:1 ~k:2);
  prob "impossible count" None (Eval.compute_pass_at_k ~n:2 ~c:3 ~k:1);
  prob "negative count" None (Eval.compute_pass_at_k ~n:2 ~c:(-1) ~k:1);
  prob "pass^3 with 4/5 passes" (Some 0.4) (Eval.compute_pass_hat_k ~n:5 ~c:4 ~k:3);
  prob "pass^k all failed" (Some 0.) (Eval.compute_pass_hat_k ~n:2 ~c:0 ~k:2);
  prob "pass^k fewer passes than k" (Some 0.) (Eval.compute_pass_hat_k ~n:5 ~c:2 ~k:3);
  prob "pass^k all passed (k = n)" (Some 1.) (Eval.compute_pass_hat_k ~n:3 ~c:3 ~k:3);
  prob "pass^k all passed (k < n)" (Some 1.) (Eval.compute_pass_hat_k ~n:5 ~c:5 ~k:3);
  prob "pass^1 equals pass@1"
    (Eval.compute_pass_at_k ~n:5 ~c:3 ~k:1)
    (Eval.compute_pass_hat_k ~n:5 ~c:3 ~k:1);
  prob "pass^1 exact value" (Some 0.6) (Eval.compute_pass_hat_k ~n:5 ~c:3 ~k:1);
  prob "pass^k no episodes" None (Eval.compute_pass_hat_k ~n:0 ~c:0 ~k:1);
  prob "pass^k zero draw" None (Eval.compute_pass_hat_k ~n:2 ~c:1 ~k:0);
  prob "pass^k negative draw" None (Eval.compute_pass_hat_k ~n:2 ~c:1 ~k:(-1));
  prob "pass^k draw exceeds episodes" None (Eval.compute_pass_hat_k ~n:1 ~c:1 ~k:2);
  prob "pass^k impossible count" None (Eval.compute_pass_hat_k ~n:2 ~c:3 ~k:1);
  prob "pass^k negative count" None (Eval.compute_pass_hat_k ~n:2 ~c:(-1) ~k:1);
  prob "pass^k negative episodes" None (Eval.compute_pass_hat_k ~n:(-1) ~c:0 ~k:1)

let () =
  run "coding-eval-report"
    [ "samples", [ test_case "recorded runs and sampled pass probability" `Quick test_comparable_samples
                 ; test_case "missing and invalid evidence" `Quick test_sample_boundaries ] ]
