open Test_keeper_board_attention_worker_fixture

module A = Masc.Keeper_board_attention_candidate
module E = Masc.Keeper_board_attention_exact_flow

module J = Masc.Keeper_board_attention_judgment
module P = Masc.Keeper_board_attention_partition
module W = Masc.Keeper_board_attention_worker
module Wake = Masc.Keeper_board_attention_worker_wake

let test_worker_exact_callback_integration_and_owner_settlement () =
  with_temp_base "board-attention-worker-callback-chain" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  let first = provenance "first" in
  let second_slot = P.Http_slot { slot_id = "slot-second" } in
  let third = provenance "third" in
  let third_slot = P.Http_slot { slot_id = third.slot_id } in
  let callbacks = ref [] in
  let observed_time = ref 3.0 in
  let execute ~before_visit ~on_advance _candidate =
    walk_recorded "bind first" (before_visit (P.Http_visit first));
    (match (load_one_partition ~base_path).state with
     | P.Running { progress = P.Bound (P.Http_visit durable); _ }
       when same_provenance durable first -> ()
     | _ -> Alcotest.fail "first callback did not durably bind its visit");
    callbacks := !callbacks @ [ "bind-first" ];
    walk_recorded
      "record the move after the first slot failed"
      (on_advance ~left:(P.Http_slot { slot_id = first.slot_id }) ~next:second_slot);
    (match (load_one_partition ~base_path).state with
     | P.Running
         { progress = P.Advancing { last_bound = Some (P.Http_visit durable); next }; _ }
       when same_provenance durable first && next = second_slot -> ()
     | _ -> Alcotest.fail "the move did not retain the failed visit");
    callbacks := !callbacks @ [ "advance-first" ];
    walk_recorded
      "record the move after the second slot was rejected before dispatch"
      (on_advance ~left:second_slot ~next:third_slot);
    (match (load_one_partition ~base_path).state with
     | P.Running
         { progress = P.Advancing { last_bound = Some (P.Http_visit durable); next }; _ }
       when same_provenance durable first && next = third_slot -> ()
     | _ -> Alcotest.fail "a slot rejected before dispatch replaced the last bound visit");
    callbacks := !callbacks @ [ "advance-rejected" ];
    walk_recorded "bind third" (before_visit (P.Http_visit third));
    (match (load_one_partition ~base_path).state with
     | P.Running { progress = P.Bound (P.Http_visit durable); _ }
       when same_provenance durable third -> ()
     | _ -> Alcotest.fail "third callback did not durably bind its visit");
    callbacks := !callbacks @ [ "bind-third" ];
    observed_time := 9.0;
    (* Relevant, not Not_relevant: task-1666 makes the worker settle a
       Not_relevant completion immediately (no owner turn), which would
       collapse the mid-test Pending assertion below before it can observe
       the callback-chain's intermediate Completed state. The callback
       sequence under test here is orthogonal to the verdict; a dedicated
       test (test_a_not_relevant_judgment_settles_without_an_owner_turn)
       covers the Not_relevant direct-settle path. *)
    Ok (judgment third J.Relevant)
  in
  (match
     ok
       "worker callback integration"
       (process_at
          ~base_path
          ~now:(fun () -> !observed_time)
          ~prepare:(fun candidate -> Ok candidate)
          ~execute)
   with
   | W.Judgment_completed { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Judgment_completed _
   | W.Idle
   | W.Contended _
   | W.Rescan_later _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "worker exact callback chain did not complete");
  Alcotest.(check (list string))
    "durable callback order"
    [ "bind-first"; "advance-first"; "advance-rejected"; "bind-third" ]
    !callbacks;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending { last_delivery_failure = Some _ }
   | A.Judged _
   | A.Consumed _
   | A.Judgment_failed _ ->
     Alcotest.fail "background worker crossed the owner settlement boundary");
  (match load_one_partition ~base_path with
   | { state = P.Completed { item = { judgment = observed; _ }; completed_at }; _ } ->
     Alcotest.(check string) "selected opaque slot" third.slot_id observed.slot_id;
     Alcotest.(check (float 0.0)) "completion observes post-execution time" 9.0 completed_at
   | _ -> Alcotest.fail "callback chain did not persist Completed");
  (match ok "owner settlement" (W.settle_completed_snapshot ~base_path ~keeper_name:"alpha" ()) with
   | W.Partition_settled { candidate_id; _ }
     when String.equal candidate_id persisted.candidate_id -> ()
   | W.Partition_settled _ -> Alcotest.fail "a different candidate was settled"
   | W.No_completed_partition -> Alcotest.fail "completed judgment was not settled"
   | W.Completed_partitions_held _ ->
     Alcotest.fail "the completed judgment was held behind another judgment");
  match (load_one_candidate ~base_path).status, (load_one_partition ~base_path).state with
  | A.Consumed { resolution = A.Judged_and_delivered { delivery = A.Enqueued_to_keeper_lane; _ }; _ }, P.Settled _ -> ()
  | _ -> Alcotest.fail "owner settlement did not consume and settle the judgment"
;;

(* The partition ledger's lock file has permissions that every transaction
   refuses, so the drain fails before it can claim. After the repair the same
   candidate reaches preparation: the failed drain left it as it was. *)
let test_storage_error_before_claim_leaves_the_candidate_for_the_next_drain () =
  with_temp_base "board-attention-worker-storage-error" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let lock_path =
    Fs_compat.private_jsonl_lock_path (P.path ~base_path ~keeper_name:"alpha")
  in
  Fs_compat.mkdir_p (P.directory ~base_path);
  Unix.close (Unix.openfile lock_path [ Unix.O_CREAT; Unix.O_WRONLY; Unix.O_CLOEXEC ] 0o600);
  Unix.chmod lock_path 0o644;
  let prepared = ref 0 in
  let drain () =
    W.For_testing.drain_available_typed
      ~yield:ignore
      ~now:(fun () -> 3.0)
      ~worker_epoch:(P.Worker_epoch.generate ())
      ~base_path
      ~keeper_name:"alpha"
      ~prepare:(fun _candidate ->
        incr prepared;
        Error E.Network_unavailable)
      ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
        Alcotest.fail "a drain without a claim reached execution")
  in
  (match drain () with
   | Error (W.For_testing.Pre_claim_ledger_failed _) -> ()
   | Error (W.For_testing.Pre_claim_setup_unavailable _) ->
     Alcotest.fail "the drain passed the refused ledger"
   | Error (W.For_testing.Durable_drain_failed detail) ->
     Alcotest.failf "a storage error before the claim would stop the worker: %s" detail
   | Ok
       ( W.Drained _ | W.Retry_later _ | W.Lane_deferred _
       | W.Awaiting_registry_fence _ | W.Failure_delivery_waiting _ ) ->
     Alcotest.fail "the drain hid a storage error");
  Alcotest.(check int) "nothing was prepared" 0 !prepared;
  Unix.chmod lock_path 0o600;
  (match drain () with
   | Error (W.For_testing.Pre_claim_setup_unavailable E.Network_unavailable) -> ()
   | Error error -> Alcotest.fail (W.For_testing.drain_error_to_string error)
   | Ok _ -> Alcotest.fail "the refused setup was reported as a drain");
  Alcotest.(check int) "the candidate reached preparation" 1 !prepared
;;

let test_setup_error_stops_before_claim_without_hot_retry () =
  with_temp_base "board-attention-worker-setup-error" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let calls = ref 0 in
  let yields = ref 0 in
  let prepare _candidate =
    incr calls;
    Error E.Network_unavailable
  in
  (match
     W.For_testing.drain_available_typed
       ~yield:(fun () -> incr yields)
       ~now:(fun () -> 3.0)
       ~worker_epoch:(P.Worker_epoch.generate ())
       ~base_path
       ~keeper_name:"alpha"
       ~prepare
       ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
         Alcotest.fail "setup error reached execution")
   with
   | Error (W.For_testing.Pre_claim_setup_unavailable E.Network_unavailable as err) ->
     Alcotest.(check string)
       "typed setup failure renders with pre-claim detail"
       "Board attention exact setup unavailable before claim: network context unavailable"
       (W.For_testing.drain_error_to_string err)
   | Error
       ( W.For_testing.Pre_claim_setup_unavailable _
       | W.For_testing.Pre_claim_ledger_failed _
       | W.For_testing.Durable_drain_failed _ ) ->
     Alcotest.fail "unexpected drain_error variant on pre-claim Network_unavailable"
   | Ok
       ( W.Drained _ | W.Retry_later _ | W.Lane_deferred _
       | W.Awaiting_registry_fence _ | W.Failure_delivery_waiting _ ) ->
     Alcotest.fail "setup-unavailable drain returned normally");
  Alcotest.(check int) "one setup attempt" 1 !calls;
  Alcotest.(check int) "setup failure did not yield into a retry" 0 !yields;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending { last_delivery_failure = Some _ }
   | A.Judged _
   | A.Consumed _
   | A.Judgment_failed _ ->
     Alcotest.fail "setup failure changed the Pending candidate");
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "setup failure claimed or terminalized the partition"
;;

(* A runtime configuration write refuses registry readers while it holds the
   fence. The drain parks on that refusal instead of failing the worker, and
   leaves the candidate and its partition for the wake the fence's end sends. *)
let test_registry_fence_parks_drain_before_claim () =
  with_temp_base "board-attention-worker-registry-fence" @@ fun base_path ->
  ignore (record ~base_path (candidate ()) : A.candidate);
  let calls = ref 0 in
  let prepare _candidate =
    incr calls;
    Error E.Registry_fenced
  in
  (match
     W.For_testing.drain_available
       ~yield:(fun () -> ())
       ~now:(fun () -> 3.0)
       ~worker_epoch:(P.Worker_epoch.generate ())
       ~base_path
       ~keeper_name:"alpha"
       ~prepare
       ~execute:(fun ~before_visit:_ ~on_advance:_ _ ->
         Alcotest.fail "fenced setup reached execution")
   with
   | Ok (W.Awaiting_registry_fence { progress = { judgments = 0; steps = 0 } }) -> ()
   | Ok
       ( W.Awaiting_registry_fence _ | W.Drained _ | W.Retry_later _
       | W.Lane_deferred _ | W.Failure_delivery_waiting _ ) ->
     Alcotest.fail "fenced setup did not park the drain on the fence"
   | Error detail -> Alcotest.failf "fenced setup stopped the worker: %s" detail);
  Alcotest.(check int) "one setup attempt" 1 !calls;
  (match (load_one_candidate ~base_path).status with
   | A.Pending { last_delivery_failure = None } -> ()
   | A.Pending { last_delivery_failure = Some _ }
   | A.Judged _
   | A.Consumed _
   | A.Judgment_failed _ ->
     Alcotest.fail "fenced setup changed the Pending candidate");
  match (load_one_partition ~base_path).state with
  | P.Ready -> ()
  | _ -> Alcotest.fail "fenced setup claimed or terminalized the partition"
;;

let test_claim_generation_change_discards_without_sibling_selection () =
  with_temp_base "board-attention-worker-claim-retry-bound" @@ fun base_path ->
  let candidates =
    List.init 4 (fun index ->
      record
        ~base_path
        (candidate
           ~id:(Printf.sprintf "candidate-claim-conflict-%d" index)
           ~recorded_at:(float_of_int index)
           ()))
  in
  let competitor = P.Worker_epoch.generate () in
  let prepare_calls = ref 0 in
  let prepare candidate =
    incr prepare_calls;
    let partition =
      ok "load prepared claim target" (P.load ~base_path ~keeper_name:"alpha")
      |> List.find_opt (fun (partition : P.t) ->
        String.equal partition.candidate_id candidate.A.candidate_id)
    in
    let partition =
      match partition with
      | Some partition -> partition
      | None -> Alcotest.fail "prepared claim target disappeared"
    in
    (match
       ok
         "competitor wins prepared target"
         (P.claim_ready_exact
            ~now:10.0
            ~worker_epoch:competitor
            ~base_path
            ~keeper_name:"alpha"
            ~partition_id:partition.partition_id
            ~generation:partition.generation
          |> Result.map_error P.claim_error_to_string)
     with
     | Some _ -> ()
     | None -> Alcotest.fail "competitor did not win prepared target");
    Ok candidate
  in
  let execute_calls = ref 0 in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr execute_calls;
    Alcotest.fail "claim retry exhaustion dispatched a prepared attempt"
  in
  (match
     ok
       "bounded prepare and claim conflicts"
       (W.For_testing.process_next
          ~now:(fun () -> 10.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare
          ~execute)
   with
   | W.Rescan_later _ -> ()
   | W.Idle
   | W.Contended _ ->
     Alcotest.fail "changed generation reported quiescent or same-generation contention"
   | W.Judgment_completed _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "claim retry exhaustion produced a terminal step");
  Alcotest.(check int) "selected target is prepared once" 1 !prepare_calls;
  Alcotest.(check int) "no prepared attempt was dispatched" 0 !execute_calls;
  let running, ready =
    ok "classify roots after retry exhaustion" (P.load ~base_path ~keeper_name:"alpha")
    |> List.fold_left
         (fun (running, ready) (partition : P.t) ->
            match partition.state with
            | P.Running { progress = P.Unbound; _ } -> running + 1, ready
            | P.Ready -> running, ready + 1
            | P.Running _
            | P.Completed _
            | P.Settled _
            | P.Failed _
            | P.Blocked _ -> running, ready)
         (0, 0)
  in
  Alcotest.(check int) "only the competing worker claimed a target" 1 running;
  Alcotest.(check int) "all siblings remain Ready" 3 ready;
  Alcotest.(check int) "all candidates remain present" 4 (List.length candidates)
;;

(* Only a claim that wrote nothing may be repeated. A claim that may be
   written keeps the plain detail, and the worker stops on it. *)
let test_only_an_unwritten_claim_is_a_pre_claim_error () =
  Eio_main.run @@ fun _env ->
  with_temp_base "board-attention-worker-claim-error" @@ fun base_path ->
  ignore
    (record ~base_path (candidate ~id:"candidate-claim-error" ~recorded_at:1.0 ())
     : A.candidate);
  let step claim_error =
    W.For_testing.process_next_with_claim_ready_exact
      ~claim_ready_exact:(fun ~now:_ ~worker_epoch:_ ~base_path:_ ~keeper_name:_
                            ~partition_id:_ ~generation:_ -> Error claim_error)
      ~now:(fun () -> 10.0)
      ~worker_epoch:(P.Worker_epoch.generate ())
      ~base_path
      ~keeper_name:"alpha"
      ~prepare:(fun candidate -> Ok candidate)
      ~execute:(fun ~before_visit:_ ~on_advance:_ _candidate ->
        Alcotest.fail "a failed claim dispatched a judgment")
  in
  let check_error label expected claim_error =
    match step claim_error with
    | Ok _ -> Alcotest.failf "%s: the claim error was lost" label
    | Error detail ->
      Alcotest.(check string)
        label
        (W.For_testing.drain_error_to_string expected)
        detail
  in
  check_error
    "nothing was written"
    (W.For_testing.Pre_claim_ledger_failed "refused")
    (P.Claim_not_written "refused");
  check_error
    "the claim may be written"
    (W.For_testing.Durable_drain_failed "unsettled")
    (P.Claim_may_be_written "unsettled")
;;

let test_exact_claim_retry_exhaustion_has_no_self_wake () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  with_temp_base "board-attention-worker-exact-claim-exhaustion" @@ fun base_path ->
  List.iter
    (fun index ->
       ignore
         (record
            ~base_path
            (candidate
               ~id:(Printf.sprintf "candidate-exact-claim-%d" index)
               ~recorded_at:(float_of_int index)
               ())
          : A.candidate))
    [ 0; 1 ];
  let registration =
    ok "register exact claim wake" (Wake.register ~sw ~base_path ~keeper_name:"alpha")
  in
  let prepare_calls = ref 0 in
  let claim_calls = ref 0 in
  let execute_calls = ref 0 in
  let selected : (string * P.Generation.t) option ref = ref None in
  let claim_ready_exact
        ~now:_
        ~worker_epoch:_
        ~base_path:_
        ~keeper_name:_
        ~partition_id
        ~generation
    =
    incr claim_calls;
    (match !selected with
     | None -> selected := Some (partition_id, generation)
     | Some (expected_id, expected_generation) ->
       Alcotest.(check string) "retry keeps partition id" expected_id partition_id;
       Alcotest.(check bool)
         "retry keeps partition generation"
         true
         (P.Generation.equal expected_generation generation));
    Ok None
  in
  let prepare candidate =
    incr prepare_calls;
    Ok candidate
  in
  let execute ~before_visit:_ ~on_advance:_ _candidate =
    incr execute_calls;
    Alcotest.fail "exhausted exact claim dispatched a prepared attempt"
  in
  (match
     ok
       "exhaust exact claim conflicts"
       (W.For_testing.process_next_with_claim_ready_exact
          ~claim_ready_exact
          ~now:(fun () -> 10.0)
          ~worker_epoch:(P.Worker_epoch.generate ())
          ~base_path
          ~keeper_name:"alpha"
          ~prepare
          ~execute)
   with
   | W.Contended contention ->
     (match !selected with
      | Some (partition_id, generation) ->
        Alcotest.(check string)
          "contention retains Keeper"
          "alpha"
          contention.keeper_name;
        Alcotest.(check string)
          "contention retains partition"
          partition_id
          contention.partition_id;
        Alcotest.(check bool)
          "contention retains generation"
          true
          (P.Generation.equal generation contention.generation)
      | None -> Alcotest.fail "exact claim contention lost its selected target")
   | W.Idle
   | W.Rescan_later _
   | W.Judgment_completed _
   | W.Candidate_already_consumed _
   | W.Judgment_deferred _
   | W.Partition_blocked _
   | W.Partition_failed _
   | W.Registry_fenced ->
     Alcotest.fail "exact claim exhaustion reported quiescent or terminal");
  Alcotest.(check int) "one prepared target" 1 !prepare_calls;
  Alcotest.(check int) "initial claim plus two retries" 3 !claim_calls;
  Alcotest.(check int) "no exact dispatch" 0 !execute_calls;
  let ready =
    ok "load roots after exact claim exhaustion" (P.load ~base_path ~keeper_name:"alpha")
    |> List.fold_left
         (fun count (partition : P.t) ->
            match partition.state with
            | P.Ready -> count + 1
            | P.Running _
            | P.Completed _
            | P.Settled _
            | P.Failed _
            | P.Blocked _ -> count)
         0
  in
  Alcotest.(check int) "no sibling was claimed" 2 ready;
  (match ok "probe pending self wake" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Signaled -> ()
   | Wake.Coalesced ->
     Alcotest.fail "claim exhaustion enqueued an immediate self wake"
   | Wake.Not_registered -> Alcotest.fail "claim exhaustion lost wake registration");
  Wake.unregister registration
;;

let test_contention_rearm_is_delayed_and_deduplicated () =
  with_temp_base "board-attention-worker-contention-rearm" @@ fun base_path ->
  let persisted = record ~base_path (candidate ()) in
  ignore
    (ok
       "create contention root"
       (P.ensure_roots ~base_path ~keeper_name:"alpha" [ persisted ])
     : int);
  let partition = load_one_partition ~base_path in
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = partition.partition_id
    ; generation = partition.generation
    }
  in
  let tasks : (unit -> unit) list ref = ref [] in
  let sleeps = ref [] in
  let requests = ref 0 in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun delay -> sleeps := !sleeps @ [ delay ])
      ~request:(fun () ->
        incr requests;
        Ok Wake.Signaled)
      ()
  in
  let schedule () =
    W.For_testing.schedule_contention_rearm scheduler contention
  in
  let take_task () =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "contention rearm task cardinality drifted"
  in
  let first_delay =
    match schedule () with
    | W.Rearm_scheduled { delay_s } -> delay_s
    | W.Rearm_deduplicated _ -> Alcotest.fail "first contention was deduplicated"
  in
  (match schedule () with
   | W.Rearm_deduplicated { delay_s } ->
     Alcotest.(check (float 0.0))
       "duplicate retains pending delay"
       first_delay
       delay_s
   | W.Rearm_scheduled _ -> Alcotest.fail "duplicate contention forked another rearm");
  Alcotest.(check int) "one structured delayed task" 1 (List.length !tasks);
  Alcotest.(check int) "no immediate wake" 0 !requests;
  Alcotest.(check int) "delay has not run" 0 (List.length !sleeps);
  take_task () ();
  Alcotest.(check (float 0.0))
    "base bounded delay"
    first_delay
    (List.hd !sleeps);
  Alcotest.(check int) "one delayed wake" 1 !requests;
  let second_delay =
    match schedule () with
    | W.Rearm_scheduled { delay_s } -> delay_s
    | W.Rearm_deduplicated _ ->
      Alcotest.fail "fired rearm did not preserve retry history"
  in
  Alcotest.(check bool)
    "persistent contention backs off below 20Hz"
    true
    (second_delay > first_delay);
  take_task () ();
  let capped_delay = ref second_delay in
  for _attempt = 1 to 10 do
    (match schedule () with
     | W.Rearm_scheduled { delay_s } -> capped_delay := delay_s
     | W.Rearm_deduplicated _ ->
       Alcotest.fail "sequential persistent retry was deduplicated");
    take_task () ()
  done;
  Alcotest.(check (float 0.0001)) "backoff caps conservatively" 5.0 !capped_delay;
  Alcotest.(check bool)
    "every contention delay is capped"
    true
    (List.for_all (fun delay -> delay <= 5.0) !sleeps);
  let requests_before_reset = !requests in
  (match schedule () with
   | W.Rearm_scheduled _ -> ()
   | W.Rearm_deduplicated _ ->
     Alcotest.fail "reset fixture did not schedule a ticket");
  W.For_testing.reset_contention_rearms scheduler ~keep:None;
  take_task () ();
  Alcotest.(check int)
    "reset suppresses stale ticket wake"
    requests_before_reset
    !requests;
  match schedule () with
  | W.Rearm_scheduled { delay_s } ->
    Alcotest.(check (float 0.0001))
      "reset removes generation retry history"
      0.05
      delay_s
  | W.Rearm_deduplicated _ ->
    Alcotest.fail "reset retained a stale pending ticket"
;;

let test_rescan_later_reaches_delayed_run_rearm () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-old-selection"
    ; generation = P.Generation.initial
    }
  in
  let process_calls = ref 0 in
  let yields = ref 0 in
  let outcome =
    ok
      "drain changed selection"
      (W.For_testing.drain_available_with_process
         ~waiting:None
         ~yield:(fun () -> incr yields)
         ~process:(fun () ->
           incr process_calls;
           Ok (W.Rescan_later contention)))
  in
  (match outcome with
   | W.Retry_later
       { contention = observed
       ; reason = W.Selected_generation_changed
       ; progress = _
       } ->
     Alcotest.(check string)
       "rescan retains old partition"
       contention.partition_id
       observed.partition_id;
     Alcotest.(check bool)
       "rescan retains old generation"
       true
       (P.Generation.equal contention.generation observed.generation)
   | W.Drained _
   | W.Lane_deferred _
   | W.Awaiting_registry_fence _
   | W.Failure_delivery_waiting _
   | W.Retry_later { reason = W.Exact_claim_contended; _ } ->
     Alcotest.fail "changed selection did not reach typed delayed rescan");
  Alcotest.(check int) "no same-turn rescan" 1 !process_calls;
  Alcotest.(check int) "rescan did not yield into sibling claim" 0 !yields;
  let tasks = ref [] in
  let requests = ref 0 in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := task :: !tasks)
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        incr requests;
        Ok Wake.Signaled)
      ()
  in
  (match W.For_testing.apply_drain_rearm scheduler outcome with
   | Some (W.Rearm_scheduled _) -> ()
   | Some (W.Rearm_deduplicated _) | None ->
     Alcotest.fail "run owner did not schedule the typed rescan");
  Alcotest.(check int) "one delayed rescan fiber" 1 (List.length !tasks);
  Alcotest.(check int) "rescan is not an immediate wake" 0 !requests
;;

let test_contention_wake_error_schedules_next_backoff () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-wake-error"
    ; generation = P.Generation.initial
    }
  in
  let tasks = ref [] in
  let request_calls = ref 0 in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        incr request_calls;
        Error "injected wake delivery failure")
      ()
  in
  ignore
    (W.For_testing.schedule_contention_rearm scheduler contention
     : W.rearm_schedule);
  let first_task =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "wake-error fixture task drifted"
  in
  first_task ();
  Alcotest.(check int) "one failed typed wake delivery" 1 !request_calls;
  Alcotest.(check int) "delivery error scheduled one retry" 1 (List.length !tasks);
  match W.For_testing.schedule_contention_rearm scheduler contention with
  | W.Rearm_deduplicated { delay_s } ->
    Alcotest.(check (float 0.0001))
      "delivery retry uses next backoff"
      0.1
      delay_s
  | W.Rearm_scheduled _ ->
    Alcotest.fail "delivery error left no pending retry ticket"
;;

let test_contention_wake_callback_is_outside_scheduler_lock () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-reentrant-wake"
    ; generation = P.Generation.initial
    }
  in
  let tasks = ref [] in
  let scheduler_ref : W.For_testing.rearm_scheduler option ref = ref None in
  let reentrant_schedule = ref None in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        let scheduler =
          match !scheduler_ref with
          | Some scheduler -> scheduler
          | None -> Alcotest.fail "reentrant scheduler was not installed"
        in
        reentrant_schedule :=
          Some
            (W.For_testing.schedule_contention_rearm
               scheduler
               contention);
        Ok Wake.Signaled)
      ()
  in
  scheduler_ref := Some scheduler;
  ignore
    (W.For_testing.schedule_contention_rearm scheduler contention
     : W.rearm_schedule);
  let first_task =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "reentrant fixture task drifted"
  in
  first_task ();
  (match !reentrant_schedule with
   | Some (W.Rearm_deduplicated { delay_s }) ->
     Alcotest.(check (float 0.0001))
       "inflight ticket deduplicates reentrant schedule"
       0.05
       delay_s
   | Some (W.Rearm_scheduled _) | None ->
     Alcotest.fail "wake callback did not observe the inflight ticket");
  Alcotest.(check int) "reentrant callback queued no duplicate task" 0 (List.length !tasks)
;;

let test_reset_during_wake_error_suppresses_old_generation_rearm () =
  let contention : W.contention =
    { keeper_name = "alpha"
    ; partition_id = "partition-reset-during-wake"
    ; generation = P.Generation.initial
    }
  in
  let tasks = ref [] in
  let request_calls = ref 0 in
  let scheduler_ref : W.For_testing.rearm_scheduler option ref = ref None in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [ task ])
      ~sleep:(fun _delay -> ())
      ~request:(fun () ->
        incr request_calls;
        let scheduler =
          match !scheduler_ref with
          | Some scheduler -> scheduler
          | None -> Alcotest.fail "reset-race scheduler was not installed"
        in
        W.For_testing.reset_contention_rearms scheduler ~keep:None;
        Error "injected wake error after reset")
      ()
  in
  scheduler_ref := Some scheduler;
  ignore
    (W.For_testing.schedule_contention_rearm scheduler contention
     : W.rearm_schedule);
  let first_task =
    match !tasks with
    | [ task ] ->
      tasks := [];
      task
    | [] | _ :: _ :: _ -> Alcotest.fail "reset-race fixture task drifted"
  in
  first_task ();
  Alcotest.(check int) "one reset-raced wake delivery" 1 !request_calls;
  Alcotest.(check int)
    "reset prevents old generation ticket resurrection"
    0
    (List.length !tasks)
;;

let rearm_contention partition_id : W.contention =
  { keeper_name = "alpha"; partition_id; generation = P.Generation.initial }
;;

let take_rearm_task tasks =
  match !tasks with
  | task :: rest -> tasks := rest; task
  | [] -> Alcotest.fail "expected a queued contention rearm"
;;

let check_rearm_scheduled label expected = function
  | W.Rearm_scheduled { delay_s } ->
    Alcotest.(check (float 0.0001)) label expected delay_s
  | W.Rearm_deduplicated _ -> Alcotest.fail (label ^ ": unexpectedly deduplicated")
;;

let check_rearm_deduplicated label expected = function
  | W.Rearm_deduplicated { delay_s } ->
    Alcotest.(check (float 0.0001)) label expected delay_s
  | W.Rearm_scheduled _ -> Alcotest.fail (label ^ ": forked a duplicate")
;;

let test_reset_and_recreate_during_wake_preserves_new_ticket () =
  List.iter
    (fun old_result ->
      let contention = rearm_contention "partition-recreated-during-wake" in
      let tasks = ref [] in
      let requests = ref 0 in
      let during_request = ref (fun () -> ()) in
      let scheduler =
        W.For_testing.make_contention_rearm_scheduler
          ~fork:(fun task -> tasks := !tasks @ [task])
          ~sleep:(fun _ -> ())
          ~request:(fun () ->
            incr requests;
            if !requests = 1 then (!during_request (); old_result)
            else Ok Wake.Signaled)
          ()
      in
      let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
      during_request := (fun () ->
        W.For_testing.reset_contention_rearms scheduler ~keep:None;
        schedule () |> check_rearm_scheduled "same key starts fresh after reset" 0.05);
      schedule () |> check_rearm_scheduled "initial wake" 0.05;
      take_rearm_task tasks ();
      Alcotest.(check int) "old completion adds no retry" 1 (List.length !tasks);
      schedule () |> check_rearm_deduplicated "replacement remains pending" 0.05;
      take_rearm_task tasks ();
      Alcotest.(check int) "only the replacement makes the next request" 2 !requests;
      Alcotest.(check int) "replacement completes without extra task" 0 (List.length !tasks);
      schedule () |> check_rearm_scheduled "replacement retains its own history" 0.1)
    [Error "old request failed after reset"; Ok Wake.Signaled]
;;

let test_contention_fork_failure_retains_history_and_rejects_old_callback () =
  let contention = rearm_contention "partition-fork-failure" in
  let tasks = ref [] in
  let fail_fork = ref true in
  let requests = ref 0 in
  let failure = Failure "injected fork failure" in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task ->
        (* Retain the callback to exercise a late invocation after fork failed. *)
        tasks := !tasks @ [task];
        if !fail_fork then (fail_fork := false; raise failure))
      ~sleep:(fun _ -> ())
      ~request:(fun () -> incr requests; Ok Wake.Signaled)
      ()
  in
  let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
  Alcotest.check_raises "fork exception propagates" failure
    (fun () -> ignore (schedule () : W.rearm_schedule));
  Alcotest.(check int) "failed fork sent no wake" 0 !requests;
  schedule () |> check_rearm_scheduled "fork failure retains delay history" 0.1;
  take_rearm_task tasks ();
  Alcotest.(check int) "failed fork's old callback cannot deliver" 0 !requests;
  schedule () |> check_rearm_deduplicated "old callback leaves replacement alone" 0.1;
  take_rearm_task tasks ();
  Alcotest.(check int) "new reservation delivers once" 1 !requests;
  Alcotest.(check int) "no unowned retry" 0 (List.length !tasks)
;;

let test_contention_sleep_failure_preserves_history_and_new_reservation () =
  let contention = rearm_contention "partition-sleep-failure" in
  let tasks = ref [] in
  let requests = ref 0 in
  (* This is an injected exception, not evidence of native switch cancellation. *)
  let cancellation = Eio.Cancel.Cancelled (Failure "injected rearm sleep cancellation") in
  let sleep_failure = ref (Some cancellation) in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> tasks := !tasks @ [task])
      ~sleep:(fun _ ->
        match !sleep_failure with
        | Some exn -> sleep_failure := None; raise exn
        | None -> ())
      ~request:(fun () -> incr requests; Ok Wake.Signaled)
      ()
  in
  let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
  schedule () |> check_rearm_scheduled "initial sleep" 0.05;
  let cancelled_task = take_rearm_task tasks in
  Alcotest.check_raises "sleep cancellation propagates" cancellation cancelled_task;
  Alcotest.(check int) "cancelled sleep sent no wake" 0 !requests;
  schedule () |> check_rearm_scheduled "sleep cancellation retains history" 0.1;
  W.For_testing.reset_contention_rearms scheduler ~keep:None;
  schedule () |> check_rearm_scheduled "reset starts the replacement history" 0.05;
  let stale_failure = Failure "injected stale sleep failure" in
  sleep_failure := Some stale_failure;
  (* Revisit the first callback: a counter rewound by reset would let its
     cancellation clear the new key's first reservation. *)
  Alcotest.check_raises "old sleep failure propagates" stale_failure cancelled_task;
  schedule () |> check_rearm_deduplicated "old cancellation cannot clear a new ticket" 0.05;
  Alcotest.(check int) "stale cancellation sent no wake" 0 !requests;
  take_rearm_task tasks ();
  Alcotest.(check int) "reset also invalidates the later queued callback" 0 !requests;
  take_rearm_task tasks ();
  Alcotest.(check int) "new ticket survives stale cancellation" 1 !requests;
  Alcotest.(check int) "no extra task after recovery" 0 (List.length !tasks)
;;

let test_contention_successful_wake_outcomes_release_ticket () =
  List.iter
    (fun wake ->
      let contention = rearm_contention "partition-successful-wake" in
      let tasks = ref [] in
      let requests = ref 0 in
      let scheduler =
        W.For_testing.make_contention_rearm_scheduler
          ~fork:(fun task -> tasks := !tasks @ [task])
          ~sleep:(fun _ -> ())
          ~request:(fun () -> incr requests; Ok wake)
          ()
      in
      let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
      schedule () |> check_rearm_scheduled "initial successful wake" 0.05;
      take_rearm_task tasks ();
      Alcotest.(check int) "successful wake has no automatic retry" 0 (List.length !tasks);
      schedule () |> check_rearm_scheduled "success releases ticket and retains history" 0.1;
      take_rearm_task tasks ();
      Alcotest.(check int) "explicit schedules each request once" 2 !requests;
      Alcotest.(check int) "second success also has no retry" 0 (List.length !tasks))
    [Wake.Coalesced; Wake.Not_registered]
;;

let test_contention_raised_request_keeps_inflight_until_reset () =
  let contention = rearm_contention "partition-raised-request" in
  let requests = ref 0 in
  let failure = Failure "injected raised request" in
  let scheduler =
    W.For_testing.make_contention_rearm_scheduler
      ~fork:(fun task -> task ())
      ~sleep:(fun _ -> ())
      ~request:(fun () -> incr requests; raise failure)
      ()
  in
  let schedule () = W.For_testing.schedule_contention_rearm scheduler contention in
  Alcotest.check_raises "eager fork propagates request exception" failure
    (fun () -> ignore (schedule () : W.rearm_schedule));
  schedule () |> check_rearm_deduplicated "fork cleanup does not clear Inflight" 0.05;
  Alcotest.(check int) "raised request is not retried" 1 !requests;
  W.For_testing.reset_contention_rearms scheduler ~keep:None;
  Alcotest.check_raises "reset admits a fresh request" failure
    (fun () -> ignore (schedule () : W.rearm_schedule));
  Alcotest.(check int) "reset is the explicit release of the failed request" 2 !requests
;;

let test_cross_domain_wake_is_coalesced_and_rearmed () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  with_temp_base "board-attention-worker-wake" @@ fun base_path ->
  (match ok "unregistered request" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Not_registered -> ()
   | Wake.Signaled | Wake.Coalesced -> Alcotest.fail "unregistered wake was accepted");
  let registration =
    ok "register worker wake" (Wake.register ~sw ~base_path ~keeper_name:"alpha")
  in
  (match
     W.run
       ~sw
       ~clock:(Eio.Stdenv.clock env)
       ~net:None
       ~base_path
       ~keeper_name:"alpha"
   with
   | Error { stage = W.Registration; _ } -> ()
   | Error fatal ->
     Alcotest.failf
       "duplicate registration returned the wrong fatal stage: %s"
       (W.fatal_error_to_string fatal)
   | Ok () -> Alcotest.fail "duplicate registration returned normally");
  let first =
    Domain.spawn (fun () -> Wake.request ~base_path ~keeper_name:"alpha")
    |> Domain.join
    |> ok "cross-domain wake"
  in
  (match first with
   | Wake.Signaled -> ()
   | Wake.Coalesced | Wake.Not_registered -> Alcotest.fail "first wake was not signaled");
  (match ok "coalesced wake" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Coalesced -> ()
   | Wake.Signaled | Wake.Not_registered -> Alcotest.fail "pending wake did not coalesce");
  (match Wake.await registration with
   | Wake.Wake -> ()
   | Wake.Registration_closed -> Alcotest.fail "live registration closed");
  (match ok "rearmed wake" (Wake.request ~base_path ~keeper_name:"alpha") with
   | Wake.Signaled -> ()
   | Wake.Coalesced | Wake.Not_registered ->
     Alcotest.fail "consumed wake did not rearm");
  Wake.unregister registration;
  match ok "explicit unregister" (Wake.request ~base_path ~keeper_name:"alpha") with
  | Wake.Not_registered -> ()
  | Wake.Signaled | Wake.Coalesced ->
    Alcotest.fail "worker lifetime left a stale wake registration"
;;

let meta_fixture ~paused =
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "alpha"; "trace_id", `String "trace-alpha" ])
    |> Result.get_ok
  in
  { meta with Masc.Keeper_meta_contract.paused }
;;

(* Issue #25452: the heartbeat Board path refuses to act for a paused Keeper,
   so the worker must skip the whole wake for the same meta. A meta the worker
   cannot see is skipped too, never read as "not paused". *)
let test_wake_admission_follows_keeper_pause () =
  let admission = W.For_testing.wake_admission_of_meta_read in
  let is_admitted = function
    | W.Wake_admitted -> true
    | W.Wake_skipped
        (W.Keeper_paused | W.Keeper_meta_absent | W.Keeper_meta_read_failed _) ->
      false
  in
  Alcotest.(check bool)
    "active keeper drains"
    true
    (is_admitted (admission (Ok (Some (meta_fixture ~paused:false)))));
  (match admission (Ok (Some (meta_fixture ~paused:true))) with
   | W.Wake_skipped W.Keeper_paused -> ()
   | W.Wake_admitted
   | W.Wake_skipped (W.Keeper_meta_absent | W.Keeper_meta_read_failed _) ->
     Alcotest.fail "paused keeper must skip the wake as Keeper_paused");
  (match admission (Ok None) with
   | W.Wake_skipped W.Keeper_meta_absent -> ()
   | W.Wake_admitted
   | W.Wake_skipped (W.Keeper_paused | W.Keeper_meta_read_failed _) ->
     Alcotest.fail "absent meta must skip the wake as Keeper_meta_absent");
  match admission (Error "unreadable") with
  | W.Wake_skipped (W.Keeper_meta_read_failed detail) ->
    Alcotest.(check string) "read failure keeps its detail" "unreadable" detail
  | W.Wake_admitted | W.Wake_skipped (W.Keeper_paused | W.Keeper_meta_absent) ->
    Alcotest.fail "meta read failure must skip the wake with its detail"
;;

let suites =
  [ ( "claims and wakes"
    , [ Alcotest.test_case
            "callback conversion, advancement, completion, settlement"
            `Quick
            test_worker_exact_callback_integration_and_owner_settlement
      ; Alcotest.test_case
            "a storage error before a claim leaves the candidate for the next drain"
            `Quick
            test_storage_error_before_claim_leaves_the_candidate_for_the_next_drain
      ; Alcotest.test_case
            "setup error stops before claim"
            `Quick
            test_setup_error_stops_before_claim_without_hot_retry
      ; Alcotest.test_case
            "registry fence parks the drain before claim"
            `Quick
            test_registry_fence_parks_drain_before_claim
      ; Alcotest.test_case
            "claim generation change discards without sibling selection"
            `Quick
            test_claim_generation_change_discards_without_sibling_selection
      ; Alcotest.test_case
            "only an unwritten claim is a pre-claim error"
            `Quick
            test_only_an_unwritten_claim_is_a_pre_claim_error
      ; Alcotest.test_case
            "exact claim retry exhaustion has no self wake"
            `Quick
            test_exact_claim_retry_exhaustion_has_no_self_wake
      ; Alcotest.test_case
            "contention rearm is delayed and deduplicated"
            `Quick
            test_contention_rearm_is_delayed_and_deduplicated
      ; Alcotest.test_case
            "changed selection reaches delayed run rearm"
            `Quick
            test_rescan_later_reaches_delayed_run_rearm
      ; Alcotest.test_case
            "wake error schedules next contention backoff"
            `Quick
            test_contention_wake_error_schedules_next_backoff
      ; Alcotest.test_case
            "wake callback runs outside scheduler lock"
            `Quick
            test_contention_wake_callback_is_outside_scheduler_lock
      ; Alcotest.test_case
            "reset during wake error suppresses old generation rearm"
            `Quick
            test_reset_during_wake_error_suppresses_old_generation_rearm
      ; Alcotest.test_case
            "same-key replacement survives an old wake completion"
            `Quick
            test_reset_and_recreate_during_wake_preserves_new_ticket
      ; Alcotest.test_case
            "fork failure retains history and rejects an old callback"
            `Quick
            test_contention_fork_failure_retains_history_and_rejects_old_callback
      ; Alcotest.test_case
            "sleep failure preserves history and a new reservation"
            `Quick
            test_contention_sleep_failure_preserves_history_and_new_reservation
      ; Alcotest.test_case
            "successful wake outcomes release the contention ticket"
            `Quick
            test_contention_successful_wake_outcomes_release_ticket
      ; Alcotest.test_case
            "raised request stays inflight until reset"
            `Quick
            test_contention_raised_request_keeps_inflight_until_reset
      ; Alcotest.test_case
            "cross-domain wake coalesces and rearms"
            `Quick
            test_cross_domain_wake_is_coalesced_and_rearmed
      ; Alcotest.test_case
            "wake admission follows keeper pause"
            `Quick
            test_wake_admission_follows_keeper_pause
      ] )
  ]
