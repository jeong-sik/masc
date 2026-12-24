(* What the verification summary counts and which counts a summary line may
   carry. Each case asserts what the store hands to a screen. Nothing here
   pins wording or layout. *)

open Masc_tui_protocol
open Masc_tui_store

let request ?state id : Wire_verification.verification_request =
  {
    request_id = id;
    task_id = "task-" ^ id;
    task_title = id;
    submitted_by = "sample-keeper";
    created_at_unix = None;
    completion_contract = [];
    required_artifacts = [];
    submitted_evidence = Wire_verification.Submitted [];
    evidence_projection_error = None;
    review_observation =
      Option.map
        (fun state -> { Wire_verification.state; detail = ""; actor = "verifier" })
        state;
  }

let counts =
  Alcotest.testable
    (fun ppf (c : Work_store.verification_counts) ->
      Format.fprintf ppf
        "{ passed = %d; rejected = %d; pending = %d; without_verdict = %d; \
         superseded = %d }"
        c.passed c.rejected c.pending c.without_verdict c.superseded)
    ( = )

(* The state after each state, in the order the wire type lists them. The
   match is exhaustive, so a state added to the wire type does not compile
   here until it is given a place in the chain; [all_states] walks the chain. *)
let state_after : Wire_verification.review_observation_state -> Wire_verification.review_observation_state option =
  function
  | Review_unobserved -> Some Review_running
  | Review_running -> Some Review_approved
  | Review_approved -> Some Review_rejected
  | Review_rejected -> Some Review_unavailable
  | Review_unavailable -> Some Review_not_reviewed
  | Review_not_reviewed -> Some Review_commit_failed
  | Review_commit_failed -> Some Review_execution_pending
  | Review_execution_pending -> Some Review_execution_repair_required
  | Review_execution_repair_required -> Some Review_failed
  | Review_failed -> Some Review_cancelled
  | Review_cancelled -> Some Review_superseded
  | Review_superseded -> None

let all_states : Wire_verification.review_observation_state list =
  let rec walk state =
    state :: (match state_after state with Some next -> walk next | None -> [])
  in
  walk Wire_verification.Review_unobserved

(* The record with one request in the count its outcome names. Which outcome
   a state has is [Wire_verification.verification_outcome]'s to say, and its own test
   pins that; here the store must put the request in that count and no other. *)
let one_in : Wire_verification.verification_outcome -> Work_store.verification_counts = function
  | Verification_passed -> { Work_store.no_verifications with passed = 1 }
  | Verification_rejected -> { Work_store.no_verifications with rejected = 1 }
  | Verification_pending -> { Work_store.no_verifications with pending = 1 }
  | Verification_without_verdict -> { Work_store.no_verifications with without_verdict = 1 }
  | Verification_superseded -> { Work_store.no_verifications with superseded = 1 }

let test_no_requests_count_nothing () =
  Alcotest.check counts "empty" Work_store.no_verifications
    (Work_store.count_verification_outcomes [])

let test_a_review_that_stopped_is_counted () =
  let requests =
    [
      request ~state:Wire_verification.Review_approved "a";
      request ~state:Wire_verification.Review_rejected "b";
      request "c";
      request ~state:Wire_verification.Review_unavailable "d";
      request ~state:Wire_verification.Review_commit_failed "e";
    ]
  in
  Alcotest.check counts "one count per outcome"
    { Work_store.passed = 1; rejected = 1; pending = 1; without_verdict = 2; superseded = 0 }
    (Work_store.count_verification_outcomes requests)

let test_a_superseded_review_is_not_a_stopped_one () =
  (* Another authority closed the Task and the reviewer's verdict came late:
     nothing waits, so the request must not raise the stopped count. *)
  Alcotest.check counts "superseded"
    { Work_store.no_verifications with superseded = 1 }
    (Work_store.count_verification_outcomes
       [ request ~state:Wire_verification.Review_superseded "late" ])

let test_the_counts_add_up_to_the_requests () =
  let requests =
    request "unobserved"
    :: List.mapi
         (fun index state -> request ~state (string_of_int index))
         all_states
  in
  let c = Work_store.count_verification_outcomes requests in
  Alcotest.(check int)
    "sum" (List.length requests)
    (c.passed + c.rejected + c.pending + c.without_verdict + c.superseded)

let test_each_request_is_in_the_count_its_outcome_names () =
  List.iter
    (fun state ->
      let only = request ~state "only" in
      Alcotest.check counts "state"
        (one_in (Wire_verification.verification_outcome only))
        (Work_store.count_verification_outcomes [ only ]))
    all_states

let forms =
  Alcotest.(
    list
      (testable
         (fun ppf (form : Work_store.verification_summary_form) ->
           Format.pp_print_string ppf
             (match form with
              | Decided_counts -> "Decided_counts"
              | Decided_and_stopped_counts -> "Decided_and_stopped_counts"))
         ( = )))

let test_nothing_counted_draws_no_summary () =
  Alcotest.check forms "empty" []
    (Work_store.verification_summary_forms Work_store.no_verifications);
  (* A superseded review is in no summary, so it does not open one. *)
  Alcotest.check forms "superseded only" []
    (Work_store.verification_summary_forms
       { Work_store.no_verifications with superseded = 2 })

let test_decided_reviews_alone_keep_the_three_count_line () =
  List.iter
    (fun counts ->
      Alcotest.check forms "decided" [ Work_store.Decided_counts ]
        (Work_store.verification_summary_forms counts))
    [
      { Work_store.no_verifications with passed = 1 };
      { Work_store.no_verifications with rejected = 1 };
      { Work_store.no_verifications with pending = 1 };
    ]

let test_a_stopped_review_is_offered_first_with_the_old_line_behind_it () =
  Alcotest.check forms "decided and stopped"
    [ Work_store.Decided_and_stopped_counts; Work_store.Decided_counts ]
    (Work_store.verification_summary_forms
       { Work_store.no_verifications with passed = 3; without_verdict = 1 })

let test_only_stopped_reviews_never_fall_back_to_three_zeroes () =
  Alcotest.check forms "stopped only"
    [ Work_store.Decided_and_stopped_counts ]
    (Work_store.verification_summary_forms
       { Work_store.no_verifications with without_verdict = 3 })

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "verification_counts"
    [
      ( "counts"
      , [
          case "no requests count nothing" test_no_requests_count_nothing;
          case "a review that stopped is counted"
            test_a_review_that_stopped_is_counted;
          case "a superseded review is not a stopped one"
            test_a_superseded_review_is_not_a_stopped_one;
          case "the counts add up to the requests"
            test_the_counts_add_up_to_the_requests;
          case "each request is in the count its outcome names"
            test_each_request_is_in_the_count_its_outcome_names;
        ] );
      ( "summary forms"
      , [
          case "nothing counted draws no summary"
            test_nothing_counted_draws_no_summary;
          case "decided reviews alone keep the three-count line"
            test_decided_reviews_alone_keep_the_three_count_line;
          case "a stopped review is offered first, with the old line behind it"
            test_a_stopped_review_is_offered_first_with_the_old_line_behind_it;
          case "only stopped reviews never fall back to three zeroes"
            test_only_stopped_reviews_never_fall_back_to_three_zeroes;
        ] );
    ]
