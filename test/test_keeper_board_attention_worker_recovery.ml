open Test_keeper_board_attention_worker_fixture

module A = Masc.Keeper_board_attention_candidate
module E = Masc.Keeper_board_attention_exact_flow

module J = Masc.Keeper_board_attention_judgment
module P = Masc.Keeper_board_attention_partition
module W = Masc.Keeper_board_attention_worker

let test_completion_failure_preserves_bound_provenance () =
  with_temp_base "board-attention-worker-completion-failure" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let bound = provenance "completion-bound" in
  let mismatched = provenance "completion-mismatch" in
  let execute ~before_visit ~on_advance:_ _candidate =
    walk_recorded "bind successful exact execution" (before_visit (P.Http_visit bound));
    Ok (judgment mismatched J.Not_relevant)
  in
  (match
     ok
       "completion failure"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason =
           P.Exact_completion_failed
             { detail; progress = Some (P.Bound (P.Http_visit durable)) }
       }
     when String.equal candidate_id persisted.candidate_id
          && same_provenance durable bound
          && String.length detail > 0 -> ()
   | _ -> Alcotest.fail "completion failure lost its durable Bound provenance");
  (match (load_one_partition ~base_path).state with
   | P.Blocked
       { reason =
           P.Exact_completion_failed
             { progress = Some (P.Bound (P.Http_visit durable)); _ }
       ; _
       }
     when same_provenance durable bound -> ()
   | _ -> Alcotest.fail "completion failure did not persist its Bound progress");
  match (load_one_candidate ~base_path).status with
  | A.Pending _ -> ()
  | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
    Alcotest.fail "a failed completion changed the candidate"
;;

let test_flow_already_started_blocks_unbound_without_hot_retry () =
  with_temp_base "board-attention-worker-flow-replayed" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let calls = ref 0 in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr calls;
    Error (E.Walk_stopped { stop = E.Flow_replayed; detail = "slot-already-started: replayed" })
  in
  (match
     ok
       "flow already started"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason = P.Exact_flow_replayed None
       }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "Unbound affine-flow replay was not durably blocked");
  (match
     ok
       "flow replay is not retried"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Idle -> ()
   | _ -> Alcotest.fail "blocked affine-flow replay became claimable");
  Alcotest.(check int) "one affine-flow replay observation" 1 !calls
;;

let test_restart_returns_a_cut_bound_run_to_ready () =
  (* A restart that cuts a bound run is not a judgment about its candidate.
     Each claim starts a fresh AGENT_CORE flow, so the next claim judges the
     candidate without an operator. *)
  with_temp_base "board-attention-worker-interrupted-ready" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "interrupted-bound" in
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
               walk_recorded "bind interrupted attempt" (before_visit (P.Http_visit exact));
               Eio.Promise.resolve publish_entered ();
               Eio.Promise.await never)
          : (W.step, string) result))
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check int)
    "recovery releases one cut run"
    1
    (ok
       "recover interrupted Bound"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  (match (load_one_partition ~base_path).state with
   | P.Ready -> ()
   | _ -> Alcotest.fail "a cut bound run did not return to Ready");
  match
    ok
      "judge after restart"
      (process
         ~base_path
         ~prepare:(fun candidate -> Ok candidate)
         ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
           walk_recorded "bind after restart" (before_visit (P.Http_visit exact));
           Ok (judgment exact J.Not_relevant)))
  with
  | W.Judgment_completed { candidate_id; _ }
    when String.equal candidate_id persisted.candidate_id -> ()
  | _ -> Alcotest.fail "the candidate was not judged after the restart"
;;

let test_bound_cancellation_is_prompt_and_process_recoverable () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-bound-cancel" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let exact = provenance "cancelled-bound" in
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let returned = Atomic.make false in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
              walk_recorded "bind cancelled attempt" (before_visit (P.Http_visit exact));
              Eio.Promise.resolve publish_entered ();
              Eio.Promise.await never)
          : (W.step, string) result);
       Atomic.set returned true)
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check bool) "cancellation did not return normally" false (Atomic.get returned);
  (match load_one_partition ~base_path with
   | { state = P.Running { progress = P.Bound (P.Http_visit durable); _ }; _ }
     when same_provenance durable exact -> ()
   | _ -> Alcotest.fail "cancellation performed partition I/O before returning");
  Alcotest.(check int)
    "process-start recovery releases one Bound execution"
    1
    (ok
       "recover cancelled Bound"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "process-start recovery did not return the cut Bound run to Ready"
;;

let test_released_cancellation_is_prompt_and_process_recoverable () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-advancing-cancel" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let failed = provenance "cancelled-failed" in
  let next = P.Cli_slot { runtime_id = "cli-cancelled-next" } in
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let returned = Atomic.make false in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit ~on_advance _candidate ->
              walk_recorded "bind failed attempt" (before_visit (P.Http_visit failed));
              walk_recorded
                "record the move after the failed attempt"
                (on_advance ~left:(P.Http_slot { slot_id = failed.slot_id }) ~next);
              Eio.Promise.resolve publish_entered ();
              Eio.Promise.await never)
          : (W.step, string) result);
       Atomic.set returned true)
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check bool) "released cancellation did not return" false (Atomic.get returned);
  (match load_one_partition ~base_path with
   | { state =
         P.Running
           { progress =
               P.Advancing { last_bound = Some (P.Http_visit durable); next = durable_next }
           ; _
           }
     ; _
     }
     when same_provenance durable failed && durable_next = next ->
    ()
   | _ -> Alcotest.fail "cancellation lost durable advancement evidence");
  Alcotest.(check int)
    "process-start recovery releases one advancing execution"
    1
    (ok
       "recover cancelled released execution"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "process-start recovery did not return the cut advancing run to Ready"
;;

let test_unbound_cancellation_waits_for_process_start_recovery () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-unbound-cancel" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let entered, publish_entered = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let returned = Atomic.make false in
  Eio.Fiber.first
    (fun () ->
       ignore
         (process
            ~base_path
            ~prepare:(fun candidate -> Ok candidate)
            ~execute:(fun ~before_visit:_ ~on_advance:_ _candidate ->
              Eio.Promise.resolve publish_entered ();
              Eio.Promise.await never)
          : (W.step, string) result);
       Atomic.set returned true)
    (fun () -> Eio.Promise.await entered);
  Alcotest.(check bool) "unbound cancellation did not return" false (Atomic.get returned);
  (match (load_one_partition ~base_path).state with
   | P.Running { progress = P.Unbound; _ } -> ()
   | _ -> Alcotest.fail "Unbound cancellation was released before process-start recovery");
  Alcotest.(check int)
    "process-start recovery resolves one Unbound claim"
    1
    (ok
       "recover Unbound claim"
       (P.recover_for_process_start
          ~now:4.0
          ~base_path
          ~keeper_name:"alpha"));
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "process-start recovery did not return Unbound to Ready"
;;

let test_terminal_root_does_not_strand_ready_sibling () =
  with_temp_base "board-attention-worker-terminal-sibling" @@ fun base_path ->
  let first = record ~base_path (candidate ~id:"terminal-first" ~recorded_at:1.0 ()) in
  let sibling = record ~base_path (candidate ~id:"ready-sibling" ~recorded_at:2.0 ()) in
  let sibling_exact = provenance "sibling" in
  let calls = ref [] in
  ignore
    (ok
       "drain terminal then sibling"
       (W.For_testing.drain_available
       ~yield:(fun () -> ())
       ~now:(fun () -> 3.0)
       ~worker_epoch:(P.Worker_epoch.generate ())
       ~base_path
       ~keeper_name:"alpha"
       ~prepare:(fun candidate -> Ok candidate)
       ~execute:(fun ~before_visit ~on_advance:_ observed ->
         calls := !calls @ [ observed.A.candidate_id ];
         if String.equal observed.candidate_id first.candidate_id
         then
           Error
             (E.Lane_exhausted
                { standing = Masc.Exact_lane_walk.Not_every_slot_resting
                ; detail = "provider exhausted"
                })
         else (
           walk_recorded "bind sibling" (before_visit (P.Http_visit sibling_exact));
           (* Relevant, not Not_relevant: this test's subject is the drain
              continuing past a terminal root, and its final assertion reads
              the sibling as Completed — the pre-task-1666 resting state.
              A Not_relevant verdict now settles inside the worker fiber, so
              the sibling would be past Completed before this test looks. *)
           Ok (judgment sibling_exact J.Relevant))))
     : W.drain_outcome);
  Alcotest.(check (list string))
    "terminal root and sibling were each visited once"
    [ first.candidate_id; sibling.candidate_id ]
    !calls;
  let partitions = ok "load sibling partitions" (P.load ~base_path ~keeper_name:"alpha") in
  let state_for candidate_id =
    List.find_opt
      (fun (partition : P.t) -> String.equal partition.candidate_id candidate_id)
      partitions
    |> Option.map (fun (partition : P.t) -> partition.state)
  in
  (* The terminal root failed and delivered its failure in the same step, so
     it settled; the sibling's step pruned that settled receipt because the
     candidate is consumed (#41422). *)
  (match state_for first.candidate_id with
   | None -> ()
   | Some _ -> Alcotest.fail "the first terminal root stayed after its failure went out");
  let candidates =
    ok "load candidates after the drain" (A.load_candidates ~base_path ~keeper_name:"alpha")
  in
  (match
     List.find_opt
       (fun (candidate : A.candidate) ->
          String.equal candidate.candidate_id first.candidate_id)
       candidates
     |> Option.map failure_delivery_of
   with
   | Some (Some A.Failure_enqueued_to_keeper_lane) -> ()
   | Some (Some (A.Parent_not_discoverable | A.Keeper_authored_not_forwarded))
   | Some None | None -> Alcotest.fail "the first terminal root did not deliver its failure");
  match state_for sibling.candidate_id with
  | Some (P.Completed _) -> ()
  | Some _ | None -> Alcotest.fail "Ready sibling did not complete after terminal root"
;;

let test_completed_startup_replays_owner_wake () =
  with_temp_base "board-attention-worker-completed-replay" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let exact = provenance "replay" in
  ignore
    (ok
       "complete before replay"
       (process
          ~base_path
          ~prepare:(fun candidate -> Ok candidate)
          ~execute:(fun ~before_visit ~on_advance:_ _candidate ->
            walk_recorded "bind replay attempt" (before_visit (P.Http_visit exact));
            Ok (judgment exact J.Relevant)))
      : W.step);
  let wake_count = ref 0 in
  let wake_owner ~base_path:_ ~keeper_name:_ =
    incr wake_count;
    Masc.Keeper_registry.Signaled
  in
  (match
     ok
       "replay completed wake"
       (W.For_testing.replay_completed_owner_wake
          ~base_path
          ~keeper_name:"alpha"
          ~wake_owner)
   with
   | Some Masc.Keeper_registry.Signaled -> ()
   | Some _ | None -> Alcotest.fail "Completed startup replay did not wake its owner");
  Alcotest.(check int) "one replay wake" 1 !wake_count
;;

let test_existing_judgment_skips_exact_flow () =
  with_temp_base "board-attention-worker-existing-judgment" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let exact = provenance "existing-judged" in
  ignore
    (recorded
       "record prior judgment"
       (A.record_judgment ~base_path persisted (judgment exact J.Relevant))
      : A.candidate);
  (match
     ok
       "complete existing judgment"
       (process
          ~base_path
          ~prepare:(fun _ -> Alcotest.fail "prior judgment invoked exact preparation")
          ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
            Alcotest.fail "prior judgment invoked exact execution"))
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "prior judgment was not completed without exact execution");
  match (load_one_partition ~base_path).state with
  | P.Completed { item = { judgment = observed; _ }; _ }
    when (match observed.source with
          | A.Cli_lane_slot | A.Vendor_system_one _ -> false
          | A.Exact_attempt attempt -> String.equal attempt.call_id exact.call_id)
    -> ()
  | _ -> Alcotest.fail "existing judgment was not durably projected to Completed"
;;

let test_existing_consumed_skips_exact_flow_and_settles () =
  with_temp_base "board-attention-worker-existing-consumed" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create Ready root"
       (P.ensure_roots
          ~base_path
          ~keeper_name:"alpha"
          [ persisted ])
      : int);
  let exact = provenance "existing-consumed" in
  ignore
    (recorded
       "record consumed judgment"
       (A.record_judgment ~base_path persisted (judgment exact J.Not_relevant))
      : A.candidate);
  ignore
    (delivered
       "consume before worker"
       (A.apply_judgment_and_deliver
          ~base_path
          ~keeper_name:"alpha"
          ~candidate_id:persisted.candidate_id
          ~judgment:(judgment exact J.Not_relevant))
      : A.candidate);
  (match
     ok
       "settle existing consumed"
       (process
          ~base_path
          ~prepare:(fun _ -> Alcotest.fail "consumed candidate invoked exact preparation")
          ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
            Alcotest.fail "consumed candidate invoked exact execution"))
   with
   | W.Candidate_already_consumed { candidate_id }
     when String.equal candidate_id persisted.candidate_id -> ()
   | _ -> Alcotest.fail "existing Consumed candidate did not settle without exact execution");
  match (load_one_partition ~base_path).state with
  | P.Settled _ -> ()
  | _ -> Alcotest.fail "existing Consumed partition was not Settled"
;;

let test_consumed_completed_crash_settles_without_duplicate_delivery () =
  with_temp_base "board-attention-worker-consumed-completed-crash" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create root before consumption"
       (P.ensure_roots
          ~base_path
          ~keeper_name:"alpha"
          [ persisted ])
      : int);
  let exact = provenance "consumed-completed-crash" in
  let completed_judgment = judgment exact J.Relevant in
  let consumed =
    delivered
      "consume Relevant candidate before crash"
      (A.apply_judgment_and_deliver
         ~base_path
         ~keeper_name:"alpha"
         ~candidate_id:persisted.candidate_id
         ~judgment:completed_judgment)
  in
  (match consumed.status with
   | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ } -> ()
   | A.Pending _ | A.Judged _ | A.Consumed _ | A.Judgment_failed _ ->
     Alcotest.fail "Relevant candidate was not durably Consumed");
  Alcotest.(check int)
    "one Relevant delivery before crash"
    1
    (relevant_delivery_count ~base_path ~candidate_id:persisted.candidate_id);
  let worker_epoch = P.Worker_epoch.generate () in
  let claim_target = load_one_partition ~base_path in
  let claimed =
    match
      ok
        "claim existing Consumed root"
        (P.claim_ready_exact
           ~now:3.0
           ~worker_epoch
           ~base_path
           ~keeper_name:"alpha"
           ~partition_id:claim_target.partition_id
           ~generation:claim_target.generation
         |> Result.map_error P.claim_error_to_string)
    with
    | Some partition -> partition
    | None -> Alcotest.fail "existing Consumed root was not claimable"
  in
  let item : P.completed_item =
    { candidate_id = persisted.candidate_id; judgment = completed_judgment }
  in
  let completed_transition : P.exact_transition =
    ok
      "persist Completed immediately before crash"
      (P.complete_existing_judgment
         ~now:4.0
         ~worker_epoch
         ~base_path
         ~partition:claimed
         ~item)
  in
  (match completed_transition.write_outcome with
   | P.Fsync_completed -> ()
   | P.Visible_sync_unconfirmed detail ->
     Alcotest.failf "crash fixture completion was not fsync-confirmed: %s" detail);
  (match (load_one_partition ~base_path).state with
   | P.Completed _ -> ()
   | _ -> Alcotest.fail "crash fixture did not retain Completed partition");
  (match ok "settle crash-replayed completion" (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()) with
   | W.Partition_settled { candidate_id; continuation_wake = None }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_settled _ ->
     Alcotest.fail "crash-replayed completion settled with unexpected continuation"
   | W.No_completed_partition ->
     Alcotest.fail "crash-replayed Completed partition was not found"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  Alcotest.(check int)
    "Consumed replay did not duplicate Relevant delivery"
    1
    (relevant_delivery_count ~base_path ~candidate_id:persisted.candidate_id);
  match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
  | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ }, P.Settled _ -> ()
  | _ -> Alcotest.fail "Consumed crash replay did not end in Settled"
;;

let test_process_recovery_claim_is_released_after_cancellation () =
  with_temp_base "board-attention-worker-recovery-lifecycle" @@ fun base_path ->
  let cancelled =
    try
      W.For_testing.with_process_recovery_claim
        ~base_path
        ~keeper_name:"alpha"
      (fun claimed ->
         Alcotest.(check bool) "first lifecycle acquired recovery" true claimed;
         raise (Eio.Cancel.Cancelled (Failure "injected lifecycle cancellation")))
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  Alcotest.(check bool) "lifecycle cancellation was reraised" true cancelled;
  let restarted_claim =
    W.For_testing.with_process_recovery_claim
      ~base_path
      ~keeper_name:"alpha"
      (fun claimed -> claimed)
  in
  Alcotest.(check bool)
    "same-process restart reacquired recovery"
    true
    restarted_claim
;;

let test_unexpected_exception_is_terminal_without_hot_retry () =
  with_temp_base "board-attention-worker-unexpected" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let calls = ref 0 in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr calls;
    raise (Failure "injected exact worker exception")
  in
  (match
     ok
       "unexpected worker failure"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Partition_blocked
       { candidate_id
       ; reason = P.Unexpected_worker_failure { detail; progress = None }
       }
     when String.equal candidate_id persisted.candidate_id
          && String.equal
               detail
               (Printexc.to_string (Failure "injected exact worker exception")) -> ()
   | _ -> Alcotest.fail "unexpected exception was not durably terminalized");
  (match
     ok
       "unexpected failure is not retried"
       (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
   with
   | W.Idle -> ()
   | _ -> Alcotest.fail "unexpected terminal failure became claimable");
  Alcotest.(check int) "one exceptional execution" 1 !calls
;;

(* On 2026-12-22 and 23 a ledger lock refused once left 13 roots [Blocked]
   and their candidates [Pending], and no restart after it moved them. A
   restart now gives such a candidate its judgment, and the Keeper gets it
   once. *)
let test_a_restart_judges_a_blocked_root_and_delivers_it_once () =
  with_temp_base "board-attention-worker-blocked-restart" @@ fun base_path ->
  let persisted = record ~base_path (candidate ~id:"candidate-blocked-restart" ()) in
  let run label execute =
    ok label (process ~base_path ~prepare:(fun candidate -> Ok candidate) ~execute)
  in
  (match
     run "drain with a failing record" (fun ~before_visit:_ ~on_advance:_ _ ->
       stopped E.Flow_bookkeeping_failed)
   with
   | W.Partition_blocked { candidate_id; _ } ->
     Alcotest.(check string) "the blocked candidate" persisted.candidate_id candidate_id
   | _ -> Alcotest.fail "the record failure did not block the root");
  Alcotest.(check int)
    "a restart releases the root"
    1
    (ok
       "restart"
       (P.recover_for_process_start ~now:4.0 ~base_path ~keeper_name:"alpha"));
  let exact = provenance "after-restart" in
  (match
     run "drain after the restart" (fun ~before_visit ~on_advance:_ _ ->
       walk_recorded "bind after the restart" (before_visit (P.Http_visit exact));
       Ok (judgment exact J.Relevant))
   with
   | W.Judgment_completed { candidate_id; _ } ->
     Alcotest.(check string) "the judged candidate" persisted.candidate_id candidate_id
   | _ -> Alcotest.fail "the released root was not judged");
  let settle label =
    ok label (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ())
  in
  (match settle "owner settlement" with
   | W.Partition_settled _ -> ()
   | W.No_completed_partition | W.Completed_partitions_held _ ->
     Alcotest.fail "the judgment after the restart was not settled");
  (match settle "second owner settlement" with
   | W.No_completed_partition -> ()
   | W.Partition_settled _ | W.Completed_partitions_held _ ->
     Alcotest.fail "the judgment was settled twice");
  Alcotest.(check int)
    "the Keeper gets the judgment once"
    1
    (relevant_delivery_count ~base_path ~candidate_id:persisted.candidate_id)
;;

let suites =
  [ ( "restarts and cancellation"
    , [ Alcotest.test_case
            "restart returns a cut bound run to Ready"
            `Quick
            test_restart_returns_a_cut_bound_run_to_ready
      ; Alcotest.test_case
            "completion failure preserves bound provenance"
            `Quick
            test_completion_failure_preserves_bound_provenance
      ; Alcotest.test_case
            "flow replay blocks Unbound without retry"
            `Quick
            test_flow_already_started_blocks_unbound_without_hot_retry
      ; Alcotest.test_case
            "Bound cancellation is prompt and process-recoverable"
            `Quick
            test_bound_cancellation_is_prompt_and_process_recoverable
      ; Alcotest.test_case
            "Released cancellation returns Ready on process recovery"
            `Quick
            test_released_cancellation_is_prompt_and_process_recoverable
      ; Alcotest.test_case
            "Unbound cancellation waits for process-start recovery"
            `Quick
            test_unbound_cancellation_waits_for_process_start_recovery
      ; Alcotest.test_case
            "terminal root does not strand Ready sibling"
            `Quick
            test_terminal_root_does_not_strand_ready_sibling
      ; Alcotest.test_case
            "Completed startup replays owner wake"
            `Quick
            test_completed_startup_replays_owner_wake
      ; Alcotest.test_case
            "existing Judged skips exact flow"
            `Quick
            test_existing_judgment_skips_exact_flow
      ; Alcotest.test_case
            "existing Consumed skips exact flow and settles"
            `Quick
            test_existing_consumed_skips_exact_flow_and_settles
      ; Alcotest.test_case
            "Consumed Completed crash settles without duplicate delivery"
            `Quick
            test_consumed_completed_crash_settles_without_duplicate_delivery
      ; Alcotest.test_case
            "process recovery claim releases after cancellation"
            `Quick
            test_process_recovery_claim_is_released_after_cancellation
      ; Alcotest.test_case
            "unexpected exception is terminal"
            `Quick
            test_unexpected_exception_is_terminal_without_hot_retry
      ; Alcotest.test_case
            "a restart judges a blocked root and delivers it once"
            `Quick
            test_a_restart_judges_a_blocked_root_and_delivers_it_once
      ] )
  ]
