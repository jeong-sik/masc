open Alcotest
open Llm_provider
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

let candidate_ids identities =
  List.map
    (fun (identity : EO.flow_candidate_identity) -> identity.candidate_id)
    identities
;;

let flow_snapshot_evidence ready = EO.flow_attempt_evidence (start_flow ready)

let flow_snapshot_ids ready =
  flow_snapshot_evidence ready
  |> fun evidence -> candidate_ids evidence.declared_candidate_snapshot
;;

let test_snapshot_defers_admission_and_allocates_nonshared_current_attempts () =
  let (before_a, before_b, result_a, result_b), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let entry id native json = catalog_entry ~id ~base_url ~native ~json () in
    with_catalog
      [ entry "flow-good-a" true true
      ; entry "flow-rejected" false false
      ; entry "flow-good-b" true true
      ]
    @@ fun snapshot ->
    let candidates =
      List.map (flow_candidate snapshot) [ "flow-good-a"; "flow-rejected"; "flow-good-b" ]
    in
    let ready =
      match candidates with
      | first :: rest ->
        (match
           EO.snapshot_flow
             ~first
             ~rest
             ~messages:[ msg "freeze all" ]
             (EO.make_output_requirement ~schema ~minimum_guarantee:EO.Json_syntax)
         with
         | Ok ready -> ready
         | Error _ -> fail "valid flow topology should freeze")
      | [] -> assert false
    in
    let flow_a = start_flow ready in
    let flow_b = start_flow ready in
    let before_a = EO.flow_attempt_evidence flow_a in
    let before_b = EO.flow_attempt_evidence flow_b in
    check
      string
      "flow A handle and evidence share one identity"
      (EO.flow_id_to_string before_a.flow_id)
      (EO.flow_id_to_string (EO.flow_attempt_id flow_a));
    check
      string
      "flow B handle and evidence share one identity"
      (EO.flow_id_to_string before_b.flow_id)
      (EO.flow_id_to_string (EO.flow_attempt_id flow_b));
    before_a, before_b, execute_ok ~net ~clock flow_a, execute_ok ~net ~clock flow_b
  in
  check int "two independent current attempts make two POSTs" 2 posts;
  check
    bool
    "independent flow starts do not share outer identity"
    true
    (not
       (String.equal
          (EO.flow_id_to_string before_a.flow_id)
          (EO.flow_id_to_string before_b.flow_id)));
  List.iter
    (fun evidence ->
       check
         int
         "candidate snapshot is complete"
         3
         (List.length evidence.EO.declared_candidate_snapshot);
       check int "no admission is speculative" 0 (List.length evidence.admissions);
       check int "no attempt is speculative" 0 (List.length evidence.attempts);
       check
         int
         "candidate visit count starts at zero"
         0
         (EO.candidate_visit_count_to_int evidence.candidate_visit_count))
    [ before_a; before_b ];
  match result_a, result_b with
  | Ok success_a, Ok success_b ->
    List.iter
      (fun success ->
         let evidence = EO.flow_success_evidence success in
         check
           int
           "only current candidate is admitted"
           1
           (List.length evidence.EO.admissions);
         check
           int
           "only current candidate gets an attempt"
           1
           (List.length evidence.attempts);
         check
           int
           "candidate visit count advances once"
           1
           (EO.candidate_visit_count_to_int evidence.candidate_visit_count))
      [ success_a; success_b ];
    check
      bool
      "separate flows do not share call identity"
      true
      (not
         (String.equal
            (EO.receipt_call_id (EO.flow_success_candidate success_a).receipt
             |> EO.call_id_to_string)
            (EO.receipt_call_id (EO.flow_success_candidate success_b).receipt
             |> EO.call_id_to_string)));
    List.iter
      (fun success ->
         let candidate = EO.flow_success_candidate success in
         let evidence = EO.flow_success_evidence success in
         check
           string
           "attempt visit remains bound to its outer flow"
           (EO.flow_id_to_string evidence.flow_id)
           (EO.flow_id_to_string candidate.visit.flow_id);
         check
           int
           "current candidate visit ordinal is one"
           1
           (EO.flow_visit_ordinal_to_int candidate.visit.ordinal))
      [ success_a; success_b ]
  | Ok _, Error _ | Error _, Ok _ | Error _, Error _ ->
    fail "independent current candidates did not both succeed"
;;

let test_later_missing_credential_does_not_block_current_success () =
  let (result, advances), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"current-good" ~base_url ~native:true ~json:true ()
      ; catalog_entry
          ~requires_api_key:true
          ~id:"later-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "current-good"; "later-missing" ]))
    in
    result, !advances
  in
  check int "only the current candidate posts" 1 posts;
  check int "unvisited missing credential does not advance" 0 advances;
  match result with
  | Ok success ->
    check
      string
      "current candidate succeeds"
      "current-good"
      (candidate_id (EO.flow_success_candidate success));
    check
      int
      "full candidate snapshot remains frozen"
      2
      (List.length (EO.flow_success_evidence success).declared_candidate_snapshot);
    check
      int
      "only current admission is recorded"
      1
      (List.length (EO.flow_success_evidence success).admissions);
    check
      int
      "only current attempt is allocated"
      1
      (List.length (EO.flow_success_evidence success).attempts);
    check
      int
      "only current candidate is visited"
      1
      (EO.candidate_visit_count_to_int
         (EO.flow_success_evidence success).candidate_visit_count)
  | Error _ -> fail "later missing credential blocked the current candidate"
;;

(* The first candidate sends, returns no output and advances; the successor's
   bind fails before it sends. The error answers for the invocation that ended
   the flow, which sent nothing. The evidence answers for the walk, which did:
   a caller that reports what the walk sent reads the second (#38450). *)
let test_walk_dispatch_counts_a_candidate_that_advanced () =
  let first_response = `OK, missing_output_response in
  let result, posts =
    with_server ~first_response ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"sent-first" ~base_url ~native:false ~json:false ()
      ; catalog_entry ~id:"bind-refused" ~base_url ~native:false ~json:false ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun candidate ->
        if String.equal (candidate_id candidate) "bind-refused"
        then Error "bind-not-durable"
        else Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "sent-first"; "bind-refused" ]))
  in
  check int "only the first candidate sent" 1 posts;
  match result with
  | Error (EO.Flow_before_dispatch_callback_failed { candidate; evidence; _ } as terminal) ->
    check_rendered
      "before dispatch callback"
      ~affixes:
        [ "before_dispatch_callback_failed: slot=bind-refused"; "cause=bind-not-durable" ]
      terminal;
    check string "the flow ended on the successor" "bind-refused" (candidate_id candidate);
    check
      int
      "the candidate that ended the flow sent nothing"
      0
      (EO.receipt_dispatch_count candidate.receipt);
    check
      bool
      "the walk sent from its first candidate"
      true
      (EO.flow_evidence_generation_dispatch evidence = EO.Generation_dispatch_started)
  | Ok _ | Error _ -> fail "a refused successor bind did not end the flow"
;;

let test_missing_current_credential_advances_after_durable_settlement () =
  let (result, transitions, bound, next_visit), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"current-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"next-good" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let bound = ref [] in
    let next_visit = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          bound := candidate_id candidate :: !bound;
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            let identity = EO.candidate_rejection_identity rejection in
            (match EO.candidate_rejection_disposition rejection with
             | EO.Runtime_slot_unavailable -> ()
             | _ -> fail "missing credential lost its neutral slot disposition");
            check
              string
              "rejected current identity"
              "current-missing"
              identity.candidate_id;
            check
              int
              "selection rejection is first visit"
              1
              (EO.flow_visit_ordinal_to_int
                 (EO.candidate_rejection_visit rejection).ordinal);
            check
              string
              "rejection and successor share one outer flow"
              (EO.flow_id_to_string (EO.candidate_rejection_visit rejection).flow_id)
              (EO.flow_id_to_string next.flow_id);
            check
              int
              "successor visit is second"
              2
              (EO.flow_visit_ordinal_to_int next.ordinal);
            next_visit := Some next;
            transitions
            := (identity.candidate_id, next.identity.candidate_id) :: !transitions;
            Ok ()
          | EO.Flow_candidate_execution_failed _ ->
            fail "missing credential became an execution failure")
        (start_flow (frozen_flow snapshot [ "current-missing"; "next-good" ]))
    in
    result, List.rev !transitions, List.rev !bound, !next_visit
  in
  check int "only resolved successor posts" 1 posts;
  check
    (list (pair string string))
    "selection rejection advances to predetermined successor"
    [ "current-missing", "next-good" ]
    transitions;
  check (list string) "only successor reaches before_dispatch" [ "next-good" ] bound;
  match result with
  | Ok success ->
    check
      string
      "resolved successor succeeds"
      "next-good"
      (candidate_id (EO.flow_success_candidate success));
    check
      int
      "both candidate outcomes remain ordered"
      2
      (List.length (EO.flow_success_evidence success).admissions);
    check
      int
      "only successor gets an attempt"
      1
      (List.length (EO.flow_success_evidence success).attempts);
    (match next_visit with
     | Some next ->
       check
         string
         "settled successor visit becomes the successful attempt visit"
         (EO.flow_id_to_string next.flow_id)
         (EO.flow_id_to_string (EO.flow_success_candidate success).visit.flow_id);
       check
         int
         "settled successor ordinal is retained by the attempt"
         (EO.flow_visit_ordinal_to_int next.ordinal)
         (EO.flow_visit_ordinal_to_int (EO.flow_success_candidate success).visit.ordinal);
       check
         string
         "settled successor identity is retained by the attempt"
         next.identity.candidate_id
         (EO.flow_success_candidate success).visit.identity.candidate_id
     | None -> fail "successful successor had no settled visit");
    check
      int
      "both candidates are visited"
      2
      (EO.candidate_visit_count_to_int
         (EO.flow_success_evidence success).candidate_visit_count)
  | Error _ -> fail "durably settled selection rejection did not reach successor"
;;

let test_read_failed_current_credential_advances_to_good_successor () =
  let (result, advances), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"read-failed-current"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"read-failed-successor" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next ->
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            (match EO.candidate_rejection_disposition rejection with
             | EO.Runtime_slot_unavailable -> ()
             | _ -> fail "read-failed credential lost its neutral slot disposition");
            advances
            := ( (EO.candidate_rejection_identity rejection).candidate_id
               , next.identity.candidate_id )
               :: !advances;
            Ok ()
          | EO.Flow_candidate_execution_failed _ ->
            fail "read-failed credential became an execution attempt")
        (start_flow
           (frozen_flow snapshot [ "read-failed-current"; "read-failed-successor" ]))
    in
    result, List.rev !advances
  in
  check int "only the read-failed successor posts" 1 posts;
  check
    (list (pair string string))
    "read-failed credential advances in frozen order"
    [ "read-failed-current", "read-failed-successor" ]
    advances;
  match result with
  | Ok success ->
    check
      string
      "read-failed successor succeeds"
      "read-failed-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "read-failed current candidate blocked its good successor"
;;

let test_credential_rejections_are_ordered_zero_dispatch_terminal () =
  let (result, transitions, evidence), posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"credential-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~requires_api_key:true
          ~id:"credential-invalid"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~requires_api_key:true
          ~id:"credential-read-failed"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "credential-missing"; "credential-invalid"; "credential-read-failed" ])
    in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          failf "credential rejection %s reached before_dispatch" (candidate_id candidate))
        ~before_advance:(fun ~failed ~next ->
          transitions
          := (flow_failure_id failed, next.identity.candidate_id) :: !transitions;
          Ok ())
        flow
    in
    result, List.rev !transitions, EO.flow_attempt_evidence flow
  in
  check int "credential rejections perform zero completion POSTs" 0 posts;
  check
    (list (pair string string))
    "credential rejection transitions remain ordered"
    [ "credential-missing", "credential-invalid"
    ; "credential-invalid", "credential-read-failed"
    ]
    transitions;
  check
    int
    "credential rejections fabricate no attempts"
    0
    (List.length evidence.attempts);
  check int "all credential outcomes remain ordered" 3 (List.length evidence.admissions);
  let check_rejection ~id ~visit ~reason_prefix rejection =
    check
      string
      "credential rejection identity"
      id
      (EO.candidate_rejection_identity rejection).candidate_id;
    check
      int
      "credential rejection visit is exact"
      visit
      (EO.flow_visit_ordinal_to_int (EO.candidate_rejection_visit rejection).ordinal);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Runtime_slot_unavailable -> ()
     | _ -> fail "credential rejection leaked a non-neutral disposition");
    let reason = EO.candidate_rejection_reason rejection in
    check
      bool
      "credential rejection reason keeps the typed credential kind"
      true
      (String.starts_with
         ~prefix:(reason_prefix ^ "(")
         reason);
    check bool "rejection reason has no newline" false (String.contains reason '\n');
    check
      bool
      "rejection reason has no carriage return"
      false
      (String.contains reason '\r')
  in
  (match evidence.admissions with
   | [ EO.Candidate_rejected missing
     ; EO.Candidate_rejected invalid
     ; EO.Candidate_rejected read_failed
     ] ->
     check_rejection
       ~id:"credential-missing" ~visit:1 ~reason_prefix:"missing_declared_target_credential" missing;
     check_rejection
       ~id:"credential-invalid" ~visit:2 ~reason_prefix:"missing_declared_target_credential" invalid;
     check_rejection
       ~id:"credential-read-failed"
       ~visit:3
       ~reason_prefix:"missing_declared_target_credential"
       read_failed;
     check
       string
       "declared-key credential reason contains identity, never the credential value"
       "missing_declared_target_credential(target_ref=\"credential-invalid\" \
        provider_id=\"credential-invalid\")"
       (EO.candidate_rejection_reason invalid)
   | _ -> fail "credential evidence did not retain three typed rejections");
  match result with
  | Error
      (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence })
    ->
    check
      bool
      "candidate exhaustion starts no outward dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    check
      string
      "last rejected candidate is terminal"
      "credential-read-failed"
      (EO.candidate_rejection_identity rejection).candidate_id;
    check int "terminal retains zero attempts" 0 (List.length terminal_evidence.attempts);
    check
      int
      "terminal candidate visit count is exact"
      3
      (EO.candidate_visit_count_to_int terminal_evidence.candidate_visit_count)
  | Ok _ | Error _ -> fail "credential exhaustion lost its typed terminal rejection"
;;

let test_request_body_projection_is_exact_and_credential_free () =
  let id = "body-projection" in
  let base_url = "https://projection.invalid" in
  let requires_api_key = true in
  let requirement =
    EO.make_output_requirement ~schema ~minimum_guarantee:EO.Provider_schema
  in
  let messages = [ msg "measure the exact provider request body" ] in
  let project () =
    with_catalog
      [ catalog_entry ~requires_api_key ~id ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let target = admitted_target snapshot id in
    let projection =
      match EO.project_request_body ~target ~messages requirement with
      | Ok projection -> projection
      | Error _ -> fail "credential-free body projection was rejected"
    in
    (match EO.resolve_target target with
     | Error _ -> ()
     | Ok _ -> fail "fixture did not retain its missing credential");
    projection
  in
  let projection = project () in
  check bool "body projection is finite" true (projection.actual_bytes > 0);
  check int "the projection is the same bytes on every read" projection.actual_bytes (project ()).actual_bytes
;;

(* A binding whose endpoint cannot be sent (port 0 passes the catalog's
   scheme and host check) is refused when its plan is frozen, not when its
   turn to dispatch comes: the walk hands the input on without allocating an
   attempt or calling [before_dispatch] for it. *)
let test_unsendable_endpoint_is_refused_before_an_attempt () =
  let (result, advances, evidence), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~id:"port-zero"
          ~base_url:"http://127.0.0.1:0"
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"port-zero-successor" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "port-zero"; "port-zero-successor" ]) in
    let advances = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          check
            string
            "only the successor reaches dispatch"
            "port-zero-successor"
            (candidate_id candidate);
          Ok ())
        ~before_advance:(fun ~failed ~next:_ ->
          (match failed with
           | EO.Flow_candidate_rejected rejection ->
             advances := EO.candidate_rejection_disposition rejection :: !advances
           | EO.Flow_candidate_execution_failed _ ->
             fail "an unsendable endpoint reached execution");
          Ok ())
        flow
    in
    result, List.rev !advances, EO.flow_attempt_evidence flow
  in
  check int "only the successor posts" 1 posts;
  check
    bool
    "the endpoint is refused as a request preparation failure"
    true
    (advances = [ EO.Request_preparation_failed ]);
  check int "only the successor owns an attempt" 1 (List.length evidence.attempts);
  match result with
  | Ok success ->
    check
      string
      "the successor answers"
      "port-zero-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the walk did not reach the successor"
;;

let test_all_candidate_rejections_return_typed_zero_dispatch_terminal () =
  let (result, transitions, evidence), posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~serving_constraint:true
          ~id:"rejected-a"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~serving_constraint:true
          ~id:"rejected-b"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let flow = start_flow (frozen_flow snapshot [ "rejected-a"; "rejected-b" ]) in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          failf "rejected candidate %s reached before_dispatch" (candidate_id candidate))
        ~before_advance:(fun ~failed ~next ->
          transitions
          := (flow_failure_id failed, next.identity.candidate_id) :: !transitions;
          Ok ())
        flow
    in
    result, List.rev !transitions, EO.flow_attempt_evidence flow
  in
  check int "all-rejected flow performs zero completion POSTs" 0 posts;
  check
    (list (pair string string))
    "all-rejected flow settles the ordered transition"
    [ "rejected-a", "rejected-b" ]
    transitions;
  check int "all-rejected flow fabricates no attempts" 0 (List.length evidence.attempts);
  check int "all rejection evidence remains ordered" 2 (List.length evidence.admissions);
  (match evidence.admissions with
   | [ EO.Candidate_rejected first; EO.Candidate_rejected second ] ->
     check
       string
       "first retained rejection"
       "rejected-a"
       (EO.candidate_rejection_identity first).candidate_id;
     check
       int
       "first retained candidate count"
       1
       (EO.flow_visit_ordinal_to_int (EO.candidate_rejection_visit first).ordinal);
     check
       string
       "second retained rejection"
       "rejected-b"
       (EO.candidate_rejection_identity second).candidate_id;
     check
       int
       "second retained candidate count"
       2
       (EO.flow_visit_ordinal_to_int (EO.candidate_rejection_visit second).ordinal);
     List.iter
       (fun rejection ->
          check
            bool
            "retained rejection has no measurement wire"
            true
            (EO.candidate_rejection_measurement_dispatch_fact rejection
             = EO.No_measurement_dispatch))
       [ first; second ]
   | _ -> fail "flow evidence did not retain typed admission receipts");
  match result with
  | Error (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence }) ->
    check
      string
      "terminal rejected candidate"
      "rejected-b"
      (EO.candidate_rejection_identity rejection).candidate_id;
    (match EO.candidate_rejection_disposition rejection with
     | EO.Input_capacity _ -> ()
     | _ -> fail "terminal admission receipt lost its neutral capacity disposition");
    check int "terminal retains zero attempts" 0 (List.length terminal_evidence.attempts);
    check
      int
      "terminal candidate count is exact"
      2
      (EO.candidate_visit_count_to_int terminal_evidence.candidate_visit_count)
  | Ok _ | Error _ -> fail "all-rejected flow lost its typed terminal admission failure"
;;

(* The flow walk never republishes an earlier candidate, so the in-place
   replacement of a value that is not at the head is only reachable here. *)
let test_progress_lists_keep_first_seen_order () =
  let progress = Exact_output_flow.create_progress () in
  let same (id, _) (other, _) = String.equal id other in
  List.iter (Exact_output_flow.publish_attempt progress ~same) [ "a", 1; "b", 1; "a", 2 ];
  List.iter
    (Exact_output_flow.publish_measurement progress ~same)
    [ "a", 1; "b", 1; "b", 2 ];
  let { Exact_output_flow.attempts; measurements; _ } =
    Exact_output_flow.progress_snapshot progress
  in
  check
    (list (pair string int))
    "attempts keep first-seen order and a republished one replaces in place"
    [ "a", 2; "b", 1 ]
    attempts;
  check
    (list (pair string int))
    "measurements keep first-seen order and a republished one replaces in place"
    [ "a", 1; "b", 2 ]
    measurements
;;

let test_snapshot_preserves_caller_declared_order () =
  with_catalog
    [ catalog_entry
        ~id:"catalog-a"
        ~base_url:"http://127.0.0.1:1"
        ~native:true
        ~json:true
        ()
    ; catalog_entry
        ~id:"catalog-b"
        ~base_url:"http://127.0.0.1:2"
        ~native:true
        ~json:true
        ()
    ]
  @@ fun snapshot ->
  let ready = frozen_flow snapshot [ "catalog-b"; "catalog-a" ] in
  check
    (list string)
    "snapshot preserves caller order"
    [ "catalog-b"; "catalog-a" ]
    (flow_snapshot_ids ready)
;;

let test_semantic_rejection_advances_to_declared_successor () =
  let (result, validated_ids, advances), posts =
    with_server ~first_response:(`OK, openai_response ~input:17 ~output:4 {|{"name":"rejected"}|})
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"semantic-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"semantic-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let validated_ids = ref [] in
    let advances = ref 0 in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        ~validate:(fun success ->
          let id = candidate_id (EO.flow_success_candidate success) in
          validated_ids := id :: !validated_ids;
          if String.equal id "semantic-a"
          then EO.Reject_and_advance ("domain-invalid:" ^ id)
          else EO.Accept id)
        (start_flow (frozen_flow snapshot [ "semantic-a"; "semantic-b" ]))
    in
    result, List.rev !validated_ids, !advances
  in
  check int "one POST per visited candidate" 2 posts;
  check
    (list string)
    "validator follows declared order"
    [ "semantic-a"; "semantic-b" ]
    validated_ids;
  check int "semantic rejection bypasses before_advance" 0 advances;
  match result with
  | Ok success ->
    check string "accepted successor" "semantic-b" success.accepted;
    let evidence = EO.flow_success_evidence success.transport_success in
    check (list (pair string (option (pair int int)))) "usage for each actual generation"
      ["semantic-a", Some (17, 4); "semantic-b", Some (1, 1)]
      (List.map (fun (attempt : EO.flow_attempt_snapshot) ->
         attempt.visit.identity.candidate_id,
         Option.map (fun (u : Types.api_usage) -> u.input_tokens, u.output_tokens)
           (EO.generation_receipt_snapshot_usage attempt.receipt)) evidence.attempts);
    check
      string
      "transport success belongs to successor"
      "semantic-b"
      (candidate_id (EO.flow_success_candidate success.transport_success));
    check
      int
      "semantic rejection emits no transport advance receipt"
      0
      (List.length (EO.flow_success_evidence success.transport_success).advances);
    check
      (list string)
      "prior opaque rejection is preserved"
      [ "semantic-a" ]
      (List.map semantic_rejection_candidate_id success.prior_rejections)
  | Error _ -> fail "declared semantic successor did not succeed"
;;

let test_all_semantic_rejections_return_nonempty_ordered_exhaustion () =
  let (result, advances), posts =
    with_server ~response:(openai_response {|{"name":"rejected"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"reject-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"reject-b" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"reject-c" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        ~validate:(fun success ->
          let id = candidate_id (EO.flow_success_candidate success) in
          EO.Reject_and_advance ("rejected:" ^ id))
        (start_flow (frozen_flow snapshot [ "reject-a"; "reject-b"; "reject-c" ]))
    in
    result, !advances
  in
  check int "each exhausted candidate posts once" 3 posts;
  check int "semantic exhaustion bypasses before_advance" 0 advances;
  match result with
  | Error (EO.Flow_semantic_candidates_exhausted { rejections; evidence }) ->
    let ordered = rejections.first :: rejections.rest in
    check
      (list string)
      "nonempty rejection trace preserves declared order"
      [ "reject-a"; "reject-b"; "reject-c" ]
      (List.map semantic_rejection_candidate_id ordered);
    List.iter
      (fun (rejection : _ EO.semantic_rejection_receipt) ->
         check
           int
           "semantic candidate dispatch count"
           1
           (EO.receipt_dispatch_count
              (EO.flow_success_candidate rejection.transport_success).receipt))
      ordered;
    check int "terminal evidence retains every attempt" 3 (List.length evidence.attempts)
  | Ok _ | Error _ -> fail "semantic exhaustion lost its typed nonempty trace"
;;

let test_missing_deadline_rejects_every_candidate_before_dispatch ~connect_timeout_s () =
  (* No body budget is declared. The connect budget, when present, ends at the
     response headers, so the body would be read with no deadline; admission
     must reject the plan before any request leaves, for every candidate. *)
  let result, posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~connect_timeout_s
          ~body_timeout_s:None
          ~id:"no-deadline-a"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~connect_timeout_s
          ~body_timeout_s:None
          ~id:"no-deadline-b"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    execute_with_validator
      ~clock
      ~net
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      ~validate:(fun _ -> EO.Accept {|{"name":"unused"}|})
      (start_flow (frozen_flow snapshot [ "no-deadline-a"; "no-deadline-b" ]))
  in
  check int "missing-deadline candidates never reach the provider" 0 posts;
  match result with
  | Error
      (EO.Flow_execution_terminal
         { cause = EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence }
         ; _
         }) ->
    check
      bool
      "missing-deadline rejection starts no outward dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Runtime_contract_rejected -> ()
     | _ -> fail "missing-deadline rejection lost its typed disposition");
    check
      string
      "exhaustion names the last deadline-less candidate"
      "no-deadline-b"
      (EO.candidate_rejection_identity rejection).candidate_id
  | Ok _ | Error _ -> fail "deadline-less plan was not rejected pre-dispatch"
;;

let test_admission_and_semantic_rejections_share_one_declared_walk () =
  let (result, transitions, validated_ids), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"mixed-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"mixed-semantic" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"mixed-accepted" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let validated_ids = ref [] in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed ~next ->
          transitions
          := (flow_failure_id failed, next.identity.candidate_id) :: !transitions;
          Ok ())
        ~validate:(fun success ->
          let id = candidate_id (EO.flow_success_candidate success) in
          validated_ids := id :: !validated_ids;
          if String.equal id "mixed-semantic"
          then EO.Reject_and_advance id
          else EO.Accept id)
        (start_flow
           (frozen_flow snapshot [ "mixed-missing"; "mixed-semantic"; "mixed-accepted" ]))
    in
    result, List.rev !transitions, List.rev !validated_ids
  in
  check int "only transport-admitted candidates post" 2 posts;
  check
    (list (pair string string))
    "admission rejection advances only to predetermined successor"
    [ "mixed-missing", "mixed-semantic" ]
    transitions;
  check
    (list string)
    "semantic validation retains declared suffix order"
    [ "mixed-semantic"; "mixed-accepted" ]
    validated_ids;
  match result with
  | Ok success ->
    check string "mixed walk accepted final candidate" "mixed-accepted" success.accepted;
    check
      (list string)
      "mixed walk preserves semantic evidence only"
      [ "mixed-semantic" ]
      (List.map semantic_rejection_candidate_id success.prior_rejections)
  | Error _ -> fail "mixed declared walk did not accept its final candidate"
;;

let test_prior_semantic_rejection_survives_later_transport_terminal () =
  let first_response = `OK, openai_response {|{"name":"first"}|} in
  let (result, advances), posts =
    with_server
      ~first_response
      ~status:`Bad_request
      ~response:{|{"error":"generic invalid request"}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"prior-semantic" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"later-terminal" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        ~validate:(fun success ->
          EO.Reject_and_advance (candidate_id (EO.flow_success_candidate success)))
        (start_flow (frozen_flow snapshot [ "prior-semantic"; "later-terminal" ]))
    in
    result, !advances
  in
  check int "semantic then transport terminal posts once each" 2 posts;
  check int "neither terminal path requests before_advance" 0 advances;
  match result with
  | Error
      (EO.Flow_execution_terminal
         { cause = EO.Flow_exact_execution_failed { candidate; evidence; _ }
         ; prior_rejections
         }) ->
    check string "later terminal candidate" "later-terminal" (candidate_id candidate);
    check
      (list string)
      "earlier opaque rejection survives"
      [ "prior-semantic" ]
      (List.map semantic_rejection_candidate_id prior_rejections);
    check int "terminal evidence retains both attempts" 2 (List.length evidence.attempts)
  | Ok _ | Error _ -> fail "later transport terminal lost prior semantic evidence"
;;

let suites =
  [ ( "candidates"
    , [ test_case
            "snapshot defers admission and current attempts do not share"
            `Quick
            test_snapshot_defers_admission_and_allocates_nonshared_current_attempts
      ; test_case
            "later missing credential does not block current success"
            `Quick
            test_later_missing_credential_does_not_block_current_success
      ; test_case
            "walk dispatch counts a candidate that advanced"
            `Quick
            test_walk_dispatch_counts_a_candidate_that_advanced
      ; test_case
            "missing current credential advances after durable settlement"
            `Quick
            test_missing_current_credential_advances_after_durable_settlement
      ; test_case
            "read-failed current credential advances to good successor"
            `Quick
            test_read_failed_current_credential_advances_to_good_successor
      ; test_case
            "credential rejections remain ordered zero-dispatch terminal"
            `Quick
            test_credential_rejections_are_ordered_zero_dispatch_terminal
      ; test_case
            "request body projection is exact and credential-free"
            `Quick
            test_request_body_projection_is_exact_and_credential_free
      ; test_case
            "all candidate rejections return zero-dispatch terminal"
            `Quick
            test_all_candidate_rejections_return_typed_zero_dispatch_terminal
      ; test_case
            "an unsendable endpoint is refused before an attempt"
            `Quick
            test_unsendable_endpoint_is_refused_before_an_attempt
      ; test_case
            "progress lists keep first seen order"
            `Quick
            test_progress_lists_keep_first_seen_order
      ; test_case
            "snapshot preserves caller declared order"
            `Quick
            test_snapshot_preserves_caller_declared_order
      ; test_case
            "semantic rejection advances to declared successor"
            `Quick
            test_semantic_rejection_advances_to_declared_successor
      ; test_case
            "all semantic rejections return typed nonempty exhaustion"
            `Quick
            test_all_semantic_rejections_return_nonempty_ordered_exhaustion
      ; test_case
            "missing deadline rejects every candidate before dispatch"
            `Quick
            (test_missing_deadline_rejects_every_candidate_before_dispatch
               ~connect_timeout_s:None)
      ; test_case
            "connect-only deadline rejects every candidate before dispatch"
            `Quick
            (test_missing_deadline_rejects_every_candidate_before_dispatch
               ~connect_timeout_s:(Some 30.0))
      ; test_case
            "admission and semantic rejections share one declared walk"
            `Quick
            test_admission_and_semantic_rejections_share_one_declared_walk
      ; test_case
            "prior semantic rejection survives later transport terminal"
            `Quick
            test_prior_semantic_rejection_survives_later_transport_terminal
      ] )
  ]
