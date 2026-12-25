open Alcotest
open Llm_provider
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

let with_bound_targets ?admission_account ?admission_priority_run_limit
      ?(request_path = "/chat/completions") ~base_url ~body_timeout_s f =
  (* The admission registry lives for the whole process and admits one
     allowance per endpoint identity. A loopback port can come back in a
     later case, so each allowance gets its own key. *)
  let key_for name =
    match admission_priority_run_limit with
    | None -> name
    | Some limit -> Printf.sprintf "%s-run-limit-%d" name limit
  in
  let binding key =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~provider_id:"deepseek"
      ~model_id:"deepseek-v4-pro"
      ~base_url
      ~api_key:key
      ~request_path
      ~max_concurrent_requests:1
      ?admission_account
      ?admission_priority_run_limit
      ()
  in
  let target id key : EO.declared_target =
    { target_ref = id
    ; binding = binding key
    ; credential = EO.Credential_resolved (Secret.of_string key)
    ; body_timeout_s = Some body_timeout_s
    ; model_declaration = EO.No_model_declaration
    }
  in

  match
    EO.load_resolver_snapshot
      ~catalog:
        (EO.Embedded_with_targets
           [ target "bound-primary" (key_for "primary-test-key")
           ; target "bound-successor" (key_for "successor-test-key")
           ])
      ()
  with
  | Ok snapshot -> f snapshot (binding (key_for "primary-test-key"))
  | Error _ -> fail "bound exact targets should resolve"
;;

let test_admission_account_belongs_to_the_frozen_exact_target () =
  let fingerprints ?admission_account () =
    with_bound_targets ?admission_account ~base_url:"https://exact-accounts.test"
      ~body_timeout_s:2.0 (fun snapshot _ ->
        EO.catalog_generation_fingerprint (EO.resolver_catalog_generation snapshot),
        EO.catalog_evidence_sha256 (EO.resolver_catalog_evidence snapshot))
  in
  let named name = match Provider_config.Admission_account.of_string name with
    | Ok account -> fingerprints ~admission_account:account ()
    | Error detail -> fail detail
  in
  let initial = named "first-plan" in
  check (pair string string) "the same pool has stable identities" initial (named "first-plan");
  List.iter (fun (generation, evidence) ->
    check bool "the target generation identifies its permit pool" false (String.equal (fst initial) generation);
    check bool "the catalog evidence identifies the declared pool" false (String.equal (snd initial) evidence))
    [ fingerprints (); named "second-plan" ]
;;

let check_bound_exact_waits_for_shared_provider_permit ?admission_account ?holder_key () =
  let (blocked, result, declared_limit), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ?admission_account ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let holder = match holder_key with
      | None -> config
      | Some key -> { config with Provider_config.api_key = Secret.of_string key }
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let started = Atomic.make false in
    let blocked = ref false in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config:holder (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         Eio.Fiber.both
           (fun () ->
              result :=
                Some
                  (execute_with_accepting_test_validator
                     ~net
                     ~clock
                     ~on_measurement_terminal:(fun _ -> Ok ())
                     ~before_measurement_dispatch:(fun _ -> Ok ())
                     ~before_dispatch:(fun _ ->
                       Atomic.set started true;
                       Ok ())
                     ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
                     flow))
           (fun () ->
              Eio.Time.sleep clock 0.03;
              blocked := not (Atomic.get started);
              Eio.Promise.resolve release_resolver ()));
    let result =
      match !result with
      | Some result -> result
      | None -> fail "bound exact result was not collected"
    in
    !blocked, result, config.max_concurrent_requests
  in
  check (option int) "binding retains declared limit" (Some 1) declared_limit;
  check bool "exact callback waited behind shared permit" true blocked;
  check int "exact generation sent once after release" 1 posts;
  match result with
  | Ok _ -> ()
  | Error _ -> fail "bound exact generation should succeed after release"
;;

let test_bound_exact_waits_for_shared_provider_permit () =
  check_bound_exact_waits_for_shared_provider_permit ()
;;

let test_bound_exact_waits_across_key_rotation () =
  match Provider_config.Admission_account.of_string "exact-test-rotation" with
  | Error detail -> fail detail
  | Ok admission_account ->
    check_bound_exact_waits_for_shared_provider_permit ~admission_account
      ~holder_key:"the-previous-key" ()
;;

(* The exact request carries no admission declaration of its own: the flow
   takes the binding's permit around it. A binding that declares a priority
   run limit is admitted the same way and its request is sent. *)
let test_bound_exact_with_a_priority_run_limit_is_sent () =
  let result, posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~admission_priority_run_limit:3 ~base_url ~body_timeout_s:2.0
    @@ fun snapshot _config ->
    execute_ok
      ~net
      ~clock
      (start_flow
         (frozen_candidates
            [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ]))
  in
  check int "exact generation sent once" 1 posts;
  match result with
  | Ok _ -> ()
  | Error error ->
    failf
      "bound exact generation with a run limit should succeed: %s"
      (EO.flow_execution_error_to_string
         ~callback_error_to_string:(fun () -> "callback")
         ~raw_response_to_string:EO.raw_response_sha256_to_string
         error)
;;

(* A flow started as Priority takes the endpoint's freed permit ahead of a
   Standard request that queued before it, on an endpoint that declares a
   priority run limit. The run limit reaches the flow's admission through
   the binding; a flow that dropped it would be refused as a conflicting
   declaration. *)
let exact_flow_grant_order ~admission_class =
  let order, posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~admission_priority_run_limit:3 ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      match
        EO.start_flow
          ~admission_class
          (frozen_candidates
             [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
      with
      | Ok flow -> flow
      | Error (EO.Flow_id_generation_failed detail) ->
        failf "flow identity allocation failed: %s" detail
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let order = ref [] in
    let note label = order := label :: !order in
    (* Steps on the permit queue itself, so the arrival order does not depend
       on how fast the machine runs the fibers. *)
    let await_queued count =
      let deadline = Eio.Time.now clock +. 30.0 in
      let rec loop () =
        match Provider_admission.snapshot_for ~config with
        | Some snapshot when snapshot.queue_length >= count -> ()
        | Some _ | None ->
          if Eio.Time.now clock > deadline
          then failf "%d requests never queued for the permit" count
          else (
            Eio.Time.sleep clock 0.001;
            loop ())
      in
      loop ()
    in
    Eio.Fiber.all
      [ (fun () ->
          Provider_admission.with_admission ~config (fun () ->
            Eio.Promise.resolve occupied_resolver ();
            Eio.Promise.await release))
      ; (fun () ->
          Eio.Promise.await occupied;
          Provider_admission.with_admission ~config (fun () -> note "standard"))
      ; (fun () ->
          Eio.Promise.await occupied;
          await_queued 1;
          match
            execute_with_accepting_test_validator
              ~net
              ~clock
              ~on_measurement_terminal:(fun _ -> Ok ())
              ~before_measurement_dispatch:(fun _ -> Ok ())
              ~before_dispatch:(fun _ ->
                note "flow";
                Ok ())
              ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
              flow
          with
          | Ok _ -> ()
          | Error error ->
            failf
              "bound exact generation should succeed after release: %s"
              (EO.flow_execution_error_to_string
                 ~callback_error_to_string:(fun () -> "callback")
                 ~raw_response_to_string:EO.raw_response_sha256_to_string
                 error))
      ; (fun () ->
          Eio.Promise.await occupied;
          await_queued 2;
          Eio.Promise.resolve release_resolver ())
      ];
    List.rev !order
  in
  check int "exact generation sent once" 1 posts;
  order
;;

let test_priority_exact_flow_takes_the_freed_permit_first () =
  check
    (list string)
    "the priority flow is granted before the earlier standard request"
    [ "flow"; "standard" ]
    (exact_flow_grant_order ~admission_class:Admission_class.Priority)
;;

let test_standard_exact_flow_keeps_arrival_order () =
  check
    (list string)
    "a standard flow waits behind the earlier standard request"
    [ "standard"; "flow" ]
    (exact_flow_grant_order ~admission_class:Admission_class.Standard)
;;

(* A walk does not stand in front of a full slot while a later one has a
   free seat: the primary is passed over and never dispatched. *)
let test_a_full_primary_is_passed_for_a_free_successor () =
  let (result, evidence, dispatched, advance_failures), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary"
           ; flow_candidate_as
               snapshot
               ~id:"bound-successor"
               ~target_ref:"bound-successor"
           ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let dispatched = ref [] in
    let advance_failures = ref [] in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         result :=
           Some
             (execute_with_accepting_test_validator
                ~net
                ~clock
                ~on_measurement_terminal:(fun _ -> Ok ())
                ~before_measurement_dispatch:(fun _ -> Ok ())
                ~before_dispatch:(fun candidate ->
                  dispatched := candidate_id candidate :: !dispatched;
                  Ok ())
                ~before_advance:(fun ~failed ~next:_ ->
                  advance_failures := failed :: !advance_failures;
                  Ok ())
                flow);
         Eio.Promise.resolve release_resolver ());
    let result =
      match !result with
      | Some result -> result
      | None -> fail "pass-over result was not collected"
    in
    result, EO.flow_attempt_evidence flow, List.rev !dispatched, List.rev !advance_failures
  in
  check int "only the successor POST reached a provider" 1 posts;
  check (list string) "before_dispatch ran for the successor only" [ "bound-successor" ] dispatched;
  (match advance_failures with
   | [ EO.Flow_candidate_rejected rejection ] ->
     check
       string
       "passed candidate"
       "bound-primary"
       (EO.candidate_rejection_identity rejection).candidate_id;
     check
       bool
       "passed for full seats"
       true
       (EO.candidate_rejection_disposition rejection = EO.Seats_full)
   | _ -> fail "a full primary must be passed over as a rejection");
  check
    (list string)
    "no attempt was started on the passed primary"
    [ "bound-successor" ]
    (List.map
       (fun (attempt : EO.flow_attempt_snapshot) -> attempt.visit.identity.candidate_id)
       evidence.EO.attempts);
  match result with
  | Ok success ->
    check
      string
      "the successor answered"
      "bound-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the successor should answer while the primary is full"
;;

(* The Board lane's shape of 2026-12-01..07: the walk passed one slot because
   all its seats were held, and the slot it ran on had spent its account's
   quota. Neither says anything about the input, so every binding rests and
   the caller waits for one to free. Before this rule the pass-over counted as
   a refusal of the input and the candidate was quarantined. *)
let test_a_full_seat_then_a_spent_quota_is_every_binding_resting () =
  let (result, advance_failures), posts =
    with_server ~status:(Cohttp.Code.status_of_code 429) ~response:spent_quota_429_body
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary"
           ; flow_candidate_as
               snapshot
               ~id:"bound-successor"
               ~target_ref:"bound-successor"
           ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let advance_failures = ref [] in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         result :=
           Some
             (execute_with_accepting_test_validator
                ~net
                ~clock
                ~on_measurement_terminal:(fun _ -> Ok ())
                ~before_measurement_dispatch:(fun _ -> Ok ())
                ~before_dispatch:(fun _ -> Ok ())
                ~before_advance:(fun ~failed ~next:_ ->
                  advance_failures := failed :: !advance_failures;
                  Ok ())
                flow);
         Eio.Promise.resolve release_resolver ());
    match !result with
    | Some result -> result, List.rev !advance_failures
    | None -> fail "full-seat result was not collected"
  in
  check int "only the successor POST reached a provider" 1 posts;
  (match advance_failures with
   | [ EO.Flow_candidate_rejected rejection ] ->
     check
       bool
       "the primary was passed for full seats"
       true
       (EO.candidate_rejection_disposition rejection = EO.Seats_full)
   | _ -> fail "a full primary must be passed over as a rejection");
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check_hard_quota_cause "the successor's spent quota" failure.cause.cause;
    check
      bool
      "a full seat and a spent quota are every binding at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "a spent quota produced an answer"
  | Error _ -> fail "a full-then-spent walk did not end on its last candidate's refusal"
;;

let held_permits config =
  match Provider_admission.snapshot_for ~config with
  | Some snapshot -> snapshot.Slot_scheduler.active
  | None -> 0
;;

let primary_seat_source snapshot =
  match
    EO.target_seats
      ~admission_class:Admission_class.Standard
      (admitted_target snapshot "bound-primary")
  with
  | Ok source -> source
  | Error _ -> fail "the bound primary should give seats"
;;

(* A caller that chose the slot before the flow holds its seat already: the
   first candidate sends under that seat and takes no second permit, and the
   flow returns the seat when it ends. *)
let test_a_flow_sends_under_the_seat_its_caller_took () =
  let (result, held_while_sending, held_after), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let (), seat = Provider_admission.take_first_seat ((), primary_seat_source snapshot) Seq.empty in
    let held_while_sending = ref None in
    let result =
      EO.execute_flow_once
        ~seat
        ~net
        ~clock
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ ->
          held_while_sending := Some (held_permits config);
          Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        ~validate:accepting_test_validator
        flow
      |> transport_test_result
    in
    result, !held_while_sending, held_permits config
  in
  check int "one POST" 1 posts;
  check (option int) "one permit held while it sends" (Some 1) held_while_sending;
  check int "the flow returned the caller's seat" 0 held_after;
  match result with
  | Ok success ->
    check
      string
      "the primary answered"
      "bound-primary"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the flow should answer under its caller's seat"
;;

(* A seat another endpoint gave never carries the first candidate's request:
   the flow returns it and refuses before any callback or request. *)
let test_a_seat_of_another_endpoint_is_refused_before_any_request () =
  let (refused, callbacks, held_after), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let successor_config =
      { config with api_key = Secret.of_string "successor-test-key" }
    in
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let (), seat =
      Provider_admission.take_first_seat
        ((), Provider_admission.Endpoint_seats successor_config)
        Seq.empty
    in
    let callbacks = ref 0 in
    let counted _ =
      incr callbacks;
      Ok ()
    in
    let refused =
      match
        EO.execute_flow_once
          ~seat
          ~net
          ~clock
          ~before_measurement_dispatch:counted
          ~on_measurement_terminal:counted
          ~before_dispatch:counted
          ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
          ~validate:accepting_test_validator
          flow
      with
      | exception Invalid_argument _ -> true
      | Ok _ | Error _ -> false
    in
    refused, !callbacks, held_permits successor_config
  in
  check bool "the flow refused the seat" true refused;
  check int "no callback ran" 0 callbacks;
  check int "no POST" 0 posts;
  check int "the seat went back to its endpoint" 0 held_after
;;

(* When every slot is full the walk queues on all of them and runs on the
   first seat to free, passing the slots in front of it. *)
let test_a_full_walk_runs_on_the_first_seat_to_free () =
  let (result, dispatched), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let successor_config =
      { config with api_key = Secret.of_string "successor-test-key" }
    in
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary"
           ; flow_candidate_as
               snapshot
               ~id:"bound-successor"
               ~target_ref:"bound-successor"
           ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release_primary, release_primary_resolver = Eio.Promise.create () in
    let release_successor, release_successor_resolver = Eio.Promise.create () in
    let dispatched = ref [] in
    let result = ref None in
    Eio.Fiber.all
      [ (fun () ->
          Provider_admission.with_admission ~config (fun () ->
            Eio.Promise.await release_primary))
      ; (fun () ->
          Provider_admission.with_admission ~config:successor_config (fun () ->
            Eio.Promise.resolve occupied_resolver ();
            Eio.Promise.await release_successor))
      ; (fun () ->
          Eio.Promise.await occupied;
          result :=
            Some
              (execute_with_accepting_test_validator
                 ~net
                 ~clock
                 ~on_measurement_terminal:(fun _ -> Ok ())
                 ~before_measurement_dispatch:(fun _ -> Ok ())
                 ~before_dispatch:(fun candidate ->
                   dispatched := candidate_id candidate :: !dispatched;
                   Ok ())
                 ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
                 flow);
          Eio.Promise.resolve release_primary_resolver ())
      ; (fun () ->
          Eio.Promise.await occupied;
          Eio.Time.sleep clock 0.03;
          check bool "nothing dispatched while both are full" true (!dispatched = []);
          Eio.Promise.resolve release_successor_resolver ())
      ];
    let result =
      match !result with
      | Some result -> result
      | None -> fail "full-walk result was not collected"
    in
    result, List.rev !dispatched
  in
  check int "one POST, on the seat that freed" 1 posts;
  check (list string) "the successor ran" [ "bound-successor" ] dispatched;
  match result with
  | Ok success ->
    check
      string
      "the successor answered"
      "bound-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the walk should answer on the first seat to free"
;;

(* The body deadline does not count the wait for a seat (#52981): a slot
   whose seat frees long after its body deadline still answers. *)
let test_the_body_deadline_counts_from_the_dispatch_not_the_wait () =
  let (result, dispatched), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:0.05
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let dispatched = ref [] in
    let result = ref None in
    Eio.Fiber.all
      [ (fun () ->
          Provider_admission.with_admission ~config (fun () ->
            Eio.Promise.resolve occupied_resolver ();
            Eio.Promise.await release))
      ; (fun () ->
          Eio.Promise.await occupied;
          result :=
            Some
              (execute_with_accepting_test_validator
                 ~net
                 ~clock
                 ~on_measurement_terminal:(fun _ -> Ok ())
                 ~before_measurement_dispatch:(fun _ -> Ok ())
                 ~before_dispatch:(fun candidate ->
                   dispatched := candidate_id candidate :: !dispatched;
                   Ok ())
                 ~before_advance:(fun ~failed:_ ~next:_ ->
                   fail "a lone slot has nothing to advance to")
                 flow))
      ; (fun () ->
          Eio.Promise.await occupied;
          (* Twice the body deadline passes while the seat is held. *)
          Eio.Time.sleep clock 0.1;
          Eio.Promise.resolve release_resolver ())
      ];
    let result =
      match !result with
      | Some result -> result
      | None -> fail "seat-wait result was not collected"
    in
    result, List.rev !dispatched
  in
  check int "the generation was sent once" 1 posts;
  check (list string) "before_dispatch ran after the seat freed" [ "bound-primary" ] dispatched;
  match result with
  | Ok _ -> ()
  | Error _ -> fail "a slot that waited past its body deadline should still answer"
;;

let suites =
  [ ( "permits"
    , [ test_case
            "bound exact waits for shared provider permit"
            `Quick
            test_bound_exact_waits_for_shared_provider_permit
      ; test_case "the frozen exact target includes its admission account" `Quick
            test_admission_account_belongs_to_the_frozen_exact_target
      ; test_case "bound exact waits for the previous account key" `Quick
            test_bound_exact_waits_across_key_rotation
      ; test_case
            "a full primary is passed for a free successor"
            `Quick
            test_a_full_primary_is_passed_for_a_free_successor
      ; test_case
            "a full seat then a spent quota is every binding resting"
            `Quick
            test_a_full_seat_then_a_spent_quota_is_every_binding_resting
      ; test_case
            "a full walk runs on the first seat to free"
            `Quick
            test_a_full_walk_runs_on_the_first_seat_to_free
      ; test_case
            "a flow sends under the seat its caller took"
            `Quick
            test_a_flow_sends_under_the_seat_its_caller_took
      ; test_case
            "a seat of another endpoint is refused before any request"
            `Quick
            test_a_seat_of_another_endpoint_is_refused_before_any_request
      ; test_case
            "the body deadline counts from the dispatch, not the wait"
            `Quick
            test_the_body_deadline_counts_from_the_dispatch_not_the_wait
      ; test_case
            "bound exact with a priority run limit is sent"
            `Quick
            test_bound_exact_with_a_priority_run_limit_is_sent
      ; test_case
            "a priority exact flow takes the freed permit first"
            `Quick
            test_priority_exact_flow_takes_the_freed_permit_first
      ; test_case
            "a standard exact flow keeps arrival order"
            `Quick
            test_standard_exact_flow_keeps_arrival_order
      ] )
  ]
