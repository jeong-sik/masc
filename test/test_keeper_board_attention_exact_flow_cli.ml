open Masc
open Test_keeper_board_attention_exact_flow_fixture

module Candidate = Keeper_board_attention_candidate
module Exact_output = Agent_core.Exact_output
module Exact_flow = Keeper_board_attention_exact_flow
module Fixture = Exact_output_fixture

(* Records what the walk handed the client so the test can assert the schema
   actually travelled, not just that an answer came back. *)
let recording_runner reply =
  let seen = ref None in
  let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema ~prompt =
    seen := Some (runtime_id, output_schema, prompt);
    reply runtime_id
  in
  runner, seen
;;

let test_mixed_semantic_exhaustion_walks_cli_tail () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-semantic" in
      let rejected =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:"another-candidate")))
      in
      let http = target "board-attention-semantic-http" rejected.base_url in
      publish_lane ~official_clients:[ Fixture.cli_primary_runtime ] [ http ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed semantic lane did not prepare"
      in
      let before = board_attention_run_ids () in
      let dispatches = ref [] in
      let advances = ref [] in
      let cli_calls = ref 0 in
      let result =
        Exact_flow.execute
          ~cli_runner:(cli_success_runner candidate cli_calls)
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(fun visit ->
            dispatches := visit_slot_id visit :: !dispatches;
            Ok ())
          ~on_advance:(fun ~left ~next ->
            advances := (slot_name left, slot_name next) :: !advances;
            Ok ())
          prepared
      in
      (match result with
       | Ok judgment ->
         Alcotest.(check string)
           "CLI answered after semantic exhaustion"
           Fixture.cli_primary_runtime
           judgment.Candidate.slot_id
       | Error _ -> Alcotest.fail "semantic exhaustion did not reach the CLI slot");
      Alcotest.(check int) "HTTP candidate dispatched once" 1 (Fixture.post_count rejected);
      Alcotest.(check int) "CLI candidate dispatched once" 1 !cli_calls;
      Alcotest.(check (list string))
        "the walk binds the HTTP slot, then the CLI slot"
        [ http.id; Fixture.cli_primary_runtime ]
        (List.rev !dispatches);
      Alcotest.(check (list (pair string string)))
        "the walk records one move from the HTTP slot to the CLI slot"
        [ http.id, Fixture.cli_primary_runtime ]
        (List.rev !advances);
      check_cli_run_selected ~before ~slot_id:Fixture.cli_primary_runtime)))
;;

let test_mixed_semantic_rejection_and_cli_failure_keep_both_causes () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-semantic-cli-failure" in
      let rejected =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:"another-candidate")))
      in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime ]
        [ target "board-attention-semantic-cli-failure-http" rejected.base_url ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed semantic failure lane did not prepare"
      in
      let before = board_attention_run_ids () in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
        Error (Masc.Official_client_oneshot.Setup_failure "client unavailable")
      in
      (match
         Exact_flow.execute
           ~cli_runner:runner
           ~clock
           ~callback_error_to_string:Fun.id
           ~before_visit:(fun _ -> Ok ())
           ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
           prepared
       with
       | Error
           (Exact_flow.Lane_exhausted
              { standing = Exact_lane_walk.Not_every_slot_resting; detail }) ->
         Alcotest.(check bool)
           "the walk's detail keeps the semantic rejection"
           true
           (contains_substring ~needle:"identity mismatch" detail)
       | Error _ -> Alcotest.fail "a rejected answer and a failed client did not exhaust the lane"
       | Ok _ -> Alcotest.fail "failed semantic and CLI walks cannot judge");
      match (new_board_attention_run ~before).Exact_lane_run_registry.status with
      | Exact_lane_run_registry.Completed
          { outcome = Exact_lane_run_registry.Failed { detail; _ }; _ } ->
        Alcotest.(check bool)
          "durable detail keeps the semantic rejection class"
          true
          (contains_substring ~needle:"invalid_domain_output" detail);
        Alcotest.(check bool)
          "durable detail keeps the semantic rejection payload"
          true
          (contains_substring ~needle:"identity mismatch" detail);
        Alcotest.(check bool)
          "durable detail keeps the CLI failure"
          true
          (contains_substring ~needle:"client unavailable" detail)
      | Exact_lane_run_registry.Running
      | Exact_lane_run_registry.Completed _
      | Exact_lane_run_registry.Completion_persistence_failed _ ->
        Alcotest.fail "mixed failure did not close with durable detail")))
;;

let test_mixed_advanceable_final_failure_walks_cli_tail () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-invalid-json" in
      let invalid =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (openai_text_response "not json"))
      in
      let http = target "board-attention-invalid-json-http" invalid.base_url in
      publish_lane ~official_clients:[ Fixture.cli_primary_runtime ] [ http ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed invalid-JSON lane did not prepare"
      in
      let before = board_attention_run_ids () in
      let dispatches = ref [] in
      let cli_calls = ref 0 in
      let result =
        Exact_flow.execute
          ~cli_runner:(cli_success_runner candidate cli_calls)
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(fun visit ->
            dispatches := visit_slot_id visit :: !dispatches;
            Ok ())
          ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
          prepared
      in
      (match result with
       | Ok judgment ->
         Alcotest.(check string)
           "CLI answered after advanceable execution failure"
           Fixture.cli_primary_runtime
           judgment.Candidate.slot_id
       | Error _ -> Alcotest.fail "advanceable final failure did not reach the CLI slot");
      Alcotest.(check int) "invalid HTTP candidate dispatched once" 1 (Fixture.post_count invalid);
      Alcotest.(check int) "CLI candidate dispatched once" 1 !cli_calls;
      Alcotest.(check (list string))
        "the HTTP slot is bound before the CLI slot"
        [ http.id; Fixture.cli_primary_runtime ]
        (List.rev !dispatches);
      check_cli_run_selected ~before ~slot_id:Fixture.cli_primary_runtime)))
;;

(* A request that went out and got no answer hands the partition to the CLI
   tail like any other provider failure (RFC-exact-lane-walks-one-slot-list
   Q1): the exact request carries no tools, so the CLI slot cannot double an
   effect. *)
let test_mixed_unknown_result_walks_cli_tail () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-unknown-result" in
      let aborted = Fixture.start_server ~sw ~net ~clock Fixture.Abort_after_request in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime ]
        [ target "board-attention-unknown-result-http" aborted.base_url ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed unknown-result lane did not prepare"
      in
      let before = board_attention_run_ids () in
      let cli_calls = ref 0 in
      (match
         Exact_flow.execute
           ~cli_runner:(cli_success_runner candidate cli_calls)
           ~clock
           ~callback_error_to_string:Fun.id
           ~before_visit:(fun _ -> Ok ())
           ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
           prepared
       with
       | Ok judgment ->
         Alcotest.(check string)
           "CLI answered after the unanswered HTTP request"
           Fixture.cli_primary_runtime
           judgment.Candidate.slot_id
       | Error _ -> Alcotest.fail "an unanswered HTTP request did not reach the CLI tail");
      Alcotest.(check int) "aborted HTTP candidate dispatched once" 1
        (Fixture.post_count aborted);
      Alcotest.(check int) "CLI candidate dispatched once" 1 !cli_calls;
      check_cli_run_selected ~before ~slot_id:Fixture.cli_primary_runtime)))
;;

let test_mixed_before_advance_failure_stops_before_cli () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-persistence" in
      let invalid =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (openai_text_response "not json"))
      in
      let successor =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:candidate.candidate_id)))
      in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime ]
        [ target "board-attention-persistence-first" invalid.base_url
        ; target "board-attention-persistence-second" successor.base_url
        ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed persistence lane did not prepare"
      in
      let cli_calls = ref 0 in
      match
        Exact_flow.execute
          ~cli_runner:(cli_success_runner candidate cli_calls)
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(fun _ -> Ok ())
          ~on_advance:(fun ~left:_ ~next:_ -> Error "disk")
          prepared
      with
      | Error (Exact_flow.Walk_stopped { stop = Exact_flow.Record_failed cause; detail = _ }) ->
        Alcotest.(check string) "persistence cause retained" "disk" cause;
        Alcotest.(check int) "persistence failure does not dispatch CLI" 0 !cli_calls;
        Alcotest.(check int) "successor is not dispatched" 0 (Fixture.post_count successor)
      | Error _ -> Alcotest.fail "a failed move record did not stop the walk"
      | Ok _ -> Alcotest.fail "before-advance failure must remain terminal")))
;;

let test_mixed_before_dispatch_failure_stops_before_cli () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-bind-persistence" in
      let server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:candidate.candidate_id)))
      in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime ]
        [ target "board-attention-bind-persistence-http" server.base_url ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed bind-persistence lane did not prepare"
      in
      let cli_calls = ref 0 in
      match
        Exact_flow.execute
          ~cli_runner:(cli_success_runner candidate cli_calls)
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(fun _ -> Error "disk")
          ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
          prepared
      with
      | Error (Exact_flow.Walk_stopped { stop = Exact_flow.Record_failed cause; detail = _ }) ->
        Alcotest.(check string) "bind persistence cause retained" "disk" cause;
        Alcotest.(check int) "bind persistence failure does not dispatch HTTP" 0
          (Fixture.post_count server);
        Alcotest.(check int) "bind persistence failure does not dispatch CLI" 0 !cli_calls
      | Error _ -> Alcotest.fail "a failed bind did not stop the walk"
      | Ok _ -> Alcotest.fail "before-dispatch failure must remain terminal")))
;;

let test_mixed_cli_failure_keeps_http_evidence () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-cli-failure" in
      let invalid =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (openai_text_response "not json"))
      in
      let http = target "board-attention-cli-failure-http" invalid.base_url in
      publish_lane ~official_clients:[ Fixture.cli_primary_runtime ] [ http ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed CLI-failure lane did not prepare"
      in
      let cli_calls = ref 0 in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
        incr cli_calls;
        Error (Masc.Official_client_oneshot.Setup_failure "client unavailable")
      in
      let dispatches = ref [] in
      match
        Exact_flow.execute
          ~cli_runner:runner
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(fun visit ->
            dispatches := visit_slot_id visit :: !dispatches;
            Ok ())
          ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
          prepared
      with
      | Error
          (Exact_flow.Lane_exhausted
             { standing = Exact_lane_walk.Not_every_slot_resting; detail }) ->
        (* The HTTP slot answered text that is not JSON. It answered, so the walk
           is not a resting one and the worker fails the candidate instead
           of waiting. *)
        Alcotest.(check (list string))
          "the walk bound the HTTP slot before the CLI slot"
          [ http.id; Fixture.cli_primary_runtime ]
          (List.rev !dispatches);
        Alcotest.(check bool)
          "the walk's detail names the HTTP slot"
          true
          (contains_substring ~needle:http.id detail);
        Alcotest.(check int) "the declared CLI slot was tried once" 1 !cli_calls
      | Error _ -> Alcotest.fail "a failed HTTP slot and a failed CLI slot did not exhaust the lane"
      | Ok _ -> Alcotest.fail "a failed walk must not produce a judgment")))
;;

let test_mixed_cli_cancellation_propagates_once () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-mixed-cli-cancel" in
      let rejected =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:"another-candidate")))
      in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime; Fixture.cli_secondary_runtime ]
        [ target "board-attention-cancel-http" rejected.base_url ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "mixed cancellation lane did not prepare"
      in
      let before = board_attention_run_ids () in
      let cli_calls = ref 0 in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
        incr cli_calls;
        raise (Eio.Cancel.Cancelled (Failure "synthetic cli cancellation"))
      in
      let propagated =
        match
          Exact_flow.execute
            ~cli_runner:runner
            ~clock
            ~callback_error_to_string:Fun.id
            ~before_visit:(fun _ -> Ok ())
            ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
            prepared
        with
        | exception Eio.Cancel.Cancelled _ -> true
        | Ok _ | Error _ -> false
      in
      Alcotest.(check bool) "CLI cancellation propagates" true propagated;
      Alcotest.(check int) "cancellation stops the CLI walk" 1 !cli_calls;
      match (new_board_attention_run ~before).Exact_lane_run_registry.status with
      | Exact_lane_run_registry.Completed
          { outcome = Exact_lane_run_registry.Cancelled; _ }
      | Exact_lane_run_registry.Completion_persistence_failed
          { intended_outcome = Exact_lane_run_registry.Cancelled; _ } ->
        ()
      | Exact_lane_run_registry.Running
      | Exact_lane_run_registry.Completed _
      | Exact_lane_run_registry.Completion_persistence_failed _ ->
        Alcotest.fail "cancelled CLI tail did not close the exact run as cancelled")))
;;

let latest_board_attention_run ~actor =
  Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
  |> List.filter (fun (run : Exact_lane_run_registry.run) ->
    run.lane = Exact_lane_run_registry.Board_attention && String.equal run.actor actor)
  |> List.sort (fun (a : Exact_lane_run_registry.run) (b : Exact_lane_run_registry.run) ->
    Float.compare b.started_at a.started_at)
  |> function
  | run :: _ -> run
  | [] -> Alcotest.fail "no board attention run was recorded"
;;

(* A run a CLI slot answered is recorded
   with [selected_slot] = that runtime id. The record used to close as failed
   on the last HTTP slot before the tail ran (2026-09-19: 12 of 12 runs a CLI
   slot answered read "failed"). *)
let test_cli_tail_judges_with_its_own_provenance () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-tail" in
      let prepared =
        prepared_with_cli_tail
          ~net:(Some net)
          ~official_clients:[ Fixture.cli_primary_runtime ]
          candidate
      in
      let runner, seen =
        recording_runner (fun _ ->
          Ok
            (Yojson.Safe.to_string
               (judgment_output ~candidate_id:candidate.Candidate.candidate_id)))
      in
      match execute_with_tail ~clock ~runner prepared with
      | Error _ -> Alcotest.fail "the cli tail did not judge after the HTTP slot failed"
      | Ok judgment ->
        Alcotest.(check string)
          "the slot id is that client, not a catalog slot"
          Fixture.cli_primary_runtime
          judgment.Candidate.slot_id;
        (match judgment.Candidate.source with
         | Candidate.Cli_lane_slot -> ()
         | Candidate.Exact_attempt _ ->
           Alcotest.fail "a cli judgment must not claim an exact attempt"
         | Candidate.Vendor_system_one _ ->
           Alcotest.fail "a cli judgment must not claim a vendor answer");
        (match !seen with
         | None -> Alcotest.fail "the runner was never called"
         | Some (_, output_schema, prompt) ->
           Alcotest.(check bool)
             "the lane schema travelled on the client's own channel"
             true
             (output_schema <> `Null);
           Alcotest.(check bool)
             "the judge prompt travelled too"
             true
             (String.length prompt > 0));
        let run = latest_board_attention_run ~actor:candidate.Candidate.keeper_name in
        (match run.status with
         | Exact_lane_run_registry.Completed
             { outcome = Exact_lane_run_registry.Succeeded; selected_slot; _ }
         | Exact_lane_run_registry.Completion_persistence_failed
             { intended_outcome = Exact_lane_run_registry.Succeeded; selected_slot; _ } ->
           Alcotest.(check (option string))
             "the run record names the client that answered"
             (Some Fixture.cli_primary_runtime)
             selected_slot
         | Exact_lane_run_registry.Running
         | Exact_lane_run_registry.Completed _
         | Exact_lane_run_registry.Completion_persistence_failed _ ->
           Alcotest.fail "the run record did not close as succeeded"))))
;;

let test_a_lane_without_cli_slots_runs_no_client () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-tail-empty" in
      let prepared =
        prepared_with_cli_tail ~net:(Some net) ~official_clients:[] candidate
      in
      let runner, seen = recording_runner (fun _ -> Ok "{}") in
      match execute_with_tail ~clock ~runner prepared with
      | Error (Exact_flow.Lane_exhausted { standing = _; detail }) ->
        Alcotest.(check bool) "no client was asked" true (Option.is_none !seen);
        Alcotest.(check bool)
          "the failure names the one HTTP slot"
          true
          (contains_substring ~needle:"board-attention-primary" detail)
      | Error _ -> Alcotest.fail "a walk that passed every slot must end exhausted"
      | Ok _ -> Alcotest.fail "a lane with no answering slot must not produce a judgment")))
;;

let test_cli_tail_rejects_a_verdict_for_another_candidate () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-tail-mismatch" in
      let prepared =
        prepared_with_cli_tail
          ~net:(Some net)
          ~official_clients:[ Fixture.cli_primary_runtime ]
          candidate
      in
      let runner, _ =
        recording_runner (fun _ ->
          Ok
            (Yojson.Safe.to_string
               (judgment_output ~candidate_id:"some-other-candidate")))
      in
      match execute_with_tail ~clock ~runner prepared with
      (* The CLI slot answered, so the walk did not end resting, and the
         worker blocks the candidate instead of waiting. *)
      | Error
          (Exact_flow.Lane_exhausted
             { standing = Exact_lane_walk.Not_every_slot_resting; detail }) ->
        Alcotest.(check bool)
          "the rejecting slot is named"
          true
          (contains_substring ~needle:Fixture.cli_primary_runtime detail);
        Alcotest.(check bool)
          "the identity mismatch is reported"
          true
          (contains_substring ~needle:"identity mismatch" detail)
      | Error _ -> Alcotest.fail "a rejected cli verdict must exhaust a walk that did not rest"
      | Ok _ ->
        Alcotest.fail "a verdict naming another candidate must not become this judgment")))
;;

(* A failed durable write before dispatch says the record is in doubt;
   another slot does not settle that, so the walk stops. *)
let test_persistence_failure_does_not_walk_the_cli_tail () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-tail-persistence" in
      let prepared =
        prepared_with_cli_tail
          ~net:(Some net)
          ~official_clients:[ Fixture.cli_primary_runtime ]
          candidate
      in
      let runner, seen =
        recording_runner (fun _ ->
          Ok
            (Yojson.Safe.to_string
               (judgment_output ~candidate_id:candidate.Candidate.candidate_id)))
      in
      match
        Exact_flow.execute
          ~cli_runner:runner
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(fun _ -> Error "disk")
          ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
          prepared
      with
      | Error (Exact_flow.Walk_stopped { stop = Exact_flow.Record_failed cause; detail = _ }) ->
        Alcotest.(check string) "the persistence cause is kept" "disk" cause;
        Alcotest.(check bool) "no client was asked" true (Option.is_none !seen)
      | Error _ -> Alcotest.fail "a persistence failure must keep its own terminal"
      | Ok _ -> Alcotest.fail "a persistence failure must not become a judgment")))
;;

(* The four AGENT_CORE bookkeeping constructors all stay on the typed terminal
   side of the transport decision. A successful measurement followed by a
   failed dispatch callback supplies the opaque visit, receipt, and evidence
   values needed to construct them without a test-only production hook. *)
let test_flow_bookkeeping_failures_are_not_provider_exhaustion () =
  run_eio (fun ~sw ~net ~clock ->
    let id = "board-attention-bookkeeping-classification" in
    let server =
      Fixture.start_server
        ~sw
        ~net
        ~clock
        (Fixture.Reply {|{"input_tokens":1}|})
    in
    let snapshot =
      Fixture.resolver_snapshot
        ~requires_token_measurement:true
        ~source:"Board attention bookkeeping classification"
        [ target id server.base_url ]
    in
    let admitted_target =
      Exact_output.admit_target_ref snapshot id |> Result.get_ok
    in
    let flow_candidate =
      Exact_output.make_flow_candidate ~id ~admitted_target |> Result.get_ok
    in
    let requirement =
      Exact_output.make_output_requirement
        ~schema:Keeper_structured_output_schema.board_attention_judgment_batch_output_schema
        ~minimum_guarantee:Exact_output.Json_syntax
    in
    let start_flow () =
      Exact_output.snapshot_flow
        ~first:flow_candidate
        ~rest:[]
        ~messages:[ Llm_provider.Types.user_msg "classify bookkeeping failure" ]
        requirement
      |> Result.get_ok
      |> Exact_output.start_flow ~admission_class:Llm_provider.Admission_class.Standard
      |> Result.get_ok
    in
    let measurement = ref None in
    let captured_failure =
      Exact_output.execute_flow_once
        ~net
        ~clock
        ~before_measurement_dispatch:(fun receipt ->
          measurement := Some receipt;
          Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Error "capture admitted candidate")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          Alcotest.fail "dispatch callback failure advanced")
        ~validate:(fun _ -> Alcotest.fail "dispatch callback failure reached validation")
        (start_flow ())
    in
    match captured_failure, !measurement with
    | Error
        (Exact_output.Flow_execution_terminal
           { cause =
               Exact_output.Flow_before_dispatch_callback_failed
                 { candidate; evidence; _ }
           ; _
           }), Some measurement ->
      let visit = candidate.visit in
      let failures =
        [ ( Exact_output.Flow_attempt_start_failed
              { candidate = visit
              ; cause = Exact_output.Call_id_generation_failed "call id"
              ; evidence
              }
          , Some "call_id_generation_failed detail=\"call id\"" )
        ; ( Exact_output.Flow_measurement_start_failed
              { candidate = visit
              ; cause =
                  Exact_output.Measurement_operation_id_generation_failed "operation id"
              ; evidence
              }
          , Some "operation_id_generation_failed detail=\"operation id\"" )
        ; ( Exact_output.Flow_before_measurement_dispatch_callback_failed
              { measurement; cause = "measurement intent"; evidence }
          , Some "cause=measurement intent" )
        ; ( Exact_output.Flow_measurement_terminal_callback_failed
              { measurement; cause = "measurement terminal"; evidence }
          , Some "cause=measurement terminal" )
        ]
      in
      List.iter
        (fun (failure, expected_cause) ->
           match
             Exact_flow.terminal_of_stopped_flow
               ~callback_error_to_string:Fun.id
               ~slot_id:id
               failure
           with
           | Exact_flow.Walk_stopped { stop = Exact_flow.Flow_bookkeeping_failed; detail } ->
             Option.iter
               (fun expected ->
                  Alcotest.(check bool)
                    "bookkeeping cause reaches the durable detail"
                    true
                    (contains_substring ~needle:expected detail))
               expected_cause
           | Exact_flow.Lane_exhausted _ ->
             Alcotest.fail "bookkeeping failure was classified as lane exhaustion"
           | Exact_flow.Walk_stopped
               { stop = Exact_flow.Flow_replayed | Exact_flow.Record_failed _; detail = _ } ->
             Alcotest.fail "bookkeeping failure lost its typed terminal")
        failures
    | Ok _, _ | Error _, _ ->
      Alcotest.fail "fixture did not retain measurement and admitted candidate")
;;

let suites =
  [ ( "cli tail"
    , [ Alcotest.test_case
            "mixed semantic exhaustion walks the CLI tail"
            `Quick
            test_mixed_semantic_exhaustion_walks_cli_tail
      ; Alcotest.test_case
            "mixed semantic and CLI failures keep both causes"
            `Quick
            test_mixed_semantic_rejection_and_cli_failure_keep_both_causes
      ; Alcotest.test_case
            "mixed advanceable final failure walks the CLI tail"
            `Quick
            test_mixed_advanceable_final_failure_walks_cli_tail
      ; Alcotest.test_case
            "mixed unanswered HTTP request walks the CLI tail"
            `Quick
            test_mixed_unknown_result_walks_cli_tail
      ; Alcotest.test_case
            "mixed persistence failure stops before CLI"
            `Quick
            test_mixed_before_advance_failure_stops_before_cli
      ; Alcotest.test_case
            "mixed bind persistence failure stops before CLI"
            `Quick
            test_mixed_before_dispatch_failure_stops_before_cli
      ; Alcotest.test_case
            "mixed CLI failure keeps HTTP evidence"
            `Quick
            test_mixed_cli_failure_keeps_http_evidence
      ; Alcotest.test_case
            "mixed CLI cancellation propagates once"
            `Quick
            test_mixed_cli_cancellation_propagates_once
      ; Alcotest.test_case
            "a cli slot judges under its own provenance"
            `Quick
            test_cli_tail_judges_with_its_own_provenance
      ; Alcotest.test_case
            "an undeclared tail is a typed refusal"
            `Quick
            test_a_lane_without_cli_slots_runs_no_client
      ; Alcotest.test_case
            "a verdict naming another candidate is rejected"
            `Quick
            test_cli_tail_rejects_a_verdict_for_another_candidate
      ; Alcotest.test_case
            "a persistence failure does not walk the cli tail"
            `Quick
            test_persistence_failure_does_not_walk_the_cli_tail
      ; Alcotest.test_case
            "flow bookkeeping failures are not provider exhaustion"
            `Quick
            test_flow_bookkeeping_failures_are_not_provider_exhaustion
      ] )
  ]
