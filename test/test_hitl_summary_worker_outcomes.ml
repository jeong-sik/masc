open Alcotest

module QT = Keeper_approval_queue_rules_types

module Worker = Masc.Hitl_summary_worker

(* {1 Run-registry outcome}

   A finished exact run reached [Exact_lane_run_registry.Succeeded] whether or
   not it produced a summary: [Flow_semantic_candidates_exhausted] quarantines
   the candidate, returns [Executed] like a judged run, and the caller
   synthesised an output for the missing summary. A run that judged nothing was
   indistinguishable from one that did.

   Both arms are pinned here because the decision is now a named function and
   the outcome type has a variant for each. *)

let summary_fixture () : QT.hitl_context_summary =
  { summary_version = QT.current_hitl_context_summary_version
  ; generated_at = 1000.0
  ; model_run_id = "run-fixture"
  ; context_summary = "context"
  ; key_questions = [ "q1" ]
  ; judgment = QT.Approve
  ; rationale = "because"
  }
;;

let test_observed_summary_earns_succeeded () =
  let outcome, output =
    Worker.For_testing.run_outcome_of_observed_summary
      ~last_outcome:None
      (Some (summary_fixture ()))
  in
  (match outcome with
   | Masc.Exact_lane_run_registry.Succeeded -> ()
   | Masc.Exact_lane_run_registry.Cancelled -> Alcotest.fail "expected Succeeded, got Cancelled"
   | Masc.Exact_lane_run_registry.Failed { code; _ } ->
     Alcotest.failf "expected Succeeded, got Failed %s" code);
  Alcotest.(check bool) "output carries the summary" true (output <> `Null)
;;

(* The point of the whole sink: a flow that ends without a summary tells the
   run registry which branch it was on, instead of every failure arriving as
   one indistinguishable code. *)
let test_missing_summary_reports_the_last_branch () =
  List.iter
    (fun (outcome_variant, expected_code) ->
       match
         Worker.For_testing.run_outcome_of_observed_summary
           ~last_outcome:(Some outcome_variant)
           None
       with
       | Masc.Exact_lane_run_registry.Failed { code; detail }, _ ->
         Alcotest.(check string) "code is the branch" expected_code code;
         Alcotest.(check bool)
           "detail names the branch too"
           true
           (let n = String.length expected_code in
            let rec scan i =
              i + n <= String.length detail
              && (String.sub detail i n = expected_code || scan (i + 1))
            in
            scan 0)
       | Masc.Exact_lane_run_registry.Succeeded, _ ->
         Alcotest.fail "a run with no summary was recorded as Succeeded"
       | Masc.Exact_lane_run_registry.Cancelled, _ ->
         Alcotest.fail "expected Failed, got Cancelled")
    Worker.
      [ Candidates_exhausted, "exact_candidates_exhausted"
      ; Execution_failed, "exact_execution_failed"
      ; Provenance_mismatch, "exact_provenance_mismatch"
      ; Cli_slots_exhausted, "exact_cli_slots_exhausted"
      ]
;;

let test_missing_summary_earns_failed () =
  let outcome, output =
    Worker.For_testing.run_outcome_of_observed_summary ~last_outcome:None None
  in
  (match outcome with
   | Masc.Exact_lane_run_registry.Failed { code; detail } ->
     Alcotest.(check string) "code names the absent branch" "no_branch_recorded" code;
     Alcotest.(check bool) "detail is not empty" true (String.trim detail <> "")
   | Masc.Exact_lane_run_registry.Succeeded ->
     Alcotest.fail "a run that produced no summary was recorded as Succeeded"
   | Masc.Exact_lane_run_registry.Cancelled -> Alcotest.fail "expected Failed, got Cancelled"
  );
  Alcotest.(check bool) "no output is synthesised" true (output = `Null)
;;

let test_resolved_source_is_not_a_judgment_failure () =
  let outcome, output =
    Worker.For_testing.run_outcome_of_observed_summary
      ~last_outcome:(Some Worker.Source_resolved) None in
  (match outcome with
   | Masc.Exact_lane_run_registry.Cancelled -> ()
   | Masc.Exact_lane_run_registry.Succeeded -> Alcotest.fail "no judgment was produced"
   | Masc.Exact_lane_run_registry.Failed _ -> Alcotest.fail "resolved source was called a failure");
  Alcotest.(check string) "cancellation records why no judgment exists"
    "source_resolved_without_recorded_judgment"
    Yojson.Safe.Util.(member "reason" output |> to_string)
;;

let test_source_resolution_preserves_prior_failure () =
  let last = Worker.For_testing.next_observed_outcome
    (Some Worker.Execution_failed) Worker.Source_resolved in
  (match last with
   | Some Worker.Execution_failed -> ()
   | _ -> Alcotest.fail "source resolution erased the execution failure");
  let outcome, _ = Worker.For_testing.run_outcome_of_observed_summary
    ~last_outcome:last None in
  match outcome with
  | Masc.Exact_lane_run_registry.Failed { code; _ } ->
    Alcotest.(check string) "actual failure keeps its code" "exact_execution_failed" code
  | _ -> Alcotest.fail "prior provider failure was cancelled"
;;

(* The metric label text is the contract with anything reading the
   [HitlSummaryOutcomes] counter, so this suite keeps its own copy of every
   pair and checks the module still spells them the same way.

   [pinned_label] is deliberately an exhaustive match rather than a lookup:
   a variant added to [flow_outcome] stops this file from compiling until
   someone decides what the new branch is called on the wire. The list below
   is not enforced the same way -- nothing makes you append to it -- but the
   compile error lands first, which is where both get noticed. *)
let pinned_label : Worker.flow_outcome -> string = function
  | Ok_summary -> "ok_summary"
  | Ok_summary_cli -> "ok_summary_cli"
  | Source_resolved -> "exact_source_resolved"
  | Identity_unbound -> "exact_identity_unbound"
  | Identity_unbound_source_changed -> "exact_identity_unbound_source_changed"
  | Terminal_sync_unconfirmed -> "exact_terminal_sync_unconfirmed"
  | Terminal_persistence_failure -> "exact_terminal_persistence_failure"
  | Terminal_rejected -> "exact_terminal_rejected"
  | Provenance_mismatch -> "exact_provenance_mismatch"
  | Domain_invalid_output -> "exact_domain_invalid_output"
  | Attempt_replay -> "exact_attempt_replay"
  | Attempt_start_failed -> "exact_attempt_start_failed"
  | Measurement_start_failed -> "exact_measurement_start_failed"
  | Measurement_callback_failed -> "exact_measurement_callback_failed"
  | Candidates_exhausted -> "exact_candidates_exhausted"
  | Bind_failed -> "exact_bind_failed"
  | Release_failed -> "exact_release_failed"
  | Execution_failed -> "exact_execution_failed"
  | Cli_slots_exhausted -> "exact_cli_slots_exhausted"
  | Slots_held -> "exact_slots_held"
  | Cancellation -> "exact_cancellation"
  | Cancellation_settlement_failed -> "exact_cancellation_settlement_failed"
  | Crashed -> "crashed"
;;

let all_outcomes =
  Worker.
    [ Ok_summary
    ; Ok_summary_cli
    ; Source_resolved
    ; Identity_unbound
    ; Identity_unbound_source_changed
    ; Terminal_sync_unconfirmed
    ; Terminal_persistence_failure
    ; Terminal_rejected
    ; Provenance_mismatch
    ; Domain_invalid_output
    ; Attempt_replay
    ; Attempt_start_failed
    ; Measurement_start_failed
    ; Measurement_callback_failed
    ; Candidates_exhausted
    ; Bind_failed
    ; Release_failed
    ; Execution_failed
    ; Cli_slots_exhausted
    ; Slots_held
    ; Cancellation
    ; Cancellation_settlement_failed
    ; Crashed ]
;;

let test_outcome_labels_are_stable () =
  Alcotest.(check int)
    "every flow_outcome is listed"
    23
    (List.length all_outcomes);
  List.iter
    (fun outcome ->
       let expected = pinned_label outcome in
       Alcotest.(check string)
         (Printf.sprintf "label for %s" expected)
         expected
         (Worker.outcome_label outcome))
    all_outcomes
;;

let test_outcome_labels_are_distinct () =
  let labels = List.sort_uniq String.compare (List.map pinned_label all_outcomes) in
  Alcotest.(check int)
    "no two outcomes share a label"
    (List.length all_outcomes)
    (List.length labels)
;;

let suites =
  [ ( "flow_outcome_labels"
    , [ test_case
            "every outcome keeps its metric label"
            `Quick
            test_outcome_labels_are_stable
      ; test_case
            "no two outcomes share a label"
            `Quick
            test_outcome_labels_are_distinct
      ] )
  ; ( "run_registry_outcome"
    , [ test_case
            "an observed summary earns Succeeded"
            `Quick
            test_observed_summary_earns_succeeded
      ; test_case
            "a missing summary earns Failed"
            `Quick
            test_missing_summary_earns_failed
      ; test_case
            "a missing summary reports the branch it died on"
            `Quick
            test_missing_summary_reports_the_last_branch
      ; test_case
            "a resolved source ends without a judgment failure"
            `Quick
            test_resolved_source_is_not_a_judgment_failure
      ; test_case
            "source resolution preserves an earlier failure"
            `Quick
            test_source_resolution_preserves_prior_failure
      ] )
  ]
