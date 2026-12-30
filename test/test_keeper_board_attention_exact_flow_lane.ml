open Masc
open Test_keeper_board_attention_exact_flow_fixture

module Candidate = Keeper_board_attention_candidate
module Exact_output = Agent_core.Exact_output
module Exact_flow = Keeper_board_attention_exact_flow
module Fixture = Exact_output_fixture
module Judgment = Keeper_board_attention_judgment
module Partition = Keeper_board_attention_partition
module Worker = Keeper_board_attention_worker

let reserved_non_listening_loopback_base_url ~sw =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Eio.Switch.on_release sw (fun () -> Unix.close socket);
  Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  match Unix.getsockname socket with
  | Unix.ADDR_INET (_, port) -> Printf.sprintf "http://127.0.0.1:%d" port
  | Unix.ADDR_UNIX _ -> assert false
;;

let partition_history ~base_path ~keeper_name =
  Partition.ledger_path ~base_path ~keeper_name
  |> Fs_compat.load_file
  |> String.split_on_char '\n'
  |> List.filter (fun line -> not (String.equal line ""))
  |> List.map (fun line ->
    match Partition.of_yojson (Yojson.Safe.from_string line) with
    | Ok partition -> partition
    | Error detail ->
      Alcotest.failf "partition history decode failed: %s" detail)
;;

let test_explicit_lane_failover_and_success_provenance () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      with_temp_base "board-attention-production-chain" @@ fun base_path ->
      let candidate = candidate "board-attention-production-chain" in
      (match Candidate.record ~base_path candidate with
       | Candidate.Recorded _ -> ()
       | Candidate.Duplicate _ -> Alcotest.fail "fresh candidate duplicated"
       | Candidate.Record_error detail -> Alcotest.fail detail);
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc
            [ "name", `String candidate.keeper_name
            ; "trace_id", `String "trace-board-production-chain"
            ])
        |> Result.get_ok
      in
      ignore
        (Keeper_registry.register_offline
           ~base_path
           candidate.keeper_name
           meta);
      let response =
        Fixture.openai_response
          (judgment_output ~candidate_id:candidate.candidate_id)
      in
      let rejected_server =
        Fixture.start_server ~sw ~net ~clock (Fixture.Reply response)
      in
      let success_server =
        Fixture.start_server ~sw ~net ~clock (Fixture.Reply response)
      in
      let first =
        target
          "board-attention-unreachable"
          (reserved_non_listening_loopback_base_url ~sw)
      in
      let second =
        target "board-attention-missing-credential" rejected_server.base_url
      in
      let third = target "board-attention-success" success_server.base_url in
      publish_lane
        ~requires_api_keys:[ second.id, true ]
        [ first; second; third ];
      (match
         Worker.For_testing.process_next_exact
           ~clock
           ~net:(Some net)
           ~now:(fun () -> 3.0)
           ~worker_epoch:(Partition.Worker_epoch.generate ())
           ~base_path
           ~keeper_name:candidate.keeper_name
       with
       | Ok (Worker.Judgment_completed { candidate_id; _ })
         when String.equal candidate_id candidate.candidate_id -> ()
       | Ok _ -> Alcotest.fail "production exact flow did not complete"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check int)
        "B rejected before HTTP"
        0
        (Fixture.post_count rejected_server);
      Alcotest.(check int)
        "C dispatched once"
        1
        (Fixture.post_count success_server);
      let relevant =
        partition_history ~base_path ~keeper_name:candidate.keeper_name
        |> List.filter_map (fun partition ->
          match partition.Partition.state with
          | Partition.Running { progress = Partition.Bound (Partition.Http_visit proof); _ } ->
            Some (`Bound proof)
          | Partition.Running
              { progress = Partition.Advancing { last_bound = Some (Partition.Http_visit kept); next }
              ; _
              } ->
            Some (`Advance (kept, next))
          | Partition.Completed { item = { judgment; _ }; _ } ->
            Some (`Completed judgment)
          | _ -> None)
      in
      match relevant with
      | [ `Bound first_bound
        ; `Advance (first_kept, to_second)
        ; `Advance (retained_kept, to_third)
        ; `Bound third_bound
        ; `Completed judgment
        ] ->
        Alcotest.(check bool)
          "A, the last slot called, is kept across both moves"
          true
          (first_bound = first_kept
           && first_kept = retained_kept
           && String.equal first_bound.slot_id first.id);
        Alcotest.(check bool)
          "the move to B and the move past B are recorded before C"
          true
          (String.equal (slot_name to_second) second.id
           && String.equal (slot_name to_third) third.id);
        Alcotest.(check bool)
          "C bound and completed with exact provenance"
          true
          (String.equal third_bound.slot_id third.id
           && String.equal judgment.slot_id third_bound.slot_id
           &&
           match judgment.source with
           | Candidate.Cli_lane_slot | Candidate.Vendor_system_one _ -> false
           | Candidate.Exact_attempt attempt ->
             String.equal attempt.call_id third_bound.call_id
             && String.equal attempt.plan_fingerprint third_bound.plan_fingerprint
             && String.equal
                  attempt.request_body_sha256
                  third_bound.request_body_sha256)
      | _ ->
        Alcotest.fail
          "expected Bound(A), Advancing(A, next B), Advancing(A, next C), Bound(C), Completed(C)"))
;;

let test_domain_candidate_id_mismatch_advances_to_declared_successor () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-domain-mismatch" in
      let invalid =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:"different-candidate")))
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
      let first = target "board-attention-domain-invalid" invalid.base_url in
      let second = target "board-attention-domain-successor" successor.base_url in
      publish_lane [ first; second ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "valid domain-mismatch fixture was not admitted"
      in
      let dispatches = ref [] in
      let before_visit visit : (unit, string) result =
        dispatches := visit_slot_id visit :: !dispatches;
        Ok ()
      in
      let advances = ref [] in
      let on_advance ~left ~next : (unit, string) result =
        advances := (slot_name left, slot_name next) :: !advances;
        Ok ()
      in
      (match
         Exact_flow.execute
           ~clock
           ~callback_error_to_string:Fun.id
           ~before_visit
           ~on_advance
           prepared
       with
       | Ok judgment ->
         Alcotest.(check string)
           "success came from declared successor"
           second.id
           judgment.slot_id
       | Error _ -> Alcotest.fail "declared semantic successor did not complete");
      Alcotest.(check int) "domain-invalid slot dispatched once" 1 (Fixture.post_count invalid);
      Alcotest.(check int) "declared successor dispatched once" 1 (Fixture.post_count successor);
      Alcotest.(check (list (pair string string)))
        "successor bind records one local A-to-B journal transition"
        [ first.id, second.id ]
        (List.rev !advances);
      match List.rev !dispatches with
      | [ first_slot; second_slot ] ->
        Alcotest.(check string)
          "first declared slot reached dispatch first"
          first.id
          first_slot;
        Alcotest.(check string)
          "declared successor reached dispatch second"
          second.id
          second_slot
      | _ -> Alcotest.fail "semantic failover did not preserve declared dispatch order"))
;;

let test_missing_lane_is_setup_error_without_dispatch () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-missing-lane" in
      let server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:candidate.candidate_id)))
      in
      let fixture = target "board-attention-unassigned" server.base_url in
      let snapshot =
        Fixture.resolver_snapshot
          ~supports_response_format_json:true
          ~supports_structured_output:false
          ~source:"Board attention missing-lane conformance"
          [ fixture ]
      in
      (match Runtime_exact_output_registry.publish ~cli_runtime_ids:[] ~lanes:[] snapshot with
       | Ok _ -> ()
       | Error error ->
         Alcotest.failf
           "missing-lane registry fixture did not publish: %s"
           (Runtime_exact_output_registry.publication_error_to_string error));
      (match prepare_exact ~net:(Some net) candidate with
       | Error Exact_flow.Lane_unavailable -> ()
       | Ok _ -> Alcotest.fail "missing Board-attention lane was synthesized"
       | Error _ -> Alcotest.fail "missing lane produced the wrong setup error");
      Alcotest.(check int) "missing lane performs no provider POST" 0 (Fixture.post_count server)))
;;

let test_prepare_admits_only_a_pending_candidate () =
  let pending = candidate "board-attention-gate" in
  let failed =
    { pending with
      status =
        Candidate.Judgment_failed
          { failure =
              { last_visit = None
              ; partition_id = "ba-root-gate"
              ; partition_generation =
                  Masc.Keeper_board_attention_partition_generation.initial
              ; failed_at = 2.0
              }
          ; last_delivery_failure = None
          }
    }
  in
  let judged =
    { pending with
      status =
        Candidate.Judged
          { judgment =
              { verdict =
                  { Masc.Keeper_board_attention_judgment.decision =
                      Masc.Keeper_board_attention_judgment.Relevant
                  ; rationale = "already judged"
                  }
              ; slot_id = "slot-judged"
              ; source = Candidate.Cli_lane_slot
              ; judged_at = 2.0
              }
          ; last_delivery_failure = None
          }
    }
  in
  let expect_candidate_not_pending label candidate =
    match prepare_exact ~net:None candidate with
    | Error Exact_flow.Candidate_not_pending -> ()
    | Error _ -> Alcotest.failf "%s returned a different setup error" label
    | Ok _ -> Alcotest.failf "%s was admitted to a walk" label
  in
  expect_candidate_not_pending "failed candidate" failed;
  expect_candidate_not_pending "judged candidate" judged;
  match prepare_exact ~net:None pending with
  | Error Exact_flow.Network_unavailable -> ()
  | Error _ -> Alcotest.fail "a pending candidate did not reach the network gate"
  | Ok _ -> Alcotest.fail "a pending candidate unexpectedly prepared without a network"
;;

type callback_durability_fault = Dispatch_unconfirmed | Advance_unconfirmed | No_fault

let test_worker_callback_durability_blocks_http fault () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      with_temp_base "board-attention-callback-durability" @@ fun base_path ->
      let candidate = candidate "board-attention-callback-durability" in
      (match Candidate.record ~base_path candidate with
       | Candidate.Recorded _ -> ()
       | Candidate.Duplicate _ -> Alcotest.fail "fresh candidate duplicated"
       | Candidate.Record_error detail -> Alcotest.fail detail);
      let meta = Masc_test_deps.meta_of_json_fixture
          (`Assoc ["name", `String candidate.keeper_name;
                   "trace_id", `String "trace-callback-durability"])
        |> Result.get_ok in
      ignore (Keeper_registry.register_offline ~base_path candidate.keeper_name meta);
      let first = Fixture.start_server ~sw ~net ~clock
          (Fixture.Reply (openai_text_response "not json")) in
      let successor = Fixture.start_server ~sw ~net ~clock
          (Fixture.Reply (Fixture.openai_response
             (judgment_output ~candidate_id:candidate.candidate_id))) in
      let first_target = target "durability-first" first.base_url in
      let next_target = target "durability-successor" successor.base_url in
      publish_lane [first_target; next_target];
      let injected = ref 0 in
      let map_write_outcome callback outcome =
        (match outcome with
         | Partition.Fsync_completed -> ()
         | Partition.Visible_sync_unconfirmed detail -> Alcotest.fail detail);
        let inject = match fault, callback with
          | Dispatch_unconfirmed, Worker.For_testing.Bind_visit
          | Advance_unconfirmed, Worker.For_testing.Record_advance -> true
          | Dispatch_unconfirmed, Worker.For_testing.Record_advance
          | Advance_unconfirmed, Worker.For_testing.Bind_visit
          | No_fault, Worker.For_testing.Bind_visit
          | No_fault, Worker.For_testing.Record_advance -> false in
        if inject then (
          incr injected;
          (* The write and selected provenance are real. Only the outcome
             observed by the callback consumer is a semantic fault. *)
          let history = partition_history ~base_path ~keeper_name:candidate.keeper_name in
          (match List.rev history, callback with
           | {Partition.state=Partition.Running {progress=Partition.Bound bound; _}; _}::_,
             Worker.For_testing.Bind_visit ->
             Alcotest.(check string) "binding persisted before outcome fault"
               first_target.id (visit_slot_id bound)
           | {Partition.state=Partition.Running
                {progress=Partition.Advancing {next; last_bound=Some kept}; _}; _}::_,
             Worker.For_testing.Record_advance ->
             Alcotest.(check string) "failed binding retained" first_target.id (visit_slot_id kept);
             Alcotest.(check string) "selected successor persisted" next_target.id (slot_name next)
           | _ -> Alcotest.fail "outcome injection preceded its actual partition write");
          Partition.Visible_sync_unconfirmed "injected callback durability uncertainty")
        else outcome
      in
      let result = Worker.For_testing.process_next_exact_with_write_outcome
          ~map_write_outcome ~clock ~net:(Some net) ~now:(fun () -> 3.)
          ~worker_epoch:(Partition.Worker_epoch.generate ())
          ~base_path ~keeper_name:candidate.keeper_name in
      let history = partition_history ~base_path ~keeper_name:candidate.keeper_name in
      (match fault, result, List.rev history with
       | No_fault, Ok (Worker.Judgment_completed _),
         {Partition.state=Partition.Completed _; _}::_ ->
         Alcotest.(check int) "control injects no fault" 0 !injected
       | (Dispatch_unconfirmed | Advance_unconfirmed),
         Ok (Worker.Partition_blocked {reason=Partition.Exact_execution_quarantined progress; _}),
         {Partition.state=Partition.Blocked
            {reason=Partition.Exact_execution_quarantined persisted; _}; _}::_ ->
         Alcotest.(check bool) "blocked progress survives storage" true (progress=persisted);
         (match fault, progress with
          | Dispatch_unconfirmed, Partition.Bound bound ->
            Alcotest.(check string) "blocked binding is exact" first_target.id (visit_slot_id bound)
          | Advance_unconfirmed, Partition.Advancing {next; _} ->
            Alcotest.(check string) "blocked advance is exact" next_target.id (slot_name next)
          | _ -> Alcotest.fail "wrong durable callback progress blocked");
         Alcotest.(check int) "only selected callback fault injected" 1 !injected;
         let candidates = Candidate.load_candidates ~base_path ~keeper_name:candidate.keeper_name
           |> Result.get_ok in
         (match candidates with
          | [{Candidate.status=Candidate.Pending _; _}] -> ()
          | _ -> Alcotest.fail "uncertain callback changed the candidate");
         let queue = Keeper_event_queue_persistence.load_result
             ~base_path ~keeper_name:candidate.keeper_name |> Result.get_ok in
         Alcotest.(check int) "no owner delivery after uncertainty" 0 (Keeper_event_queue.length queue);
         (match Worker.For_testing.process_next_exact ~clock ~net:(Some net)
                  ~now:(fun () -> 4.) ~worker_epoch:(Partition.Worker_epoch.generate ())
                  ~base_path ~keeper_name:candidate.keeper_name with
          | Ok Worker.Idle -> ()
          | _ -> Alcotest.fail "blocked callback was dispatched again")
       | _, Error detail, _ -> Alcotest.fail detail
       | _ -> Alcotest.fail "worker did not retain the expected callback disposition");
      let first_count, next_count = match fault with
        | Dispatch_unconfirmed -> 0,0
        | Advance_unconfirmed -> 1,0
        | No_fault -> 1,1 in
      Alcotest.(check int) "actual first peer request count" first_count (Fixture.post_count first);
      Alcotest.(check int) "actual successor peer request count" next_count (Fixture.post_count successor)))
;;

(* An HTTP-only lane whose every slot waits for a reset its provider stated
   prepares instead of failing setup -- a setup error stops the Board worker --
   dispatches nothing, and ends as a walk whose every slot rested, which the
   worker defers. Before the rule the flow called the slot and the provider
   refused it. *)
let test_a_held_http_lane_rests_without_dispatch () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-held-lane" in
      let server =
        Fixture.start_server ~sw ~net ~clock
          (Fixture.Reply
             (Fixture.openai_response (judgment_output ~candidate_id:candidate.candidate_id)))
      in
      let runtime =
        match Runtime.get_runtime_by_id "stub-http.stub-model" with
        | Some runtime -> runtime
        | None -> Alcotest.fail "the fixture HTTP runtime must exist"
      in
      let scope = Runtime_instance.quota_scope_of_runtime runtime in
      let held_slot = "board-attention-held" in
      publish_lane
        ~runtime_observations:
          [ ( held_slot
            , { Runtime_exact_output_registry.candidate =
                  runtime.Runtime_instance.candidate_backpressure
              ; quota_scope = scope
              ; window = None
              } ) ]
        [ target held_slot server.base_url ];
      Runtime_quota_window.reset_for_testing ();
      Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
        Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope ~resets_at:(Time_compat.now () +. 3600.0);
        let prepared =
          match prepare_exact ~net:(Some net) candidate with
          | Ok prepared -> prepared
          | Error _ -> Alcotest.fail "a lane whose every slot waits must prepare, not fail setup"
        in
        (match
           Exact_flow.execute
             ~clock
             ~callback_error_to_string:Fun.id
             ~before_visit:(fun _ -> Alcotest.fail "a held lane must not bind a visit")
             ~on_advance:(fun ~left:_ ~next:_ -> Alcotest.fail "a held lane must not advance")
             prepared
         with
         | Error
             (Exact_flow.Lane_exhausted
                { standing = Exact_lane_walk.Every_slot_resting; detail = _ }) -> ()
         | Error _ -> Alcotest.fail "a held lane must end as a walk whose every slot rests"
         | Ok _ -> Alcotest.fail "a held lane has no slot to judge with");
        Alcotest.(check int) "the held slot is not called" 0 (Fixture.post_count server)))))
;;

(* On a lane that also declares a CLI slot the walk passes the held HTTP
   slot without a call and calls the CLI slot. The CLI slot failing setup is
   not its account's rest, so the walk does not end resting. *)
let test_a_held_http_slot_keeps_the_http_order_of_a_mixed_lane () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-held-mixed-lane" in
      let server =
        Fixture.start_server ~sw ~net ~clock
          (Fixture.Reply
             (Fixture.openai_response (judgment_output ~candidate_id:candidate.candidate_id)))
      in
      let runtime =
        match Runtime.get_runtime_by_id "stub-http.stub-model" with
        | Some runtime -> runtime
        | None -> Alcotest.fail "the fixture HTTP runtime must exist"
      in
      let scope = Runtime_instance.quota_scope_of_runtime runtime in
      let held_slot = "board-attention-held-mixed" in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime ]
        ~runtime_observations:
          [ ( held_slot
            , { Runtime_exact_output_registry.candidate =
                  runtime.Runtime_instance.candidate_backpressure
              ; quota_scope = scope
              ; window = None
              } ) ]
        [ target held_slot server.base_url ];
      Runtime_quota_window.reset_for_testing ();
      Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
        Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope ~resets_at:(Time_compat.now () +. 3600.0);
        let prepared =
          match prepare_exact ~net:(Some net) candidate with
          | Ok prepared -> prepared
          | Error _ -> Alcotest.fail "a mixed lane whose HTTP slot waits must prepare"
        in
        let cli_calls = ref 0 in
        let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
          incr cli_calls;
          Error (Masc.Official_client_oneshot.Setup_failure "client unavailable")
        in
        (match
           Exact_flow.execute
             ~cli_runner:runner
             ~clock
             ~callback_error_to_string:Fun.id
             ~before_visit:(function
               | Partition.Http_visit _ -> Alcotest.fail "a held HTTP slot must not bind a visit"
               | Partition.Cli_visit _ -> Ok ())
             ~on_advance:(fun ~left:_ ~next:_ ->
               Alcotest.fail "a held slot is passed, not left after a failure")
             prepared
         with
         | Error
             (Exact_flow.Lane_exhausted
                { standing = Exact_lane_walk.Not_every_slot_resting; detail }) ->
           Alcotest.(check bool)
             "the walk's detail names the held HTTP slot"
             true
             (contains_substring ~needle:held_slot detail)
         | Error _ -> Alcotest.fail "the CLI slot must be walked after the held HTTP slot"
         | Ok _ -> Alcotest.fail "a CLI slot that fails setup must not produce a judgment");
        Alcotest.(check int) "the held slot is not called" 0 (Fixture.post_count server);
        Alcotest.(check int) "the CLI slot is walked once" 1 !cli_calls))))
;;

let test_cli_only_executes_without_http_provenance () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    (match Prompt_registry.set_override Prompt_names.judge_board_policy board_policy_marker with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-only" in
      publish_lane ~official_clients:[ Fixture.cli_primary_runtime ] [];
      let prepared = match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "CLI-only Board lane must prepare" in
      let calls = ref 0 in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt =
        Alcotest.(check bool) "full-lane request consumes the shared policy override" true
          (contains_substring ~needle:board_policy_marker prompt);
        incr calls;
        Ok (Yojson.Safe.to_string (judgment_output ~candidate_id:candidate.Candidate.candidate_id)) in
      match Exact_flow.execute ~cli_runner:runner
        ~clock
        ~callback_error_to_string:Fun.id
        ~before_visit:(function
          | Partition.Http_visit _ -> Alcotest.fail "CLI-only must not bind an HTTP receipt"
          | Partition.Cli_visit _ -> Ok ())
        ~on_advance:(fun ~left:_ ~next:_ -> Alcotest.fail "one CLI slot has no slot to move to")
        prepared with
      | Error _ -> Alcotest.fail "CLI-only Board judgment failed"
      | Ok judgment ->
        Alcotest.(check int) "one actual CLI dispatch" 1 !calls;
        (match judgment.Candidate.source with
         | Candidate.Cli_lane_slot -> ()
         | Candidate.Exact_attempt _ -> Alcotest.fail "fabricated HTTP provenance"
         | Candidate.Vendor_system_one _ ->
           Alcotest.fail "a CLI answer recorded as a vendor answer"))))
;;

(* A CLI-only lane has no HTTP slot, so the failure it reports names the
   walked CLI slot alone. *)
let test_cli_only_failure_keeps_the_walked_slots () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-only-failed" in
      publish_lane ~official_clients:[ Fixture.cli_primary_runtime ] [];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "CLI-only Board lane must prepare"
      in
      let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
        Ok "not json"
      in
      match
        Exact_flow.execute
          ~cli_runner:runner
          ~clock
          ~callback_error_to_string:Fun.id
          ~before_visit:(function
            | Partition.Http_visit _ -> Alcotest.fail "CLI-only must not bind an HTTP receipt"
            | Partition.Cli_visit _ -> Ok ())
          ~on_advance:(fun ~left:_ ~next:_ -> Alcotest.fail "one CLI slot has no slot to move to")
          prepared
      with
      | Error
          (Exact_flow.Lane_exhausted
             { standing = Exact_lane_walk.Not_every_slot_resting; detail }) ->
        Alcotest.(check bool)
          "the detail names the walked CLI slot"
          true
          (contains_substring ~needle:Fixture.cli_primary_runtime detail);
        Alcotest.(check bool)
          "the detail is that slot's own failure"
          true
          (contains_substring ~needle:"answered non-JSON" detail)
      | Error _ -> Alcotest.fail "a failed CLI-only walk must report its slot"
      | Ok _ -> Alcotest.fail "a slot answering non-JSON must not produce a judgment")))
;;

let test_cli_tail_advances_after_wrong_candidate () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio (fun ~sw:_ ~net ~clock ->
      let candidate = candidate "board-attention-cli-domain-failover" in
      let prepared = prepared_with_cli_tail ~net:(Some net)
          ~official_clients:[Fixture.cli_primary_runtime; Fixture.cli_secondary_runtime]
          candidate in
      let attempted = ref [] in
      let runner ~runtime:{Runtime_instance.id=runtime_id;_} ~system_prompt:_ ~output_schema:_ ~prompt:_ =
        attempted := !attempted @ [runtime_id];
        let candidate_id =
          if String.equal runtime_id Fixture.cli_primary_runtime then "another-candidate"
          else candidate.Candidate.candidate_id in
        Ok (Yojson.Safe.to_string (judgment_output ~candidate_id))
      in
      match execute_with_tail ~clock ~runner prepared with
      | Error _ -> Alcotest.fail "the second cli slot did not judge"
      | Ok judgment ->
        Alcotest.(check (list string)) "wrong identity advances to next slot"
          [Fixture.cli_primary_runtime; Fixture.cli_secondary_runtime] !attempted;
        Alcotest.(check string) "accepted slot owns the judgment"
          Fixture.cli_secondary_runtime judgment.Candidate.slot_id;
        (match judgment.Candidate.source with
         | Candidate.Cli_lane_slot -> ()
         | Candidate.Exact_attempt _ -> Alcotest.fail "CLI answer forged HTTP provenance"
         | Candidate.Vendor_system_one _ ->
           Alcotest.fail "CLI answer recorded as a vendor answer"))))
;;

(* A rejected batch answer must say which keys it carried. The 53 quarantines
   of 2026-09-29 all read "fields must be exactly ..." and nothing durable
   separates a missing field from an extra one from a repeated one. The message
   names the shape, and a value never appears in it. *)
let test_batch_rejection_names_the_answer_shape () =
  let one_item fields = `Assoc [ "verdicts", `List [ `Assoc fields ] ] in
  let valid =
    [ "candidate_id", `String "c-1"
    ; "decision", `String "relevant"
    ; "rationale", `String "SECRET-RATIONALE-VALUE"
    ]
  in
  let rejected label answer =
    match Judgment.batch_of_yojson answer with
    | Ok _ -> Alcotest.failf "%s: the answer must stay rejected" label
    | Error detail -> detail
  in
  let check_names label detail needles =
    List.iter
      (fun needle ->
        Alcotest.(check bool)
          (Printf.sprintf "%s names %s" label needle)
          true
          (contains_substring ~needle detail))
      needles
  in
  (match Judgment.batch_of_yojson (one_item valid) with
   | Ok [ _ ] -> ()
   | Ok _ | Error _ -> Alcotest.fail "the exact three fields must still be accepted");
  let extra =
    rejected "extra" (one_item (valid @ [ "confidence", `String "SECRET-EXTRA-VALUE" ]))
  in
  check_names "extra" extra [ "item 0"; "(unknown=[confidence])" ];
  Alcotest.(check bool) "an extra field's value stays out" false
    (contains_substring ~needle:"SECRET-EXTRA-VALUE" extra);
  Alcotest.(check bool) "a field's value stays out" false
    (contains_substring ~needle:"SECRET-RATIONALE-VALUE" extra);
  let missing =
    rejected "missing" (one_item [ "candidate_id", `String "c-1"; "decision", `String "relevant" ])
  in
  check_names "missing" missing [ "(missing=[rationale])" ];
  let alias =
    rejected
      "alias"
      (one_item
         [ "candidate_id", `String "c-1"
         ; "decision", `String "relevant"
         ; "reason", `String "x"
         ])
  in
  check_names "alias" alias [ "missing=[rationale]"; "unknown=[reason]" ];
  let repeated =
    rejected
      "repeated"
      (one_item
         [ "candidate_id", `String "c-1"
         ; "candidate_id", `String "c-2"
         ; "decision", `String "relevant"
         ; "rationale", `String "x"
         ])
  in
  check_names "repeated" repeated [ "(repeated=[candidate_id])" ];
  let long_key = String.make 100 'k' in
  let clipped = rejected "long key" (one_item (valid @ [ long_key, `Null ])) in
  Alcotest.(check bool) "a long key is clipped" false
    (contains_substring ~needle:long_key clipped);
  let second_item =
    rejected
      "second item"
      (`Assoc
          [ ( "verdicts"
            , `List
                [ `Assoc valid
                ; `Assoc [ "candidate_id", `String "c-2"; "decision", `String "relevant" ]
                ] )
          ])
  in
  check_names "second item" second_item [ "item 1"; "missing=[rationale]" ];
  let envelope =
    rejected "envelope" (`Assoc [ "verdicts", `List []; "note", `String "SECRET-NOTE" ])
  in
  check_names "envelope" envelope [ "unknown=[note]" ];
  Alcotest.(check bool) "an envelope value stays out" false
    (contains_substring ~needle:"SECRET-NOTE" envelope);
  (* The expected envelope key with the wrong value type must name that
     type requirement, not claim its already-correct key is missing. None
     of these answers may become accepted or reveal the rejected value. *)
  List.iter
    (fun value ->
      let detail =
        rejected "non-list verdicts" (`Assoc [ "verdicts", value ])
      in
      Alcotest.(check string) "wrong envelope value explains the list requirement"
        "board-attention batch verdict field verdicts must be a list" detail)
    [ `Null; `Bool false; `Int 1; `String "SECRET-VERDICTS-VALUE";
      `Assoc [ "secret", `String "SECRET-OBJECT-VALUE" ] ];
  (match Judgment.batch_of_yojson (`Assoc [ "verdicts", `List [] ]) with
   | Ok [] -> ()
   | Ok _ | Error _ -> Alcotest.fail "an empty verdict list must remain accepted")
;;

(* Board-attention quarantines on 2026-09-29 ended on a rejected key set whose
   sentence did not say which keys. Scenario: each declared slot answers with a
   wrong shape (an extra key on the first, an alias for [rationale] on the
   second). The walk must move to the successor and end with no slot resting,
   and the detail the durable partition keeps must name each shape and quote
   no value. *)
let test_wrong_shape_on_every_slot_ends_domain_invalid_naming_the_shape () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-wrong-shape" in
      let answer fields = `Assoc [ "verdicts", `List [ `Assoc fields ] ] in
      let extra_key =
        answer
          [ "candidate_id", `String candidate.candidate_id
          ; "decision", `String "relevant"
          ; "rationale", `String "SECRET-FIRST-RATIONALE"
          ; "confidence", `String "SECRET-CONFIDENCE"
          ]
      in
      let aliased_key =
        answer
          [ "candidate_id", `String candidate.candidate_id
          ; "decision", `String "relevant"
          ; "reason", `String "SECRET-REASON"
          ]
      in
      let first_server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (Fixture.openai_response extra_key))
      in
      let second_server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (Fixture.openai_response aliased_key))
      in
      let first = target "board-attention-wrong-shape-extra" first_server.base_url in
      let second = target "board-attention-wrong-shape-alias" second_server.base_url in
      publish_lane [ first; second ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "the wrong-shape fixture was not admitted"
      in
      (match
         Exact_flow.execute
           ~clock
           ~callback_error_to_string:Fun.id
           ~before_visit:(fun _ -> Ok ())
           ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
           prepared
       with
       | Ok _ -> Alcotest.fail "a wrong shape on every slot must not be accepted"
       | Error
           (Exact_flow.Lane_exhausted
              { standing = Exact_lane_walk.Not_every_slot_resting; detail }) ->
         List.iter
           (fun needle ->
             Alcotest.(check bool)
               (Printf.sprintf "the terminal detail names %s" needle)
               true
               (contains_substring ~needle detail))
           [ "item 0"; "missing=[rationale]"; "unknown=[reason]" ];
         List.iter
           (fun secret ->
             Alcotest.(check bool)
               (Printf.sprintf "the terminal detail never quotes %s" secret)
               false
               (contains_substring ~needle:secret detail))
           [ "SECRET-REASON"; "SECRET-FIRST-RATIONALE"; "SECRET-CONFIDENCE" ]
       | Error _ -> Alcotest.fail "expected a walk that ended with no slot resting");
      Alcotest.(check int) "first slot dispatched once" 1 (Fixture.post_count first_server);
      Alcotest.(check int)
        "second slot dispatched once"
        1
        (Fixture.post_count second_server)))
;;

(* The same wrong-shape walk, read from the run record. The Blocked partition
   keeps the terminal detail verbatim; the run record must quote the same
   words, not only the terminal class, or the operator who opens the lane run
   cannot tell which keys the lane rejected. *)
let test_wrong_shape_run_record_keeps_the_shape () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-wrong-shape-record" in
      let answer fields = `Assoc [ "verdicts", `List [ `Assoc fields ] ] in
      let extra_key =
        answer
          [ "candidate_id", `String candidate.candidate_id
          ; "decision", `String "relevant"
          ; "rationale", `String "SECRET-FIRST-RATIONALE"
          ; "confidence", `String "SECRET-CONFIDENCE"
          ]
      in
      let aliased_key =
        answer
          [ "candidate_id", `String candidate.candidate_id
          ; "decision", `String "relevant"
          ; "reason", `String "SECRET-REASON"
          ]
      in
      let first_server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (Fixture.openai_response extra_key))
      in
      let second_server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply (Fixture.openai_response aliased_key))
      in
      let first = target "board-attention-wrong-shape-record-extra" first_server.base_url in
      let second = target "board-attention-wrong-shape-record-alias" second_server.base_url in
      publish_lane [ first; second ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "the wrong-shape fixture was not admitted"
      in
      let before = board_attention_run_ids () in
      (match
         Exact_flow.execute
           ~clock
           ~callback_error_to_string:Fun.id
           ~before_visit:(fun _ -> Ok ())
           ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
           prepared
       with
       | Ok _ -> Alcotest.fail "a wrong shape on every slot must not be accepted"
       | Error (Exact_flow.Lane_exhausted { standing = Exact_lane_walk.Not_every_slot_resting; _ })
         -> ()
       | Error _ -> Alcotest.fail "expected a walk that ended with no slot resting");
      match (new_board_attention_run ~before).Exact_lane_run_registry.status with
      | Exact_lane_run_registry.Completed
          { outcome = Exact_lane_run_registry.Failed { code; detail }; _ } ->
        Alcotest.(check string)
          "the run record keeps the terminal class"
          "exact_execution_failure"
          code;
        List.iter
          (fun needle ->
            Alcotest.(check bool)
              (Printf.sprintf "the run record detail names %s" needle)
              true
              (contains_substring ~needle detail))
          [ "item 0"; "missing=[rationale]"; "unknown=[reason]" ];
        List.iter
          (fun secret ->
            Alcotest.(check bool)
              (Printf.sprintf "the run record detail never quotes %s" secret)
              false
              (contains_substring ~needle:secret detail))
          [ "SECRET-REASON"; "SECRET-FIRST-RATIONALE"; "SECRET-CONFIDENCE" ]
      | Exact_lane_run_registry.Running
      | Exact_lane_run_registry.Completed _
      | Exact_lane_run_registry.Completion_persistence_failed _ ->
        Alcotest.fail "the wrong-shape run did not close with durable detail"))
;;

let test_a_full_primary_is_passed_without_partition_invariant () =
  with_prompt_registry (fun () ->
    run_eio (fun ~sw ~net ~clock ->
      with_temp_base "board-attention-permit-wait-expiry" @@ fun base_path ->
      let cand_failover = candidate "board-attention-permit-wait-failover" in
      let meta =
        Masc_test_deps.meta_of_json_fixture
          (`Assoc
            [ "name", `String cand_failover.keeper_name
            ; "trace_id", `String "trace-board-permit-wait"
            ])
        |> Result.get_ok
      in
      ignore (Keeper_registry.register_offline ~base_path cand_failover.keeper_name meta);
      let server =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (judgment_output ~candidate_id:cand_failover.candidate_id)))
      in
      let make_binding key =
        Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat
          ~provider_id:"deepseek"
          ~model_id:"deepseek-v4-pro"
          ~base_url:server.base_url
          ~api_key:key
          ~request_path:"/v1/chat/completions"
          ~max_concurrent_requests:1
          ~model_capabilities_override:
            { Llm_provider.Capabilities.default_capabilities with
              supports_response_format_json = true
            }
          ()
      in
      let primary_key = "permit-wait-primary-" ^ cand_failover.candidate_id in
      let successor_key = "permit-wait-successor-" ^ cand_failover.candidate_id in
      let primary_cfg = make_binding primary_key in
      let declared id cfg key : Exact_output.declared_target =
        { target_ref = id
        ; binding = cfg
        ; credential =
            Exact_output.Credential_resolved (Llm_provider.Secret.of_string key)
        ; body_timeout_s = Some 2.0
        ; model_declaration = Exact_output.No_model_declaration
        }
      in
      let snapshot =
        Exact_output.load_resolver_snapshot
          ~catalog:
            (Exact_output.Embedded_with_targets
               [ declared "permit-primary" primary_cfg primary_key
               ; declared "permit-successor" (make_binding successor_key) successor_key
               ])
          ()
        |> function
        | Ok snapshot -> snapshot
        | Error error ->
          Alcotest.failf
            "permit fixture catalog did not load: %s"
            (Runtime_exact_output_registry.resolver_snapshot_error_to_string error)
      in
      (* The primary's only seat is held, and the successor has a free one:
         the walk passes the primary as a pre-dispatch rejection (no
         Durable_partition_invariant) and the successor answers. *)
      ignore
        (Fixture.publish_registry
           ~lane_id:Exact_flow.lane_id
           ~slot_ids:[ "permit-primary"; "permit-successor" ]
           snapshot
          : Runtime_exact_output_registry.t);
      (match Candidate.record ~base_path cand_failover with
       | Candidate.Recorded _ -> ()
       | Candidate.Duplicate _ | Candidate.Record_error _ ->
         Alcotest.fail "record failover candidate");
      let occupied, occupied_resolver = Eio.Promise.create () in
      let release, release_resolver = Eio.Promise.create () in
      Eio.Fiber.both
        (fun () ->
           Llm_provider.Provider_admission.with_admission ~config:primary_cfg (fun () ->
             Eio.Promise.resolve occupied_resolver ();
             Eio.Promise.await release))
        (fun () ->
           Eio.Promise.await occupied;
           (match
              Worker.For_testing.process_next_exact
                ~clock
                ~net:(Some net)
                ~now:(fun () -> 3.0)
                ~worker_epoch:(Partition.Worker_epoch.generate ())
                ~base_path
                ~keeper_name:cand_failover.keeper_name
            with
            | Ok (Worker.Judgment_completed { candidate_id; _ })
              when String.equal candidate_id cand_failover.candidate_id -> ()
            | Ok (Worker.Partition_blocked { reason = _; _ }) ->
              Alcotest.fail "a passed full primary blocked the partition"
            | Ok _ -> Alcotest.fail "unexpected worker step while the primary was full"
            | Error detail -> Alcotest.fail detail);
           Eio.Promise.resolve release_resolver ());
      Alcotest.(check int)
        "only successor sent an HTTP POST"
        1
        (Fixture.post_count server)))
;;

let suites =
  [ ( "parse boundary"
    , [ Alcotest.test_case
            "a rejected batch answer names its shape, never its values"
            `Quick
            test_batch_rejection_names_the_answer_shape
      ] )
  ; ( "callback durability"
    , [ Alcotest.test_case "unconfirmed bind sends no HTTP and blocks on its progress" `Quick
            (test_worker_callback_durability_blocks_http Dispatch_unconfirmed)
      ; Alcotest.test_case "unconfirmed advance never dispatches successor" `Quick
            (test_worker_callback_durability_blocks_http Advance_unconfirmed)
      ; Alcotest.test_case "confirmed callbacks reach the actual successor" `Quick
            (test_worker_callback_durability_blocks_http No_fault)
      ] )
  ; ( "production adapter"
    , [ Alcotest.test_case "CLI-only Board judgments need no HTTP attempt" `Quick
            test_cli_only_executes_without_http_provenance
      ; Alcotest.test_case "a held HTTP lane rests without a dispatch" `Quick
            test_a_held_http_lane_rests_without_dispatch
      ; Alcotest.test_case "a held HTTP slot keeps the HTTP order of a mixed lane" `Quick
            test_a_held_http_slot_keeps_the_http_order_of_a_mixed_lane
      ; Alcotest.test_case
            "a failed CLI-only walk keeps the slots it walked"
            `Quick
            test_cli_only_failure_keeps_the_walked_slots
      ; Alcotest.test_case
            "CLI domain mismatch advances with correct provenance"
            `Quick test_cli_tail_advances_after_wrong_candidate
      ; Alcotest.test_case
            "prepare admits only a pending candidate"
            `Quick
            test_prepare_admits_only_a_pending_candidate
      ; Alcotest.test_case
            "explicit lane failover preserves projection order and success provenance"
            `Quick
            test_explicit_lane_failover_and_success_provenance
      ; Alcotest.test_case
            "a full primary is passed without a partition invariant"
            `Quick
            test_a_full_primary_is_passed_without_partition_invariant
      ; Alcotest.test_case
            "strict singleton mismatch advances to declared successor"
            `Quick
            test_domain_candidate_id_mismatch_advances_to_declared_successor
      ; Alcotest.test_case
            "a wrong shape on every slot ends domain-invalid and names the shape"
            `Quick
            test_wrong_shape_on_every_slot_ends_domain_invalid_naming_the_shape
      ; Alcotest.test_case
            "a wrong shape on every slot keeps the shape in the run record"
            `Quick
            test_wrong_shape_run_record_keeps_the_shape
      ; Alcotest.test_case
            "missing lane is setup error without dispatch"
            `Quick
            test_missing_lane_is_setup_error_without_dispatch
      ] )
  ]
