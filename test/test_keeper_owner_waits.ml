open Alcotest
open Masc
open Test_keeper_owner_fixture

module Owner_registry = Keeper_owner_registry
module Chat_operation = Keeper_owner.Chat_operation

let test_cooling_retry_rearms_earliest ~earlier_added_second () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let ready = ref false in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let resumed, resolve_resumed = Eio.Promise.create () in
  let executor ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation = claim () |> owner_ok |> Option.get in
    let observed = Keeper_owner.direct_runtime_retry owner
      ~operation_id:operation.Chat_operation.operation_id |> owner_ok |> Option.get in
    Keeper_owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id ~observed |> owner_ok;
    Eio.Promise.resolve resolve_resumed (operation.operation_id, Eio.Time.now clock);
    Keeper_operation_runner.Operation_succeeded {outcome_ref="earliest-retry-completed"}
  in
  let owner = start_owner_with_executor_ready ~now:(fun () -> Eio.Time.now clock)
    ~operation_ready:(fun ~keeper_name:_ -> !ready) ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_executor:(Some executor) ~keeper_name:"earliest-retry"
    ~initial_meta:(Some (make_meta "earliest-retry")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let interval = Env_config_keeper.KeeperKeepalive.sleep_chunk_sec () in
  let earlier = interval /. 4. and later = interval *. 2. in
  let first = operation_id "kmsg-earliest-first" and second = operation_id "kmsg-earliest-second" in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "earliest-retry" |> Result.get_ok)
    ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "earliest retry checkpoint") |> Result.get_ok in
  let defer operation_id deadline =
    Keeper_owner.submit_operation owner ~operation_id ~source:operation_source
      ~input:(operation_input "preserve this retry") |> owner_ok |> ignore;
    let claimed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
    check bool "fixture claims its own original input" true
      (Chat_operation.Operation_id.equal operation_id claimed.operation_id);
    let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some deadline)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
    Keeper_owner.defer_direct_runtime_retry owner ~operation_id
      ~execution_digest:claimed.execution_digest ~continuation |> owner_ok |> ignore
  in
  defer first (if earlier_added_second then later else earlier);
  defer second (if earlier_added_second then earlier else later);
  ready := true;
  Eio_mock.Clock.advance clock;
  let actual, at = Eio.Time.with_timeout_exn env#clock 2. (fun () -> Eio.Promise.await resumed) in
  let expected = if earlier_added_second then second else first in
  Printf.printf "retry_wake earlier_added_second=%b due=%.6f resumed=%.6f operation=%s\n%!"
    earlier_added_second earlier at (Chat_operation.Operation_id.to_string actual);
  check bool "earliest original input starts" true (Chat_operation.Operation_id.equal expected actual);
  check (float 0.) "wakes exactly at earliest deadline in controlled clock" earlier at
;;

let test_input_writer_is_bound_to_child_and_predecessor () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let meta = make_meta "input-writer" in
  let owner = start_owner ~sw
      ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
      ~keeper_name:meta.name ~initial_meta:(Some meta) |> owner_ok in
  let trace_id = meta.runtime.trace_id in
  let checkpoint bytes = Keeper_checkpoint_ref.of_persisted ~trace_id ~turn_count:0
      ~sha256:(Agent_core_sha256.digest_string bytes) |> function
    | Ok reference -> reference | Error _ -> fail "checkpoint identity" in
  let refused label = function
    | Error (Keeper_owner_error.Operation_rejected (Keeper_chat_operation_store.Invalid_input _)) -> ()
    | Ok _ | Error _ -> fail label in
  refused "idle caller captured a writer" (Keeper_owner.begin_input_checkpoint owner ~trace_id);
  let started, start = Eio.Promise.create () in
  let release, release_child = Eio.Promise.create () in
  let finished, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let result = Keeper_owner.run_autonomous_turn owner (fun () ->
      Eio.Promise.resolve start ();
      Eio.Promise.await release) in
    Eio.Promise.resolve finish result);
  Eio.Promise.await started;
  refused "outside fiber borrowed the active child's writer"
    (Keeper_owner.begin_input_checkpoint owner ~trace_id);
  Eio.Promise.resolve release_child ();
  (match Eio.Promise.await finished with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "isolated child did not finish");
  let leaked = ref None in
  (match Keeper_owner.run_autonomous_turn owner (fun () ->
     let writer = Keeper_owner.begin_input_checkpoint owner ~trace_id |> owner_ok in
     let stale = Keeper_owner.begin_input_checkpoint owner ~trace_id |> owner_ok in
     let writer = Keeper_owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "wait") |> owner_ok in
     leaked := Some writer;
     refused "same child reused an old predecessor"
       (Keeper_owner.advance_autonomous_input_checkpoint owner ~writer:stale ~checkpoint:(checkpoint "stale"));
     refused "autonomous writer borrowed direct lane authority"
       (Keeper_owner.advance_direct_input_checkpoint owner ~writer ~operation_id:(operation_id "unowned")
         ~execution_digest:"unowned" ~call_id:"unowned" ~observed:(checkpoint "wait") ~checkpoint:(checkpoint "wrong lane"));
     ignore (Keeper_owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "consumed") |> owner_ok)) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "autonomous writer did not execute");
  let writer = Option.get !leaked in
  refused "outside caller reused a former child"
    (Keeper_owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "after child"));
  (match Keeper_owner.run_autonomous_turn owner (fun () ->
     refused "new child borrowed an old token"
       (Keeper_owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "new child"));
     let current = Keeper_owner.begin_input_checkpoint owner ~trace_id |> owner_ok in
     check bool "new child observes consumed evidence" true
       (Option.equal Keeper_checkpoint_ref.equal (Some (checkpoint "consumed"))
         (Keeper_owner.input_checkpoint_reference current))) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "second child did not execute");
  (match Keeper_owner.run_maintenance_if_idle owner (fun () ->
     refused "maintenance captured an input writer" (Keeper_owner.begin_input_checkpoint owner ~trace_id)) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _) | Error _ -> fail "maintenance did not execute");
  ignore (Keeper_owner.begin_stopping owner |> owner_ok)
;;

let test_owner_preparation_wait_and_explicit_retry ?(generic_failure=false)
    ?(retry_readback_failure=false) ?retry_fault fault () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let id = operation_id "kmsg-preparation-owner" in
  let other = operation_id "kmsg-preparation-independent" in
  let queued = operation_id "kmsg-preparation-queued-during-wait" in
  let input = operation_input "Original request with original authority" in
  let owner_p, owner_resolver = Eio.Promise.create () in
  let blocked, blocked_resolver = Eio.Promise.create () in
  let independent, independent_resolver = Eio.Promise.create () in
  let independent_started, independent_started_resolver = Eio.Promise.create () in
  let release_independent, release_independent_resolver = Eio.Promise.create () in
  let queued_finished, queued_finished_resolver = Eio.Promise.create () in
  let finished, finished_resolver = Eio.Promise.create () in
  let attempts = ref 0 in
  let scope = Keeper_execution_scope_id.direct_operation id in
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh scope) |> Result.get_ok in
  let checkpoint = Keeper_semantic_execution.Official_client
      {client_kind=Codex;runtime_id="codex.owner";session_id="owned-session";turn_id="owned-turn";
       tool_surface_sha256=Agent_core_sha256.digest_string "owned tools";frame} in
  let failure = Keeper_internal_error.guidance_preparation_unavailable
      ~field:"keeper.test_guidance" "missing managed asset" in
  let check_original owner =
    let current = Keeper_owner.exact_operation owner id |> owner_ok |> Option.get in
    check bool "Owner retains exact original input" true (current.input=Some input);
    check bool "Owner retains exact checkpoint" true
      (Option.equal Keeper_semantic_execution.equal_gate_checkpoint (Some checkpoint)
        (Keeper_owner.direct_checkpoint owner ~operation_id:id |> owner_ok)) in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    if Chat_operation.Operation_id.equal id operation.operation_id then (
      incr attempts;
      match !attempts with
      | 1 ->
        Keeper_owner.defer_direct_checkpoint owner ~operation_id:id ~execution_digest:operation.execution_digest
          ~checkpoint |> owner_ok |> ignore;
        Keeper_operation_runner.Operation_deferred
      | 2 ->
        check_original owner;
        Keeper_owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
        let generic_config = Agent_core.Error.Config
            (Agent_core.Error.InvalidConfig {field="unrelated";detail="not a preparation witness"}) in
        (match Keeper_owner.wait_direct_preparation owner ~operation_id:id
            ~execution_digest:operation.execution_digest ~observed:checkpoint ~failure:generic_config with
         | Error _ -> () | Ok _ -> fail "generic Config error gained preparation retry authority");
        if generic_failure then
          Keeper_operation_runner.Operation_failed {kind=Chat_operation.Turn_exception;
            detail=Agent_core.Error.to_string generic_config;issue = None; outcome_ref=None}
        else (
        Option.iter Keeper_chat_operation_store.For_testing.fail_next_commit fault;
        let retained = Keeper_owner.wait_direct_preparation owner ~operation_id:id
            ~execution_digest:operation.execution_digest ~observed:checkpoint ~failure in
        (match fault,retained with
         | Some Keeper_chat_operation_store.For_testing.Fail_before_commit, Error _ -> ()
         | _,result -> result |> owner_ok |> ignore);
        let operation_state () =
          Keeper_owner.exact_operation owner id |> Result.map_error Keeper_owner_error.error_to_string
          |> fun result -> Result.bind result (function Some operation -> Ok operation.Chat_operation.state
            | None -> Error "original operation disappeared") in
        let pending_continuation () =
          Keeper_owner.direct_checkpoint owner ~operation_id:id |> Result.map_error Keeper_owner_error.error_to_string
          |> Result.map (Option.map (function
              | Keeper_semantic_execution.Official_client checkpoint -> Keeper_direct_gate_continuation.Bound_official_client checkpoint
              | Agent_core checkpoint -> Bound_checkpoint checkpoint)) in
        (* This is the real stream projection that used to turn the rolled-back
           preparation wait into Keeper_operation_runner.Operation_failed and erase original input. *)
        Server_keeper_chat_operation_runner.operation_execution_of_outcome
          ~operation_state ~pending_continuation
          ~outcome:(Server_keeper_chat_turn.Failed
            {kind=Turn_failed;detail="typed preparation could not commit its wait"
            ;issue=Keeper_chat_notice.unspecified;turn_ref=None})
          ~delivery:(Error "preparation failed"))
      | 3 ->
        let preceding = Keeper_owner.exact_operation owner queued |> owner_ok |> Option.get in
        check bool "waiting input completes before the preparation retry" true
          (match preceding.state with
           | Chat_operation.Succeeded _ -> true
           | Chat_operation.Queued | Chat_operation.Running _ | Chat_operation.Failed _ | Chat_operation.Cancelled _ -> false);
        check_original owner;
        Keeper_owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
        Keeper_owner.enter_direct_preparation owner ~operation_id:id ~execution_digest:operation.execution_digest |> owner_ok;
        Keeper_operation_runner.Operation_succeeded {outcome_ref="original resumed once"}
      | _ -> fail "preparation wait automatically retried")
    else if Chat_operation.Operation_id.equal other operation.operation_id then (
      check_original owner;
      Eio.Promise.resolve independent_started_resolver ();
      Eio.Promise.await release_independent;
      Keeper_operation_runner.Operation_succeeded {outcome_ref="independent finished"})
    else (
      check bool "input admitted during preparation wait claims first" true
        (Chat_operation.Operation_id.equal queued operation.operation_id);
      check int "preparation retry has not overtaken waiting input" 2 !attempts;
      check_original owner;
      Keeper_operation_runner.Operation_succeeded {outcome_ref="queued input finished"}) in
  let path = Filename.temp_file "keeper-owner-preparation-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    Keeper_chat_operation_store.For_testing.clear_preparation_retry_read_fault ();
    if Sys.file_exists path then Unix.unlink path);
  let owner = Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 42.) ~keeper_name:"preparation-owner"
      ~initial_meta:(Some (make_meta "preparation-owner"))
      ~operation_runner:(Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true);execute;
        on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution:_ ->
          match claimed_operation_id with
          | Some current when Chat_operation.Operation_id.equal current id ->
            if !attempts=2 then Eio.Promise.resolve blocked_resolver ()
            else if !attempts=3 then Eio.Promise.resolve finished_resolver ()
          | Some current when Chat_operation.Operation_id.equal current other -> Eio.Promise.resolve independent_resolver ()
          | Some current when Chat_operation.Operation_id.equal current queued -> Eio.Promise.resolve queued_finished_resolver ()
          | Some _ | None -> ()); on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled}) |> owner_ok in
  Eio.Promise.resolve owner_resolver owner;
  Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source ~input |> owner_ok |> ignore;
  Eio.Promise.await blocked;
  if generic_failure then (
    check bool "generic Config settlement has no preparation wait" true
      (Option.is_none (Keeper_owner.direct_preparation_wait owner ~operation_id:id |> owner_ok));
    let terminal = Keeper_owner.exact_operation owner id |> owner_ok |> Option.get in
    check string "generic failure follows its terminal path" "failed" (Chat_operation.state_to_string terminal.state);
    check bool "terminal generic failure releases original input" true (Option.is_none terminal.input);
    (match Keeper_owner.retry_direct_preparation owner ~operation_id:id
        ~expected_revision:0L ~execution_digest:terminal.execution_digest with
     | Error _ -> () | Ok _ -> fail "generic failure acquired preparation retry authority");
    check int "generic failure was never automatically dispatched again" 2 !attempts;
    Keeper_owner.begin_stopping owner |> owner_ok |> ignore)
  else (
  let waiting = Keeper_owner.direct_preparation_wait owner ~operation_id:id |> owner_ok |> Option.get in
  check int "no automatic retry after child settlement" 2 !attempts;
  check_original owner;
  Keeper_owner.submit_operation owner ~operation_id:other ~source:operation_source
    ~input:(operation_input "Independent steering") |> owner_ok |> ignore;
  Eio.Promise.await independent_started;
  Keeper_owner.submit_operation owner ~operation_id:queued ~source:operation_source
    ~input:(operation_input "Input admitted before preparation retry") |> owner_ok |> ignore;
  check int "new admission does not retry blocked operation" 2 !attempts;
  (* An injected retry fault fences the Owner store, and the Owner reopens it
     only while no chat child runs (Keeper_owner.chat_child_in_flight). A
     fault variant therefore frees the slot before it fails the retry. A
     variant without a fault holds the slot, so the retried operation and the
     waiting input become claimable together and the order is observable. *)
  let holds_slot_through_retry = Option.is_none retry_fault in
  if not holds_slot_through_retry then (
    Eio.Promise.resolve release_independent_resolver ();
    Eio.Promise.await independent;
    Eio.Promise.await queued_finished);
  (match Keeper_owner.retry_direct_preparation owner ~operation_id:id
      ~expected_revision:(Int64.pred waiting.revision) ~execution_digest:waiting.execution_digest with
   | Error _ -> () | Ok _ -> fail "stale retry was admitted");
  Option.iter Keeper_chat_operation_store.For_testing.fail_next_commit retry_fault;
  if retry_readback_failure then Keeper_chat_operation_store.For_testing.fail_next_preparation_retry_read ();
  let retried = Keeper_owner.retry_direct_preparation owner ~operation_id:id
      ~expected_revision:waiting.revision ~execution_digest:waiting.execution_digest in
  (match retry_fault,retry_readback_failure,retried with
   | Some Keeper_chat_operation_store.For_testing.Fail_before_commit, _, Error _ ->
     check bool "retry rollback keeps exact wait" true
       (Keeper_owner.direct_preparation_wait owner ~operation_id:id |> owner_ok = Some waiting);
     Keeper_owner.wake_operation_drain owner |> owner_ok;
     check_original owner;
     check int "retry rollback cannot dispatch" 2 !attempts;
     Keeper_owner.retry_direct_preparation owner ~operation_id:id
       ~expected_revision:waiting.revision ~execution_digest:waiting.execution_digest |> owner_ok |> ignore
   | Some Keeper_chat_operation_store.For_testing.Fail_after_commit, true, Error (Keeper_owner_error.Store_unavailable _ as error) ->
     check bool "public store failure preserves unknown acceptance" true
       (Keeper_chat_public_error.pre_acceptance
         (Keeper_chat_public_error.of_command_error (Owner_registry.Command_rejected error))
        = Keeper_chat_public_error.Acceptance_unknown);
     check int "unconfirmed response did not start another child" 2 !attempts;
     check_original owner;
     check bool "the committed retry exposes no second preparation wait" true
       (Option.is_none (Keeper_owner.direct_preparation_wait owner ~operation_id:id |> owner_ok));
     (match Keeper_owner.retry_direct_preparation owner ~operation_id:id
         ~expected_revision:waiting.revision ~execution_digest:waiting.execution_digest with
      | Error _ -> () | Ok _ -> fail "uncertainty authorized a fresh stale retry");
     Keeper_owner.wake_operation_drain owner |> owner_ok
   | _,_,result -> result |> owner_ok |> ignore);
  if holds_slot_through_retry then Eio.Promise.resolve release_independent_resolver ();
  Eio.Promise.await independent;
  Eio.Promise.await queued_finished;
  Eio.Promise.await finished;
  check int "explicit retry runs original operation exactly once" 3 !attempts;
  let terminal = Keeper_owner.exact_operation owner id |> owner_ok |> Option.get in
  check bool "successful continuation releases original input" true (Option.is_none terminal.input);
  check string "original operation completes" "succeeded" (Chat_operation.state_to_string terminal.state);
  Keeper_owner.begin_stopping owner |> owner_ok |> ignore)
;;

(* A task that ended its turn on a background request is not claimed until the
   request's receipt arrives, even after the slot frees and the drain wakes. A
   notice for another request changes nothing. The notice for its own request
   makes it claimable and the Owner starts that claim. *)
let test_owner_receipt_wait_holds_the_claim_until_the_receipt_arrives () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let id = operation_id "kmsg-receipt-wait" in
  let other = operation_id "kmsg-receipt-independent" in
  let input = operation_input "Wait for a background request" in
  let request_id = "request-awaited" in
  let owner_p, owner_resolver = Eio.Promise.create () in
  let deferred, deferred_resolver = Eio.Promise.create () in
  let independent, independent_resolver = Eio.Promise.create () in
  let finished, finished_resolver = Eio.Promise.create () in
  let attempts = ref 0 in
  let scope = Keeper_execution_scope_id.direct_operation id in
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh scope) |> Result.get_ok in
  let checkpoint = Keeper_semantic_execution.Official_client
      {client_kind=Codex;runtime_id="codex.owner";session_id="receipt-session";turn_id="receipt-turn";
       tool_surface_sha256=Agent_core_sha256.digest_string "receipt tools";frame} in
  let wait = Keeper_semantic_execution.receipt_obligation ~request_id
      ~state:Keeper_semantic_execution.Pending |> Result.get_ok in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    if Chat_operation.Operation_id.equal id operation.operation_id then (
      incr attempts;
      match !attempts with
      | 1 ->
        Keeper_owner.defer_direct_checkpoint ~receipt_waits:[wait] owner ~operation_id:id
          ~execution_digest:operation.execution_digest ~checkpoint |> owner_ok |> ignore;
        Eio.Promise.resolve deferred_resolver ();
        Keeper_operation_runner.Operation_deferred
      | 2 ->
        Keeper_owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
        Keeper_owner.enter_direct_preparation owner ~operation_id:id
          ~execution_digest:operation.execution_digest |> owner_ok;
        Keeper_operation_runner.Operation_succeeded {outcome_ref="resumed after its receipt"}
      | _ -> fail "the waiting task was claimed again")
    else Keeper_operation_runner.Operation_succeeded {outcome_ref="independent finished"} in
  let path = Filename.temp_file "keeper-owner-receipt-wait-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () -> if Sys.file_exists path then Unix.unlink path);
  let owner = Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 42.) ~keeper_name:"receipt-wait-owner"
      ~initial_meta:(Some (make_meta "receipt-wait-owner"))
      ~operation_runner:(Some Keeper_operation_runner.{ready=(fun ~keeper_name:_ -> true);execute;
        on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution:_ ->
          match claimed_operation_id with
          | Some current when Chat_operation.Operation_id.equal current id ->
            if !attempts=2 then Eio.Promise.resolve finished_resolver ()
          | Some current when Chat_operation.Operation_id.equal current other ->
            Eio.Promise.resolve independent_resolver ()
          | Some _ | None -> ()); on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled}) |> owner_ok in
  Eio.Promise.resolve owner_resolver owner;
  Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source ~input |> owner_ok |> ignore;
  Eio.Promise.await deferred;
  Keeper_owner.wake_operation_drain owner |> owner_ok;
  Keeper_owner.submit_operation owner ~operation_id:other ~source:operation_source
    ~input:(operation_input "Independent steering") |> owner_ok |> ignore;
  Eio.Promise.await independent;
  check int "the slot freed and the drain woke, but the waiting task was not claimed" 1 !attempts;
  let unrelated = Keeper_owner.receipt_arrived owner ~request_id:"request-unrelated"
      ~resolution:Keeper_semantic_execution.Receipt_in_outbox |> owner_ok in
  check bool "a notice for another request finds no owner" true
    (unrelated = Keeper_chat_receipts.Receipt_without_owner);
  Keeper_owner.wake_operation_drain owner |> owner_ok;
  check int "and starts nothing" 1 !attempts;
  let arrived = Keeper_owner.receipt_arrived owner ~request_id
      ~resolution:Keeper_semantic_execution.Receipt_in_outbox |> owner_ok in
  check bool "the notice for its request resolves the entry" true
    (arrived = Keeper_chat_receipts.Receipt_resolved);
  Eio.Promise.await finished;
  check int "the Owner claimed the task once after the receipt arrived" 2 !attempts;
  let terminal = Keeper_owner.exact_operation owner id |> owner_ok |> Option.get in
  check string "the task completes" "succeeded" (Chat_operation.state_to_string terminal.state);
  let late = Keeper_owner.receipt_arrived owner ~request_id
      ~resolution:Keeper_semantic_execution.Receipt_in_outbox |> owner_ok in
  check bool "a notice after the task ended finds no owner" true
    (late = Keeper_chat_receipts.Receipt_without_owner);
  Keeper_owner.begin_stopping owner |> owner_ok |> ignore
;;

(* #53995: An uncaught exception inside one Keeper's owner or turn child fiber
   must be contained inside that Keeper's own [Eio.Switch.t] bulkhead. It must
   notify [on_bulkhead_fault] and close only that Keeper, never failing the
   shared pool switch or disrupting sibling Keepers. *)
let test_per_keeper_bulkhead_isolates_uncaught_fault () =
  Eio_main.run @@ fun _env ->
  let temp_dir = Filename.temp_dir "keeper-bulkhead-" "" in
  let faulty_faulted, mark_faulted = Eio.Promise.create () in
  let exception Simulated_keeper_crash in
  Eio.Switch.run (fun pool_sw ->
    let faulty =
      owner_ok
        (Keeper_owner.start_supervised
           ~on_bulkhead_fault:(fun owner exn ->
             Eio.Promise.resolve mark_faulted (owner, exn))
           ~stored_answer:(fun _ -> Keeper_operation_runner.Empty)
           ~sw:pool_sw
           ~base_path:temp_dir
           ~store:
             { replace = (fun _ -> raise Simulated_keeper_crash)
             ; remove = (fun _ -> Ok ())
             }
           ~operation_store_path:(Filename.concat temp_dir "faulty.sqlite3")
           ~session_root:(Filename.concat temp_dir "traces")
           ~now:(fun () -> 42.0)
           ~operation_runner:None
           ~keeper_name:"faulty-keeper"
           ~initial_meta:(Some (make_meta "faulty-keeper")))
    in
    let sibling =
      owner_ok
        (Keeper_owner.start_supervised
           ~on_bulkhead_fault:(fun _owner exn ->
             failf "sibling bulkhead unexpectedly faulted: %s" (Printexc.to_string exn))
           ~stored_answer:(fun _ -> Keeper_operation_runner.Empty)
           ~sw:pool_sw
           ~base_path:temp_dir
           ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
           ~operation_store_path:(Filename.concat temp_dir "sibling.sqlite3")
           ~session_root:(Filename.concat temp_dir "traces")
           ~now:(fun () -> 42.0)
           ~operation_runner:None
           ~keeper_name:"sibling-keeper"
           ~initial_meta:(Some (make_meta "sibling-keeper")))
    in
    (match Keeper_owner.apply_meta faulty (assign_task "trigger-crash") with
     | Error Keeper_owner_error.Owner_closed -> ()
     | Error other -> failf "expected Owner_closed after bulkhead fault, got %s" (Keeper_owner_error.error_to_string other)
     | Ok _ -> fail "faulty keeper unexpectedly succeeded");
    let faulted_owner, caught = Eio.Promise.await faulty_faulted in
    check bool "bulkhead observer received the exact faulted owner" true
      (faulted_owner == faulty);
    check bool "bulkhead observer saw the exact uncaught exception" true
      (caught = Simulated_keeper_crash);
    let sibling_meta =
      owner_ok (Keeper_owner.apply_meta sibling (assign_task "sibling-survives"))
    in
    check bool "sibling keeper remains healthy on the same pool switch" true
      (holds_fixture_task (Option.get sibling_meta));
    Keeper_owner.begin_stopping sibling |> owner_ok |> ignore)
;;

(* Registry-level bulkhead quarantine: quarantining a faulted owner removes only
   that exact owner, leaves sibling Keepers alive, and symmetrically blocks
   re-entry through both [ensure_in_pool] and [create_meta] with
   [Owner_unavailable] instead of looping restart<->quarantine. A stale owner
   handle cannot quarantine a healthy replacement owner. *)
let test_registry_quarantine_fences_faulted_owner_and_blocks_reentry () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "registry-quarantine-test"));
  let faulty_meta = make_meta "registry-faulty" in
  let sibling_meta = make_meta "registry-sibling" in
  Keeper_meta_store.replace_snapshot config faulty_meta |> Result.get_ok;
  Keeper_meta_store.replace_snapshot config sibling_meta |> Result.get_ok;
  Eio.Switch.run (fun sw ->
    (match
       Owner_registry.install_from_store
         ~sw
         ~operation_runner:None
         config
     with
     | Ok count -> check int "both owners installed" 2 count
     | Error err -> fail (Owner_registry.install_error_to_string err));
    let faulty_owner =
      match Owner_registry.get ~base_path ~keeper_name:faulty_meta.name with
      | Ok owner -> owner
      | Error err -> fail (Owner_registry.lookup_error_to_string err)
    in
    let sibling_owner =
      match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
      | Ok owner -> owner
      | Error err -> fail (Owner_registry.lookup_error_to_string err)
    in
    let exception Simulated_registry_fault in
    (* Wrong handle identity must NOT quarantine the sibling. *)
    Owner_registry.For_testing.quarantine_faulted_owner
      ~base_path
      ~keeper_name:sibling_meta.name
      faulty_owner
      Simulated_registry_fault;
    Eio.Fiber.yield ();
    Eio.Fiber.yield ();
    (match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
     | Ok current -> check bool "mismatched handle left sibling untouched" true (current == sibling_owner)
     | Error err -> fail (Owner_registry.lookup_error_to_string err));
    (* Exact handle identity quarantines ONLY faulty_owner. *)
    Owner_registry.For_testing.quarantine_faulted_owner
      ~base_path
      ~keeper_name:faulty_meta.name
      faulty_owner
      Simulated_registry_fault;
    Eio.Fiber.yield ();
    Eio.Fiber.yield ();
    (match Owner_registry.get ~base_path ~keeper_name:faulty_meta.name with
     | Error (Owner_registry.Owner_unavailable name) ->
       check string "faulted keeper is unavailable" faulty_meta.name name
     | Error err -> fail (Owner_registry.lookup_error_to_string err)
     | Ok _ -> fail "faulted keeper remained live in registry");
    (match Owner_registry.For_testing.ensure_in_pool ~base_path faulty_meta with
     | Error (Owner_registry.Owner_unavailable name) ->
       check string "ensure_in_pool refuses quarantined keeper symmetrically" faulty_meta.name name
     | Error err -> fail (Owner_registry.lookup_error_to_string err)
     | Ok _ -> fail "ensure_in_pool restarted a quarantined keeper");
    (match Owner_registry.create_meta ~base_path faulty_meta with
     | Error
         (Owner_registry.Command_lookup_failed
            (Owner_registry.Owner_unavailable name)) ->
       check string "create_meta refuses quarantined keeper symmetrically" faulty_meta.name name
     | Error err -> fail (Owner_registry.command_error_to_string err)
     | Ok _ -> fail "create_meta overwrote a quarantined keeper");
    (match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
     | Ok current -> check bool "sibling remains live after faulty quarantine" true (current == sibling_owner)
     | Error err -> fail (Owner_registry.lookup_error_to_string err));
    ignore (Owner_registry.begin_stopping_all ~base_path)))
;;

(* Red-Team P0-8: owner startup failure or bulkhead quarantine must NEVER
   poison [pool.owners_mu] for sibling Keepers, and [clear_unavailable] must
   unfence a quarantined keeper cleanly without restarting the server. *)
let test_registry_startup_failure_never_poisons_mutex_and_unavailable_recovers () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      ignore (Workspace.init config ~agent_name:(Some "registry-p08-test"));
      let sibling_meta = make_meta "p08-sibling" in
      let blocked_meta = make_meta "p08-blocked" in
      let recover_meta = make_meta "p08-recover" in
      Keeper_meta_store.replace_snapshot config sibling_meta |> Result.get_ok;
      Keeper_meta_store.replace_snapshot config recover_meta |> Result.get_ok;
      (* Block [p08-blocked]'s operation store directory with a regular file so
         [start_owner] fails during [ensure_in_pool]. *)
      let keepers_rt = Workspace.keepers_runtime_dir config in
      Fs_compat.mkdir_p keepers_rt;
      Fs_compat.save_file (Filename.concat keepers_rt blocked_meta.name) "not-a-dir";
      Eio.Switch.run (fun sw ->
        (match
           Owner_registry.install_from_store
             ~sw
             ~operation_runner:None
             config
         with
         | Ok count -> check int "two healthy owners installed" 2 count
         | Error err -> fail (Owner_registry.install_error_to_string err));
        let sibling_owner =
          match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
          | Ok owner -> owner
          | Error err -> fail (Owner_registry.lookup_error_to_string err)
        in
        let recover_owner =
          match Owner_registry.get ~base_path ~keeper_name:recover_meta.name with
          | Ok owner -> owner
          | Error err -> fail (Owner_registry.lookup_error_to_string err)
        in
        (* Failed startup for [p08-blocked] must return typed Error and leave
           [pool.owners_mu] unpoisoned for sibling lookups. *)
        (match Owner_registry.For_testing.ensure_in_pool ~base_path blocked_meta with
         | Error (Owner_registry.Owner_initialization_failed _) -> ()
         | Error err -> fail (Owner_registry.lookup_error_to_string err)
         | Ok _ -> fail "expected Owner_initialization_failed for file-blocked dir");
        (match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
         | Ok current ->
           check bool "sibling lookup succeeds (owners_mu not poisoned)" true
             (current == sibling_owner)
         | Error err -> fail (Owner_registry.lookup_error_to_string err));
        (* Quarantine [p08-recover], verify unavailable, then clear_unavailable
           and verify it cleanly restarts without server restart! *)
        let exception Simulated_p08_fault in
        Owner_registry.For_testing.quarantine_faulted_owner
          ~base_path
          ~keeper_name:recover_meta.name
          recover_owner
          Simulated_p08_fault;
        Eio.Fiber.yield ();
        Eio.Fiber.yield ();
        (match Owner_registry.get ~base_path ~keeper_name:recover_meta.name with
         | Error (Owner_registry.Owner_unavailable _) -> ()
         | Error err -> fail (Owner_registry.lookup_error_to_string err)
         | Ok _ -> fail "expected Owner_unavailable after quarantine");
        (match Owner_registry.clear_unavailable ~base_path ~keeper_name:recover_meta.name with
         | Ok cleared -> check bool "unavailable fence cleared" true cleared
         | Error err -> fail (Owner_registry.lookup_error_to_string err));
        (match Owner_registry.clear_unavailable ~base_path ~keeper_name:recover_meta.name with
         | Ok cleared -> check bool "second clear is idempotent false" false cleared
         | Error err -> fail (Owner_registry.lookup_error_to_string err));
        (match Owner_registry.For_testing.ensure_in_pool ~base_path recover_meta with
         | Ok restarted ->
           check bool "restarted owner is a fresh handle" true (restarted != recover_owner)
         | Error err ->
           fail ("ensure_in_pool failed after clear_unavailable: "
                 ^ Owner_registry.lookup_error_to_string err));
        (* Cancelled starter with concurrent waiter must NEVER deadlock pool.starting
           or leave resolver unresolved, and a subsequent ensure_in_pool must succeed. *)
        let race_meta = make_meta "p08-cancel-race" in
        Keeper_meta_store.replace_snapshot config race_meta |> Result.get_ok;
        let waiter_result = ref None in
        let waiter_done = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () ->
          let res = Owner_registry.For_testing.ensure_in_pool ~base_path race_meta in
          waiter_result := Some res;
          Eio.Promise.resolve (snd waiter_done) ());
        (try
           Eio.Fiber.first
             (fun () ->
                ignore
                  (Owner_registry.For_testing.ensure_in_pool ~base_path race_meta
                   : (Keeper_owner.t, Owner_registry.lookup_error) result))
             (fun () -> Eio.Fiber.yield ())
         with
         | Eio.Cancel.Cancelled _ -> ());
        Eio.Promise.await (fst waiter_done);
        check bool "concurrent waiter resolved without deadlocking" true
          (Option.is_some !waiter_result);
        (match Owner_registry.For_testing.ensure_in_pool ~base_path race_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after starter cancellation race: "
                 ^ Owner_registry.lookup_error_to_string err));
        (* Explicit sub-switch failure cancelling starter with a concurrent waiter
           on the outer switch must still clean pool.starting and resolve the
           waiter cleanly, even if rollback encounters cancellation. *)
        let abort_meta = make_meta "p08-starter-abort" in
        Keeper_meta_store.replace_snapshot config abort_meta |> Result.get_ok;
        let abort_waiter_done = Eio.Promise.create () in
        let abort_waiter_res = ref None in
        Eio.Fiber.fork ~sw (fun () ->
          let res = Owner_registry.For_testing.ensure_in_pool ~base_path abort_meta in
          abort_waiter_res := Some res;
          Eio.Promise.resolve (snd abort_waiter_done) ());
        (let exception Abort_starter in
         try
           Eio.Switch.run (fun starter_sw ->
             Eio.Fiber.fork ~sw:starter_sw (fun () ->
               ignore
                 (Owner_registry.For_testing.ensure_in_pool ~base_path abort_meta
                  : (Keeper_owner.t, Owner_registry.lookup_error) result));
             Eio.Switch.fail starter_sw Abort_starter)
         with
         | Abort_starter -> ());
        Eio.Promise.await (fst abort_waiter_done);
        check bool "waiter wakes cleanly after starter sub-switch abort" true
          (Option.is_some !abort_waiter_res);
        (match Owner_registry.For_testing.ensure_in_pool ~base_path abort_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after starter sub-switch abort: "
                 ^ Owner_registry.lookup_error_to_string err));
        (* Red-Team Round 4 P2-1: if [record_failed_operations] raises an
           exception or encounters cancellation inside [start_owner], the newly
           started [Keeper_owner.t] MUST be stopped immediately (zero ghost
           actor left on [pool.sw]) and subsequent startup must succeed. *)
        let rec_fail_meta = make_meta "p08-record-fail" in
        Keeper_meta_store.replace_snapshot config rec_fail_meta |> Result.get_ok;
        let captured_exn_owner = ref None in
        let exception Simulated_record_failed_ops in
        (match
           Owner_registry.For_testing.with_record_failed_operations_hook
             (fun ~keeper_name owner ->
                if String.equal keeper_name rec_fail_meta.name
                then (
                  captured_exn_owner := Some owner;
                  raise Simulated_record_failed_ops))
             (fun () -> Owner_registry.For_testing.ensure_in_pool ~base_path rec_fail_meta)
         with
         | Error (Owner_registry.Owner_initialization_failed _) -> ()
         | Error err ->
           fail ("expected Owner_initialization_failed, got "
                 ^ Owner_registry.lookup_error_to_string err)
         | Ok _ -> fail "expected ensure_in_pool to fail when record_failed_operations raises");
        (match !captured_exn_owner with
         | None -> fail "record_failed_operations hook did not run"
         | Some ghost ->
           check bool "started owner marked stopping after record_failed_operations exn" true
             (Keeper_owner.projection ghost).Keeper_owner_reducer.stopping;
           (match Keeper_owner.run_autonomous_turn ghost (fun () -> ()) with
            | Error Keeper_owner_error.Owner_stopping -> ()
            | Error err ->
              fail ("expected Owner_stopping after record_failed_operations exn, got "
                    ^ Keeper_owner_error.error_to_string err)
            | Ok _ -> fail "started owner leaked alive on pool.sw after exception"));
        (match Owner_registry.For_testing.ensure_in_pool ~base_path rec_fail_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after record_failed_operations exn cleanup: "
                 ^ Owner_registry.lookup_error_to_string err));
        let rec_cancel_meta = make_meta "p08-record-cancel" in
        Keeper_meta_store.replace_snapshot config rec_cancel_meta |> Result.get_ok;
        let captured_cancel_owner = ref None in
        let exception Simulated_record_cancel in
        (try
           Eio.Switch.run (fun cancel_sw ->
             Owner_registry.For_testing.with_record_failed_operations_hook
               (fun ~keeper_name owner ->
                  if String.equal keeper_name rec_cancel_meta.name
                  then (
                    captured_cancel_owner := Some owner;
                    Eio.Switch.fail cancel_sw Simulated_record_cancel;
                    Eio.Fiber.yield ()))
               (fun () ->
                  ignore
                    (Owner_registry.For_testing.ensure_in_pool ~base_path rec_cancel_meta
                     : (Keeper_owner.t, Owner_registry.lookup_error) result)))
         with
         | Simulated_record_cancel -> ());
        (match !captured_cancel_owner with
         | None -> fail "record_failed_operations cancel hook did not run"
         | Some ghost ->
           check bool "started owner marked stopping after record_failed_operations cancel" true
             (Keeper_owner.projection ghost).Keeper_owner_reducer.stopping;
           (match Keeper_owner.run_autonomous_turn ghost (fun () -> ()) with
            | Error Keeper_owner_error.Owner_stopping -> ()
            | Error err ->
              fail ("expected Owner_stopping after record_failed_operations cancel, got "
                    ^ Keeper_owner_error.error_to_string err)
            | Ok _ -> fail "started owner leaked alive on pool.sw after cancellation"));
        (match Owner_registry.For_testing.ensure_in_pool ~base_path rec_cancel_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after record_failed_operations cancel cleanup: "
                 ^ Owner_registry.lookup_error_to_string err));
        ignore (Owner_registry.begin_stopping_all ~base_path)))
;;

let suites =
  [ ( "bulkhead isolation"
    , [ test_case "uncaught keeper fault stays inside its own switch and spares siblings" `Quick
          test_per_keeper_bulkhead_isolates_uncaught_fault
      ; test_case "registry quarantine fences only exact faulted owner and blocks re-entry" `Quick
          test_registry_quarantine_fences_faulted_owner_and_blocks_reentry
      ; test_case "startup failure never poisons owners_mu and clear_unavailable recovers" `Quick
          test_registry_startup_failure_never_poisons_mutex_and_unavailable_recovers
      ] )
  ; ( "receipt wait"
    , [ test_case "a task waiting for a receipt is claimed only after it arrives" `Quick
          test_owner_receipt_wait_holds_the_claim_until_the_receipt_arrives
      ] )
  ; ( "preparation wait"
    , [ test_case "generic Config settlement cannot gain preparation retry authority" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~generic_failure:true None)
      ; test_case "exact retained operation retries only explicitly" `Quick
          (test_owner_preparation_wait_and_explicit_retry None)
      ; test_case "real stream failure after wait rollback retains exact operation" `Quick
          (test_owner_preparation_wait_and_explicit_retry (Some Keeper_chat_operation_store.For_testing.Fail_before_commit))
      ; test_case "wait uncertainty confirms exact committed continuation" `Quick
          (test_owner_preparation_wait_and_explicit_retry (Some Keeper_chat_operation_store.For_testing.Fail_after_commit))
      ; test_case "retry rollback keeps the operation blocked" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~retry_fault:Keeper_chat_operation_store.For_testing.Fail_before_commit None)
      ; test_case "retry commit acknowledgement loss starts the confirmed child once" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~retry_fault:Keeper_chat_operation_store.For_testing.Fail_after_commit None)
      ; test_case "retry acknowledgement and confirmation loss recover the same authorized child" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~retry_readback_failure:true
            ~retry_fault:Keeper_chat_operation_store.For_testing.Fail_after_commit None)
      ] )
  ; ( "input ownership"
    , [ test_case "writer binds child, lane and exact predecessor" `Quick
          test_input_writer_is_bound_to_child_and_predecessor
      ] )
  ; ( "retry_deadline_rearm"
    , [ test_case "earlier deadline replaces an armed later wake" `Quick
            (test_cooling_retry_rearms_earliest ~earlier_added_second:true)
      ; test_case "later deadline preserves an armed earlier wake" `Quick
            (test_cooling_retry_rearms_earliest ~earlier_added_second:false)
      ] )
  ]
