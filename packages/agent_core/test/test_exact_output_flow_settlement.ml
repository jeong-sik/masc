open Alcotest
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

exception Advance_committed_before_successor

exception Rejection_advance_committed_before_successor

let test_exception_after_durable_rejection_stops_before_successor () =
  let durable_path = Filename.temp_file "agent_core-rejection-advance-" ".json" in
  Fun.protect
    ~finally:(fun () -> Sys.remove durable_path)
    (fun () ->
       let (raised, replay, evidence, observed), posts =
         with_server ~response:(openai_response {|{"name":"must-not-dispatch"}|})
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         with_catalog
           [ catalog_entry
               ~requires_api_key:true
               ~id:"rejection-committed"
               ~base_url
               ~native:true
               ~json:true
               ()
           ; catalog_entry
               ~id:"rejection-withheld-successor"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow
             (frozen_flow
                snapshot
                [ "rejection-committed"; "rejection-withheld-successor" ])
         in
         let observed = ref None in
         let raised =
           try
             ignore
               (execute_with_accepting_test_validator
                  ~net
                  ~clock
                  ~on_measurement_terminal:(fun _ -> Ok ())
                  ~before_measurement_dispatch:(fun _ -> Ok ())
                  ~before_dispatch:(fun candidate ->
                    failf
                      "zero-dispatch rejection unexpectedly prepared %s"
                      (candidate_id candidate))
                  ~before_advance:(fun ~failed ~next ->
                    match failed with
                    | EO.Flow_candidate_rejected rejection ->
                      let failed_visit = EO.candidate_rejection_visit rejection in
                      let payload =
                        `Assoc
                          [ "flow_id", `String (EO.flow_id_to_string failed_visit.flow_id)
                          ; ( "failed_ordinal"
                            , `Int (EO.flow_visit_ordinal_to_int failed_visit.ordinal) )
                          ; ( "next_ordinal"
                            , `Int (EO.flow_visit_ordinal_to_int next.ordinal) )
                          ; ( "failed_candidate_id"
                            , `String failed_visit.identity.candidate_id )
                          ; "next_candidate_id", `String next.identity.candidate_id
                          ]
                      in
                      Out_channel.with_open_bin durable_path (fun channel ->
                        output_string channel (Yojson.Safe.to_string payload);
                        flush channel;
                        Unix.fsync (Unix.descr_of_out_channel channel));
                      observed := Some (failed_visit, next);
                      raise Rejection_advance_committed_before_successor
                    | EO.Flow_candidate_execution_failed _ ->
                      fail "credential rejection allocated an execution attempt")
                  flow
                : (EO.flow_success, unit EO.flow_execution_error) result);
             false
           with
           | Rejection_advance_committed_before_successor -> true
         in
         raised, execute_ok ~net ~clock flow, EO.flow_attempt_evidence flow, !observed
       in
       check bool "exception escaped after durable rejection settlement" true raised;
       check int "rejection and withheld successor dispatch nothing" 0 posts;
       check int "only rejected admission is recorded" 1 (List.length evidence.admissions);
       check int "rejection fabricates no attempt" 0 (List.length evidence.attempts);
       check
         int
         "only rejected candidate is visited"
         1
         (EO.candidate_visit_count_to_int evidence.candidate_visit_count);
       (match replay with
        | Error (EO.Flow_attempt_already_started _) -> ()
        | Ok _ | Error _ -> fail "rejection callback exception left flow replayable");
       (match observed with
        | Some (failed_visit, next) ->
          check
            string
            "rejection and withheld successor share a flow"
            (EO.flow_id_to_string failed_visit.flow_id)
            (EO.flow_id_to_string next.flow_id);
          check
            int
            "rejected visit ordinal"
            1
            (EO.flow_visit_ordinal_to_int failed_visit.ordinal);
          check int "withheld visit ordinal" 2 (EO.flow_visit_ordinal_to_int next.ordinal)
        | None -> fail "durable rejection visit was not observed");
       check
         bool
         "durable visit settlement was written"
         true
         (In_channel.with_open_bin durable_path In_channel.input_all <> ""))
;;

let test_predispatch_transport_failure_advances_after_durable_callback () =
  let (result, bound, advanced, events), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry ~id:"flow-dead" ~base_url:dead_url ~native:true ~json:true ()
      ; catalog_entry ~id:"flow-live" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "flow-dead"; "flow-live" ]) in
    let bound = ref [] in
    let advanced = ref [] in
    let events = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          events := ("bind:" ^ candidate_id candidate) :: !events;
          bound := candidate_id candidate :: !bound;
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          let failed_candidate, failure = flow_execution_failure failed in
          check
            bool
            "advance failure is pre-dispatch"
            true
            (EO.receipt_phase failure.EO.receipt = EO.Before_dispatch);
          check
            int
            "advance failure has zero dispatch"
            0
            (EO.receipt_dispatch_count failure.receipt);
          events
          := Printf.sprintf
               "advance:%s->%s"
               (candidate_id failed_candidate)
               next.identity.candidate_id
             :: !events;
          advanced
          := (candidate_id failed_candidate, next.identity.candidate_id) :: !advanced;
          Ok ())
        flow
    in
    result, List.rev !bound, List.rev !advanced, List.rev !events
  in
  check int "only live successor posts" 1 posts;
  check (list string) "bind order" [ "flow-dead"; "flow-live" ] bound;
  check
    (list (pair string string))
    "predetermined successor"
    [ "flow-dead", "flow-live" ]
    advanced;
  check
    (list string)
    "durable advance precedes successor bind"
    [ "bind:flow-dead"; "advance:flow-dead->flow-live"; "bind:flow-live" ]
    events;
  match result with
  | Ok success ->
    check
      string
      "successor succeeds"
      "flow-live"
      (candidate_id (EO.flow_success_candidate success));
    let failed = attempt_for (EO.flow_success_evidence success) "flow-dead" in
    check
      bool
      "failed receipt remains before dispatch"
      true
      (EO.generation_receipt_snapshot_phase failed.receipt = EO.Before_dispatch);
    check
      int
      "failed receipt remains zero dispatch"
      0
      (EO.generation_receipt_snapshot_dispatch_count failed.receipt)
  | Error _ -> fail "eligible pre-dispatch failure did not advance"
;;

let test_exception_after_durable_advance_stops_before_successor () =
  let durable_path = Filename.temp_file "agent_core-exact-flow-advance-" ".json" in
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove durable_path with
      | Sys_error _ -> ())
    (fun () ->
       let persist_advance json =
         let channel = open_out_bin durable_path in
         Fun.protect
           ~finally:(fun () -> close_out_noerr channel)
           (fun () ->
              output_string channel (Yojson.Safe.to_string json);
              flush channel;
              Unix.fsync (Unix.descr_of_out_channel channel))
       in
       let (raised, replay, evidence, bound, committed), posts =
         with_server ~response:(openai_response {|{"name":"unused"}|})
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
         with_catalog
           [ catalog_entry
               ~id:"advance-committed-dead"
               ~base_url:dead_url
               ~native:true
               ~json:true
               ()
           ; catalog_entry
               ~id:"advance-withheld-live"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow
             (frozen_flow snapshot [ "advance-committed-dead"; "advance-withheld-live" ])
         in
         let bound = ref [] in
         let raised =
           try
             ignore
               (execute_with_accepting_test_validator
                  ~net
                  ~clock
                  ~on_measurement_terminal:(fun _ -> Ok ())
                  ~before_measurement_dispatch:(fun _ -> Ok ())
                  ~before_dispatch:(fun candidate ->
                    bound := candidate_id candidate :: !bound;
                    Ok ())
                  ~before_advance:(fun ~failed ~next ->
                    let failed, failure = flow_execution_failure failed in
                    (match failure.EO.cause with
                     | EO.Completion_failed _ -> ()
                     | _ ->
                       fail
                         "advance callback did not receive the typed completion failure");
                    check
                      bool
                      "committed failure is before dispatch"
                      true
                      (EO.receipt_phase failure.receipt = EO.Before_dispatch);
                    check
                      int
                      "committed failure has zero dispatch"
                      0
                      (EO.receipt_dispatch_count failure.receipt);
                    persist_advance
                      (`Assoc
                          [ "failed_candidate_id", `String (candidate_id failed)
                          ; "next_candidate_id", `String next.identity.candidate_id
                          ; ( "failed_call_id"
                            , `String
                                (EO.receipt_call_id failed.receipt |> EO.call_id_to_string)
                            )
                          ; ( "failed_plan_fingerprint"
                            , `String (EO.receipt_plan_fingerprint failed.receipt) )
                          ; "failure_cause", `String "completion_failed"
                          ; "failure_phase", `String "before_dispatch"
                          ; "failure_dispatch_count", `Int 0
                          ]);
                    raise Advance_committed_before_successor)
                  flow
                : (EO.flow_success, unit EO.flow_execution_error) result);
             false
           with
           | Advance_committed_before_successor -> true
         in
         let replay = execute_ok ~net ~clock flow in
         let evidence = EO.flow_attempt_evidence flow in
         let committed =
           In_channel.with_open_bin durable_path In_channel.input_all
           |> Yojson.Safe.from_string
         in
         raised, replay, evidence, List.rev !bound, committed
       in
       check bool "exception escaped after durable advance" true raised;
       check int "successor POST count remains zero" 0 posts;
       check
         (list string)
         "successor before_dispatch never runs"
         [ "advance-committed-dead" ]
         bound;
       (match replay with
        | Error (EO.Flow_attempt_already_started replay_evidence) ->
          check
            int
            "replay evidence keeps successor unprepared"
            1
            (List.length replay_evidence.attempts)
        | Ok _ | Error _ -> fail "flow was replayable after committed advance exception");
       let failed = attempt_for evidence "advance-committed-dead" in
       check
         bool
         "failed attempt evidence remains before dispatch"
         true
         (EO.generation_receipt_snapshot_phase failed.receipt = EO.Before_dispatch);
       check
         int
         "failed attempt evidence remains zero dispatch"
         0
         (EO.generation_receipt_snapshot_dispatch_count failed.receipt);
       check int "successor has no speculative attempt" 1 (List.length evidence.attempts);
       check
         int
         "only the failed candidate was attempted"
         1
         (EO.candidate_visit_count_to_int evidence.candidate_visit_count);
       let open Yojson.Safe.Util in
       let committed_string field = committed |> member field |> to_string in
       let committed_int field = committed |> member field |> to_int in
       check
         string
         "committed failed candidate joins retained evidence"
         (* [failed] is a flow_attempt_snapshot from [attempt_for], not the
            flow_attempt_receipt [candidate_id] reads. The path is inlined here the
            same way attempt_for itself reads it (:390-391): the two records are
            distinct nominal types, so one accessor cannot serve both without a
            functor, and a near-duplicate helper would say less than the path does. *)
         failed.visit.identity.candidate_id
         (committed_string "failed_candidate_id");
       check
         string
         "committed successor joins retained evidence"
         "advance-withheld-live"
         (committed_string "next_candidate_id");
       check
         string
         "committed failed call joins retained evidence"
         (EO.generation_receipt_snapshot_call_id failed.receipt |> EO.call_id_to_string)
         (committed_string "failed_call_id");
       check
         string
         "committed failed plan joins retained evidence"
         (EO.generation_receipt_snapshot_plan_fingerprint failed.receipt)
         (committed_string "failed_plan_fingerprint");
       check
         string
         "caller reconciliation retains typed cause"
         "completion_failed"
         (committed_string "failure_cause");
       check
         string
         "caller reconciliation retains exact phase"
         "before_dispatch"
         (committed_string "failure_phase");
       check
         int
         "caller reconciliation retains exact dispatch count"
         0
         (committed_int "failure_dispatch_count"))
;;

let test_callback_failures_are_terminal () =
  let before_dispatch_result, before_dispatch_posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"bind-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"bind-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Error "bind-not-durable")
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "bind-a"; "bind-b" ]))
  in
  check int "failed bind dispatches nothing" 0 before_dispatch_posts;
  (match before_dispatch_result with
   | Error
       (EO.Flow_before_dispatch_callback_failed
          { candidate; cause = "bind-not-durable"; evidence }) ->
     check
       bool
       "a walk whose only bind failed sent nothing"
       true
       (EO.flow_evidence_generation_dispatch evidence = EO.No_generation_dispatch);
     check string "failed bind candidate" "bind-a" (candidate_id candidate);
     check
       bool
       "failed bind leaves receipt not started"
       true
       (EO.receipt_phase candidate.receipt = EO.Not_started);
     check int "successor remains unprepared" 1 (List.length evidence.attempts)
   | Ok _ | Error _ -> fail "failed bind did not return typed terminal evidence");
  let before_advance_result, before_advance_posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry ~id:"advance-a" ~base_url:dead_url ~native:true ~json:true ()
      ; catalog_entry ~id:"advance-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Error "release-not-durable")
      (start_flow (frozen_flow snapshot [ "advance-a"; "advance-b" ]))
  in
  check int "failed advance dispatches no successor" 0 before_advance_posts;
  match before_advance_result with
  | Error
      (EO.Flow_before_advance_callback_failed
         { failed; next; cause = "release-not-durable"; evidence; _ } as terminal) ->
    check_rendered
      "before advance callback"
      ~affixes:
        [ "before_advance_callback_failed: failed=["
        ; "slot=advance-a"
        ; "next=advance-b"
        ; "cause=release-not-durable"
        ]
      terminal;
    check
      bool
      "a walk whose only candidate never connected sent nothing"
      true
      (EO.flow_evidence_generation_dispatch evidence = EO.No_generation_dispatch);
    check string "failed attempt identity" "advance-a" (flow_failure_id failed);
    check string "withheld successor identity" "advance-b" next.identity.candidate_id;
    check int "withheld successor remains unprepared" 1 (List.length evidence.attempts);
    check
      int
      "failed callback publishes no advance receipt"
      0
      (List.length evidence.advances)
  | Ok _ | Error _ -> fail "failed advance did not return typed terminal evidence"
;;

let test_concurrent_duplicate_flow_does_not_double_dispatch () =
  let (left, right), posts =
    with_server ~response_delay_s:0.1 ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"concurrent-flow" ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "concurrent-flow" ]) in
    let execute () : (EO.flow_success, string EO.flow_execution_error) result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        flow
    in
    let left_promise, left_resolver = Eio.Promise.create () in
    let right_promise, right_resolver = Eio.Promise.create () in
    Eio.Fiber.both
      (fun () -> Eio.Promise.resolve left_resolver (execute ()))
      (fun () -> Eio.Promise.resolve right_resolver (execute ()));
    Eio.Promise.await left_promise, Eio.Promise.await right_promise
  in
  check int "concurrent duplicate makes one POST" 1 posts;
  let is_success = function
    | Ok _ -> true
    | Error _ -> false
  in
  let is_replay = function
    | Error (EO.Flow_attempt_already_started _) -> true
    | Ok _ | Error _ -> false
  in
  check
    bool
    "one concurrent invocation succeeds"
    true
    (is_success left <> is_success right);
  check
    bool
    "one concurrent invocation is rejected"
    true
    (is_replay left <> is_replay right)
;;

let check_cancellation_terminalizes_outer_attempt ?(guarded=false) ~after_dispatch () =
  let reached_boundary, resolve_reached_boundary = Eio.Promise.create () in
  let (cancelled, replay, receipt_dispatches, evidence), posts =
    with_server
      ~on_request_before_reply:(fun () ->
        Eio.Promise.resolve resolve_reached_boundary ();
        Eio.Fiber.await_cancel ())
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [ catalog_entry ~id:"cancel-flow" ~base_url
      ~request_path:(if guarded then "/v1/responses" else "/v1/chat/completions") ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "cancel-flow" ]) in
    let context_ready, resolve_context_ready = Eio.Promise.create () in
    let finished, resolve_finished = Eio.Promise.create () in
    let observed_receipt = ref None in
    let cancellation_reason = Failure "controlled exact-flow cancellation" in
    let await ~label promise =
      match
        Eio.Time.with_timeout clock 30.0 (fun () -> Ok (Eio.Promise.await promise))
      with
      | Ok value -> value
      | Error `Timeout -> failf "%s did not reach its fixture boundary" label
    in
    Eio.Fiber.both
      (fun () ->
         let cancelled =
           try
             Eio.Cancel.sub (fun context ->
               Eio.Promise.resolve resolve_context_ready context;
               let before_dispatch candidate =
                 observed_receipt := Some candidate;
                 if after_dispatch then Ok ()
                 else (
                   Eio.Promise.resolve resolve_reached_boundary ();
                   Eio.Fiber.await_cancel ()) in
               let before_advance ~failed:_ ~next:_ = fail "cancelled attempt advanced to a successor" in
               if guarded then
                 ignore (EO.execute_flow_once_guarded ~net ~clock
                   ~on_measurement_terminal:(fun _ -> Ok ())
                   ~before_measurement_dispatch:(fun _ -> Ok ())
                   ~before_dispatch ~before_advance ~validate:accepting_test_validator flow)
               else
                 ignore (execute_with_accepting_test_validator ~net ~clock
                   ~on_measurement_terminal:(fun _ -> Ok ())
                   ~before_measurement_dispatch:(fun _ -> Ok ())
                   ~before_dispatch ~before_advance flow));
             false
           with
           | Eio.Cancel.Cancelled reason ->
             check bool "original cancellation reason escapes" true
               (reason == cancellation_reason);
             true
         in
         Eio.Promise.resolve resolve_finished cancelled)
      (fun () ->
         let context = await ~label:"flow context" context_ready in
         await ~label:"cancel point" reached_boundary;
         Eio.Cancel.cancel context cancellation_reason);
    let cancelled = await ~label:"cancelled flow" finished in
    let receipt_dispatches =
      match !observed_receipt with
      | Some (candidate : EO.flow_attempt_receipt) ->
        EO.receipt_dispatch_count candidate.receipt
      | None -> fail "cancellation never reached the allocated attempt"
    in
    let replay = execute_ok ~net ~clock flow in
    cancelled, replay, receipt_dispatches, EO.flow_attempt_evidence flow
  in
  let expected_dispatches = if after_dispatch then 1 else 0 in
  check bool "controlled cancellation escaped" true cancelled;
  check int "actual provider POST count at cancellation boundary"
    expected_dispatches posts;
  check int "attempt receipt records exact dispatch count"
    expected_dispatches receipt_dispatches;
  check bool "published generation dispatch agrees with the chosen boundary" true
    (EO.flow_evidence_generation_dispatch evidence
     = (if after_dispatch then EO.Generation_dispatch_started
        else EO.No_generation_dispatch));
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "cancelled flow was not terminal on the next invocation");
  if after_dispatch then (
    let receipt = (attempt_for evidence "cancel-flow").receipt in
    check int "published cancelled receipt records one dispatch" 1
      (EO.generation_receipt_snapshot_dispatch_count receipt);
    check bool "cancelled generation retains its observed start" true
      (Option.is_some (EO.generation_receipt_snapshot_execution_started_at receipt));
    check (option (float 0.)) "cancellation does not invent a return time" None
      (EO.generation_receipt_snapshot_execution_finished_at receipt))
;;

let test_cancellation_before_dispatch_terminalizes_outer_attempt () =
  check_cancellation_terminalizes_outer_attempt ~after_dispatch:false ()
;;

let test_cancellation_after_dispatch_terminalizes_outer_attempt () =
  check_cancellation_terminalizes_outer_attempt ~after_dispatch:true ()
;;

let test_guarded_cancellation_before_dispatch () =
  check_cancellation_terminalizes_outer_attempt ~guarded:true ~after_dispatch:false ()
;;

let test_guarded_cancellation_after_dispatch () =
  check_cancellation_terminalizes_outer_attempt ~guarded:true ~after_dispatch:true ()
;;

let suites =
  [ ( "settlement and cancellation"
    , [ test_case
            "predispatch transport failure advances durably"
            `Quick
            test_predispatch_transport_failure_advances_after_durable_callback
      ; test_case
            "exception after durable advance stops successor"
            `Quick
            test_exception_after_durable_advance_stops_before_successor
      ; test_case
            "exception after durable rejection stops successor"
            `Quick
            test_exception_after_durable_rejection_stops_before_successor
      ; test_case
            "callback failures are terminal"
            `Quick
            test_callback_failures_are_terminal
      ; test_case
            "concurrent duplicate makes one dispatch"
            `Quick
            test_concurrent_duplicate_flow_does_not_double_dispatch
      ; test_case
            "cancellation before dispatch terminalizes with zero POSTs"
            `Quick
            test_cancellation_before_dispatch_terminalizes_outer_attempt
      ; test_case
            "cancellation after dispatch terminalizes with one POST"
            `Quick
            test_cancellation_after_dispatch_terminalizes_outer_attempt
      ; test_case
            "guarded cancellation before dispatch propagates"
            `Quick
            test_guarded_cancellation_before_dispatch
      ; test_case
            "guarded cancellation after dispatch propagates"
            `Quick
            test_guarded_cancellation_after_dispatch
      ] )
  ]
