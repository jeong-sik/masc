open Alcotest
open Masc
open Test_keeper_owner_fixture

module Chat_operation = Keeper_owner.Chat_operation

let test_gate_wait_releases_owner_without_repeated_children () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let owner_p, resolve_owner = Eio.Promise.create () in
  let waiting_p, resolve_waiting = Eio.Promise.create () in
  let finished_p, resolve_finished = Eio.Promise.create () in
  let attempts = ref 0 in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "gate-wait-trace" |> Result.get_ok)
    ~turn_count:2 ~sha256:(Agent_core_sha256.digest_string "original Gate checkpoint") |> Result.get_ok in
  let obligation = Keeper_semantic_execution.gate_obligation ~approval_id:"owner-gate-approval"
    ~tool_name:"tool_execute" ~input_hash:(Agent_core_sha256.digest_string "tool input") |> Result.get_ok in
  let waiting = Keeper_semantic_execution.gate_wait ~checkpoint ~obligations:[obligation] |> Result.get_ok in
  let operation_id = operation_id "kmsg-owner-gate-wait" in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    incr attempts;
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = match owner_ok (claim ()) with
      | Some value -> value | None -> fail "waiting operation was incorrectly scheduled" in
    check bool "same Gate operation" true (Chat_operation.Operation_id.equal operation_id operation.operation_id);
    match owner_ok (Keeper_owner.direct_gate_state owner ~operation_id) with
    | None ->
      Keeper_owner.defer_direct_gate owner ~operation_id ~execution_digest:operation.execution_digest ~waiting
        |> owner_ok |> ignore;
      Keeper_operation_runner.Operation_deferred
    | Some {resolution=None; _} -> fail "unresolved wait re-entered its child"
    | Some {waiting; resolution=Some resolution} ->
      Keeper_owner.resume_direct_gate owner ~operation_id ~waiting ~resolution |> owner_ok;
      Keeper_owner.discharge_direct_gate owner ~operation_id ~obligation |> owner_ok;
      Keeper_operation_runner.Operation_succeeded {outcome_ref="original-gate-complete"} in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution =
    match execution with
    | Keeper_operation_runner.Operation_deferred -> Eio.Promise.resolve resolve_waiting ()
    | Keeper_operation_runner.Operation_succeeded _ -> Eio.Promise.resolve resolve_finished ()
    | Keeper_operation_runner.Operation_handed_over _ -> fail "the request was handed over"
    | Keeper_operation_runner.Operation_failed {detail; _} -> fail detail in
  let owner = start_owner_with_executor ~on_execution_settled ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_executor:(Some execute) ~keeper_name:"gate-wait-owner"
    ~initial_meta:(Some (make_meta "gate-wait-owner")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  Keeper_owner.submit_operation owner ~operation_id ~source:operation_source ~input:(operation_input "original Gate task")
    |> owner_ok |> ignore;
  Eio.Promise.await waiting_p;
  check int "waiting did not launch another child" 1 !attempts;
  let projection = Keeper_owner.operation_projection owner in
  check int "approval wait remains queued" 1 projection.queued_count;
  check bool "approval wait cannot request a yield" false projection.has_claimable_queued;
  (match owner_ok (Keeper_owner.run_autonomous_turn owner (fun () -> "independent work")) with
   | `Ran value -> check string "waiting released Owner" "independent work" value
   | `Interrupted -> fail "nothing interrupted the independent work"
   | `Busy _ -> fail "Gate waiting retained Owner slot");
  Keeper_owner.resolve_direct_gate owner ~operation_id
    ~resolution:{Keeper_semantic_execution.obligation; decision=Keeper_semantic_execution.Gate_approved}
    |> owner_ok |> ignore;
  Eio.Promise.await finished_p;
  check int "resolution resumes exactly one original child" 2 !attempts
;;

let test_cooling_retry_readiness_refreshes_on_wake () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let now = ref 42.0 in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"cooling-readiness"
      ~initial_meta:(Some (make_meta "cooling-readiness")) () |> owner_ok in
  let operation_id = operation_id "kmsg-cooling-readiness" in
  Keeper_owner.submit_operation owner ~operation_id ~source:operation_source
    ~input:(operation_input "resume after provider backoff") |> owner_ok |> ignore;
  let operation = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "cooling-readiness" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "cooling checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.0)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  Keeper_owner.defer_direct_runtime_retry owner ~operation_id
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  let cooling = Keeper_owner.operation_projection owner in
  check int "cooling input is retained" 1 cooling.queued_count;
  check bool "cooling input is not ready" false cooling.has_claimable_queued;
  check bool "cooling input cannot be claimed" true
    (Option.is_none (Keeper_owner.claim_next_operation owner |> owner_ok));
  (match Keeper_owner.run_autonomous_turn owner (fun () ->
       Keeper_owner.wake_operation_drain owner |> owner_ok;
       check bool "early wake does not request a yield" false
         (Keeper_owner.operation_projection owner).has_claimable_queued;
       now := 100.0;
       Keeper_owner.wake_operation_drain owner |> owner_ok;
       check bool "due wake publishes readiness while autonomous slot is held" true
         (Keeper_owner.operation_projection owner).has_claimable_queued) |> owner_ok with
   | `Ran () -> ()
   | `Interrupted -> fail "nothing interrupted the cooling-retry turn"
   | `Busy _ -> fail "cooling retry prevented autonomous progress");
  let resumed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "wake preserves original execution identity" true
    (Chat_operation.Operation_id.equal operation_id resumed.operation_id)
;;

let test_claim_observes_extended_retry_before_timer ?(priority = `Normal) () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42. in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"retry-before-wake"
      ~initial_meta:(Some (make_meta "retry-before-wake")) () |> owner_ok in
  let submit id =
    Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input "resume after provider backoff") |> owner_ok |> ignore
  in
  let original = operation_id "kmsg-extended-before-wake" in
  submit original;
  let claim () = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  let operation = claim () in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "retry-before-wake" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "saved work") |> Result.get_ok in
  let retry at = Keeper_semantic_execution.runtime_retry ~not_before:(Some at)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let continuation = retry 100. and replacement = retry 200. in
  let retry_wait ~now:_ ~observed:_ =
    Ok (Keeper_owner.Update_retry_wait {replacement; next_wait=(fun ~now:_ ~observed:_ -> Ok Keeper_owner.Keep_retry_wait)})
  in
  Keeper_owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id:original
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  (* A message can reach the owner before the retry timer does. *)
  now := 100.;
  let other = operation_id "kmsg-other-ready" in
  submit other;
  (match priority with
   | `Normal -> ()
   | `End -> ignore (Keeper_owner.move_queued_operation_to_end owner other |> owner_ok)
   | `Next -> ignore (Keeper_owner.run_next_operation owner ~operation_id:other ~observed:None |> owner_ok));
  check bool "the independent message is claimed first" true
    (Chat_operation.Operation_id.equal (claim ()).operation_id other);
  let pending = Keeper_owner.direct_runtime_retry owner ~operation_id:original |> owner_ok |> Option.get in
  check bool "the checkpoint survives the extended wait" true
    (Keeper_semantic_execution.equal_runtime_retry replacement pending);
  check (option (float 0.)) "next wake uses the later deadline" (Some 200.)
    (Keeper_owner.operation_projection owner).next_runtime_retry_wake;
  ignore (Keeper_owner.succeed_running_operation owner ~operation_id:other ~outcome_ref:"turn:ok" |> owner_ok);
  now := 200.;
  check bool "the original becomes claimable at the new deadline" true
    (Chat_operation.Operation_id.equal (claim ()).operation_id original)
;;

let test_mixed_retry_release_order () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42. in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"retry-mixed-order"
      ~initial_meta:(Some (make_meta "retry-mixed-order")) () |> owner_ok in
  let submit id =
    Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input "shared deadline") |> owner_ok |> ignore in
  let take id =
    let claimed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
    check string "previous queue order" (Chat_operation.Operation_id.to_string id)
      (Chat_operation.Operation_id.to_string claimed.operation_id);
    claimed.execution_digest in
  let input = operation_id "kmsg-z-stall" in
  submit input;
  let restart = Keeper_semantic_execution.input_restart ~attempt:1 ~earliest_start:100.
    |> Result.get_ok in
  Keeper_owner.defer_direct_input_restart owner ~operation_id:input ~execution_digest:(take input)
    ~restart |> owner_ok |> ignore;
  let defer name =
    let id = operation_id name in
    submit id;
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "retry-mixed-order" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string name) |> Result.get_ok in
    let retry not_before = Keeper_semantic_execution.runtime_retry ~not_before
        ~checkpoint ~assignment_id:"lane" ~failed_runtime_id:"one"
        ~next_runtime_id:"two" ~later_runtime_ids:[] |> Result.get_ok in
    let rec retry_wait ~now ~observed:_ =
      if now < 100. then Ok Keeper_owner.Keep_retry_wait
      else Ok (Keeper_owner.Update_retry_wait {replacement=retry None; next_wait=retry_wait}) in
    Keeper_owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id:id
      ~execution_digest:(take id) ~continuation:(retry (Some 100.)) |> owner_ok |> ignore;
    id, retry None in
  let b, saved = defer "kmsg-b-older" in
  let a, _ = defer "kmsg-a-newer" in
  let fresh = operation_id "kmsg-fresh" in
  submit fresh;
  let finish id = ignore (Keeper_owner.succeed_running_operation owner ~operation_id:id
      ~outcome_ref:"ok" |> owner_ok) in
  now := 100.;
  ignore (take fresh); finish fresh;
  ignore (take input);
  ignore (Keeper_owner.begin_direct_input_restart owner ~operation_id:input |> owner_ok);
  finish input;
  ignore (take b);
  Keeper_owner.resume_direct_runtime_retry owner ~operation_id:b ~observed:saved |> owner_ok;
  finish b;
  ignore (take a)
;;

let test_batch_commit_recovery after_commit () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42. in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"retry-recovery"
      ~initial_meta:(Some (make_meta "retry-recovery")) () |> owner_ok in
  let defer id extend =
    Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input "retry after an uncertain transaction") |> owner_ok |> ignore;
    let row = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "retry-recovery" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string
          (Chat_operation.Operation_id.to_string id)) |> Result.get_ok in
    let retry not_before = Keeper_semantic_execution.runtime_retry ~not_before
        ~checkpoint ~assignment_id:"lane" ~failed_runtime_id:"one"
        ~next_runtime_id:"two" ~later_runtime_ids:[] |> Result.get_ok in
    let keep ~now:_ ~observed:_ = Ok Keeper_owner.Keep_retry_wait in
    let wait ~now ~observed:_ =
      if now < 100. then Ok Keeper_owner.Keep_retry_wait
      else
        let next_wait ~now ~observed:_ =
          if now < 200. then Ok Keeper_owner.Keep_retry_wait
          else Ok (Keeper_owner.Update_retry_wait {replacement=retry (Some 300.); next_wait=keep})
        in
        Ok (Keeper_owner.Update_retry_wait
          {replacement=retry (if extend then Some 200. else None); next_wait})
    in
    Keeper_owner.defer_direct_runtime_retry ~retry_wait:wait owner ~operation_id:id
      ~execution_digest:row.execution_digest ~continuation:(retry (Some 100.)) |> owner_ok |> ignore in
  let a = operation_id "kmsg-recover-a" and b = operation_id "kmsg-recover-b" in
  defer a true; defer b false;
  now := 100.;
  let module Fault = Keeper_chat_operation_store.For_testing in
  Fun.protect ~finally:Fault.clear_commit_fault (fun () ->
    Fault.fail_next_commit (if after_commit then Fail_after_commit else Fail_before_commit);
    match Keeper_owner.claim_next_operation owner with
    | Error _ -> ()
    | Ok _ -> fail "uncertain claim reported success");
  now := 101.;
  let claimed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "the released peer wins" true (Chat_operation.Operation_id.equal b claimed.operation_id);
  let observed = Keeper_owner.direct_runtime_retry owner ~operation_id:b |> owner_ok |> Option.get in
  Keeper_owner.resume_direct_runtime_retry owner ~operation_id:b ~observed |> owner_ok;
  ignore (Keeper_owner.succeed_running_operation owner ~operation_id:b ~outcome_ref:"peer" |> owner_ok);
  now := 200.;
  check bool "recovered callback extends the wait a second time" true
    (Keeper_owner.claim_next_operation owner |> owner_ok = None);
  check (option (float 0.)) "the second extension is durable" (Some 300.)
    (Keeper_owner.operation_projection owner).next_runtime_retry_wake;
  now := 300.;
  let resumed = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "original runs after the second deadline" true
    (Chat_operation.Operation_id.equal resumed.operation_id a)
;;

let test_retry_read_failure_recovers_and_rearms_after_deadline () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42.0 in
  let ready = ref false in
  let failed_at = ref None in
  let resumed, resolve_resumed = Eio.Promise.create () in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let executor ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation = claim () |> owner_ok |> Option.get in
    let observed = Keeper_owner.direct_runtime_retry owner
      ~operation_id:operation.Chat_operation.operation_id |> owner_ok |> Option.get in
    Keeper_owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id ~observed |> owner_ok;
    Eio.Promise.resolve resolve_resumed (operation.operation_id, Eio.Time.now env#clock);
    Keeper_operation_runner.Operation_succeeded {outcome_ref="recovered-retry-completed"}
  in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> !ready) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some executor) ~keeper_name:"retry-read-recovery"
      ~initial_meta:(Some (make_meta "retry-read-recovery")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let operation_id = operation_id "kmsg-retry-read-recovery" in
  Keeper_owner.submit_operation owner ~operation_id ~source:operation_source
    ~input:(operation_input "resume after store recovery") |> owner_ok |> ignore;
  let operation = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "retry-read-recovery" |> Result.get_ok)
    ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "owned retry checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.) ~checkpoint
    ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
    ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let retry_wait ~now:_ ~observed:_ = Ok Keeper_owner.Keep_retry_wait in
  Keeper_owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  (* The Owner announces its waiting inventory when the store fence is raised. *)
  let subscriber = "retry-read-recovery" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id:subscriber
    ~callback:(fun (_ : Sse.external_event) ->
      if (Keeper_owner.operation_projection owner).store_unavailable && Option.is_none !failed_at then (
        failed_at := Some (Eio.Time.now env#clock);
        (* The cached retry deadline expires during the failed observation.
           Recovery must still wait a positive interval instead of busy looping. *)
        now := 100.)) ();
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external subscriber);
  Eio.Switch.on_release sw Keeper_chat_operation_store.For_testing.clear_runtime_retry_read_fault;
  ready := true;
  Keeper_chat_operation_store.For_testing.fail_next_runtime_retry_read ();
  let interval = (Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ()) in
  let actual, resumed_at = Eio.Time.with_timeout_exn env#clock (4. *. interval +. 2.)
    (fun () -> Eio.Promise.await resumed) in
  check bool "same original operation resumes without an external wake" true
    (Chat_operation.Operation_id.equal operation_id actual);
  (match !failed_at with
   | None -> fail "the retry read failure was not observed"
   | Some failed_at -> check bool "failed observation rearms with a positive interval" true
       (resumed_at -. failed_at >= interval))
;;

let test_retry_deadline_crossing_automatically_wakes () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  let ready = ref false in
  let reads_before_deadline = ref None in
  let now () =
    match !reads_before_deadline with
    | None -> 42.0
    | Some remaining when remaining > 0 ->
      reads_before_deadline := Some (remaining - 1);
      42.0
    | Some _ -> 100.0
  in
  let resumed, resolve_resumed = Eio.Promise.create () in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let executor ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation = claim () |> owner_ok |> Option.get in
    let observed = Keeper_owner.direct_runtime_retry owner
        ~operation_id:operation.Chat_operation.operation_id |> owner_ok |> Option.get in
    Keeper_owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id
      ~observed |> owner_ok;
    Eio.Promise.resolve resolve_resumed operation.operation_id;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = "deadline-crossing-completed" }
  in
  let owner = start_owner_with_executor_ready ~now
      ~operation_ready:(fun ~keeper_name:_ -> !ready) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some executor) ~keeper_name:"deadline-crossing"
      ~initial_meta:(Some (make_meta "deadline-crossing")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let operation_id = operation_id "kmsg-deadline-crossing" in
  Keeper_owner.submit_operation owner ~operation_id ~source:operation_source
    ~input:(operation_input "resume when ready") |> owner_ok |> ignore;
  let operation = Keeper_owner.claim_next_operation owner |> owner_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "deadline-crossing" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "deadline checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.0)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  ready := true;
  (* Defer writes at 42, then projects at 42. The clock crosses the deadline
     before re-arming. A second scan at 100 would lose this wake entirely. *)
  reads_before_deadline := Some 2;
  Keeper_owner.defer_direct_runtime_retry owner ~operation_id
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  let actual = Eio.Time.with_timeout_exn env#clock 2.0 (fun () ->
      Eio.Promise.await resumed) in
  check bool "automatic wake claims the original operation" true
    (Chat_operation.Operation_id.equal operation_id actual)
;;

let test_runtime_deferred_child_keeps_same_operation_and_drains () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner_p, resolve_owner = Eio.Promise.create () in
  let settled, resolve_settled = Eio.Promise.create () in
  let replay, resolve_replay = Eio.Promise.create () in
  let attempts = ref [] in
  let source = `Assoc ["kind", `String "keeper"; "asked_by", `String "requester"] in
  let input = `Assoc ["message", `String "finish the original task";
    "task_id", `String "original-task"; "attachments", `List [`String "original-attachment"];
    "turn_instructions", `String "retain original context"] in
  let input = Keeper_chat_operation.canonical_json input |> Result.get_ok in
  let source = Keeper_chat_operation.canonical_json source |> Result.get_ok in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "trace-direct-resume" |> Result.get_ok)
      ~turn_count:3 ~sha256:(Agent_core_sha256.digest_string "owner fixture checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:None ~checkpoint
      ~assignment_id:"frozen-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "same-operation continuation disappeared" in
    check (option json) "original input survives each claim" (Some input) operation.input;
    check json "original channel survives each claim" source operation.source;
    attempts := operation.operation_id :: !attempts;
    match owner_ok (Keeper_owner.direct_runtime_retry owner ~operation_id:operation.operation_id) with
    | None ->
      ignore (owner_ok (Keeper_owner.defer_direct_runtime_retry owner
        ~operation_id:operation.operation_id ~execution_digest:operation.execution_digest ~continuation));
      Eio.Promise.resolve resolve_replay (claim ());
      Keeper_operation_runner.Operation_deferred
    | Some observed ->
      check bool "frozen alternate runtime survives" true
        (Keeper_semantic_execution.equal_runtime_retry continuation observed);
      owner_ok (Keeper_owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id ~observed);
      Keeper_operation_runner.Operation_succeeded {outcome_ref="alternate-runtime-completed"}
  in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution =
    match execution with
    | Keeper_operation_runner.Operation_deferred -> ()
    | Keeper_operation_runner.Operation_succeeded _ -> Eio.Promise.resolve resolve_settled ()
    | Keeper_operation_runner.Operation_handed_over _ -> fail "the request was handed over"
    | Keeper_operation_runner.Operation_failed {detail; _} -> fail detail in
  let owner = start_owner_with_executor ~on_execution_settled ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:"direct-resume"
      ~initial_meta:(Some (make_meta "direct-resume")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let id = operation_id "kmsg-direct-runtime-resume" in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:id ~source ~input));
  check bool "a deferred child cannot reclaim its own continuation" true
    (owner_ok (Eio.Promise.await replay) = None);
  Eio.Promise.await settled;
  check int "deferred and completed children" 2 (List.length !attempts);
  check bool "both children claim the same original operation" true
    (List.for_all (Chat_operation.Operation_id.equal id) !attempts);
  let operation = match owner_ok (Keeper_owner.exact_operation owner id) with
    | Some operation -> operation | None -> fail "completed operation disappeared" in
  match operation.state with
  | Chat_operation.Succeeded {outcome_ref; _} ->
    check string "alternate result owns completion" "alternate-runtime-completed" outcome_ref
  | Chat_operation.Queued | Chat_operation.Running _ | Chat_operation.Failed _ | Chat_operation.Cancelled _ ->
    fail "same direct operation did not complete"
;;

let test_owner_coalesces_compatible_messages_and_preserves_other_conversations () =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let calls = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    if !calls = [] then (Eio.Promise.resolve resolve_started (); Eio.Promise.await release);
    match claim () with
    | Ok (Some operation) -> calls := operation :: !calls;
      Keeper_operation_runner.Operation_succeeded { outcome_ref = "shared-turn" }
    | Ok None -> fail "no queued work"
    | Error error -> fail (Keeper_owner_error.error_to_string error) in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some execute) ~keeper_name:"batch-owner"
    ~initial_meta:(Some (make_meta "batch-owner")) ()) in
  let source actor thread =
    let continuation_channel = match Keeper_continuation_channel.dashboard ~thread_id:thread with
      | Ok channel -> channel | Error detail -> fail detail in
    match Keeper_chat_operation_payload.source_to_json ~submitted_by:actor ~thread_id:thread
      ~continuation_channel ~surface:Surface_ref.Agent ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source | Error detail -> fail detail in
  let payload message user_blocks = Keeper_chat_operation_payload.input_to_json
    ~message ~user_blocks ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let ids = List.map operation_id ["batch-one"; "batch-two"; "batch-other-actor"; "batch-other-thread"] in
  let submit index actor thread text blocks = ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:(List.nth ids index) ~source:(source actor thread) ~input:(payload text blocks))) in
  let image = Keeper_multimodal_input.User_image (Url_ref {value="https://example.com/image.png"; mime_type=None}) in
  submit 0 "alice" "keeper:batch" "one" [image];
  Eio.Promise.await started;
  submit 1 "alice" "keeper:batch" "two" [];
  submit 2 "bob" "keeper:batch" "other actor" [];
  submit 3 "alice" "keeper:other" "other thread" [];
  Eio.Promise.resolve resolve_release ();
  List.iter (fun id -> ignore (await_terminal owner id 1_000)) ids;
  check int "one shared call plus separate actor and route" 3 (List.length !calls);
  let shared = List.hd (List.rev !calls) in
  let input = match shared.Chat_operation.input with
    | Some input -> (match Keeper_chat_operation_payload.input_of_json input with Ok input -> input | Error detail -> fail detail)
    | None -> fail "executor lost input" in
  check string "ordered text" "one\n\ntwo" input.message;
  check bool "mixed media and text preserve order" true (input.user_blocks = [User_text "one"; image; User_text "two"]);
  check int "each original request belongs to same execution" 2
    (List.length (owner_ok (Keeper_owner.batch_operations owner (List.nth ids 1))))
;;

let test_interactive_enter_preserves_queue_order_until_explicit_run_next () =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:None ~keeper_name:"interactive-fifo"
    ~initial_meta:(Some (make_meta "interactive-fifo")) ()) in
  let source actor =
    let thread_id = "keeper:interactive-fifo" in
    let continuation_channel = match Keeper_continuation_channel.dashboard ~thread_id with
      | Ok channel -> channel | Error detail -> fail detail in
    match Keeper_chat_operation_payload.source_to_json ~submitted_by:actor ~thread_id
      ~continuation_channel ~surface:Surface_ref.Agent ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source | Error detail -> fail detail in
  let older = operation_id "interactive-fifo-older" in
  let other = operation_id "interactive-fifo-other" in
  let newer = operation_id "interactive-fifo-newer" in
  let input message = Keeper_chat_operation_payload.input_to_json ~message
    ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let submit operation_id actor =
    ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id
      ~source:(source actor) ~input:(input "queued"))) in
  submit older "alice";
  submit other "bob";
  let _, receipt = owner_ok (Keeper_owner.submit_interactive_operation owner
    ~operation_id:newer ~source:(source "alice") ~input:(input "newer")
    ~intent:{control_token=Keeper_owner.chat_control_token owner; target=None}) in
  check bool "Enter is admitted without an interrupt" true
    (receipt.outcome = Keeper_turn_slot.Applied && receipt.interrupt = None);
  let queue () =
    owner_ok (Keeper_owner.list_queued_operations owner ~after_sequence:None ~limit:10)
    |> List.map (fun (operation : Chat_operation.t) -> operation.operation_id)
  in
  check (list string) "new Enter stays behind every older producer"
    (List.map Chat_operation.Operation_id.to_string [older; other; newer])
    (List.map Chat_operation.Operation_id.to_string (queue ()));
  (match Keeper_owner.run_next_operation owner ~operation_id:newer ~observed:None with
   | Ok (Keeper_turn_slot.Run_next_applied _) -> ()
   | Ok Keeper_turn_slot.Run_next_paused | Error _ -> fail "explicit run-next was refused");
  check (list string) "explicit run-next moves only the selected message"
    (List.map Chat_operation.Operation_id.to_string [newer; older; other])
    (List.map Chat_operation.Operation_id.to_string (queue ()))
;;

(* A queue cancel runs no child, so the settle hook never sees it. The
   runner's cancel hook gets the batch as the cancel committed it, before the
   cancel answers. A cancel that commits nothing calls no hook. *)
let test_queue_cancel_hands_the_committed_batch_to_the_runner () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let keeper_name = "queue-cancel-hook" in
  let hooked = ref [] in
  let on_queued_operation_cancelled ~keeper_name:hooked_keeper ~operations =
    check string "the hook names the Owner's Keeper" keeper_name hooked_keeper;
    hooked := operations :: !hooked
  in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim:_ =
    fail "an unready runner must not start"
  in
  let owner =
    owner_ok
      (start_owner_with_executor_ready
         ~on_queued_operation_cancelled
         ~operation_ready:(fun ~keeper_name:_ -> false)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name
         ~initial_meta:(Some (make_meta keeper_name))
         ())
  in
  let operation_id = operation_id "kmsg-queue-cancel-hook" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "cancel before it runs")));
  check int "a queued operation calls no hook" 0 (List.length !hooked);
  let cancelled = owner_ok (Keeper_owner.cancel_queued_operation owner operation_id) in
  (match !hooked with
   | [ [ (operation : Chat_operation.t) ] ] ->
     check bool "the hook got the cancelled operation" true
       (Chat_operation.Operation_id.equal operation.operation_id operation_id);
     (match operation.state, cancelled.state with
      | Chat_operation.Cancelled { completed_at }, Chat_operation.Cancelled answered ->
        check (float 0.) "the hook saw the record the cancel answered with"
          answered.completed_at completed_at
      | state, _ -> fail ("the hook saw " ^ Chat_operation.state_to_string state))
   | batches ->
     failf "one batch of one operation by the time the cancel answered, got %d batches"
       (List.length batches));
  (match Keeper_owner.cancel_queued_operation owner operation_id with
   | Ok _ -> fail "a cancelled operation was cancelled again"
   | Error _ -> ());
  check int "a cancel that commits nothing calls no hook" 1 (List.length !hooked)
;;

let test_queue_cancel_waits_for_the_publishing_child () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let deferred, resolve_deferred = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let cancel_context, resolve_cancel_context = Eio.Promise.create () in
  let caller_left, resolve_caller_left = Eio.Promise.create () in
  let projected, resolve_projected = Eio.Promise.create () in
  let last_frame_published = ref false in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "cancel-deferred-child" |> Result.get_ok)
      ~turn_count:1
      ~sha256:(Agent_core_sha256.digest_string "cancel checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.0)
      ~checkpoint ~assignment_id:"frozen-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = owner_ok (claim ()) |> Option.get in
    Keeper_owner.defer_direct_runtime_retry owner ~operation_id:operation.operation_id
      ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
    Eio.Promise.resolve resolve_deferred ();
    Eio.Promise.await release;
    last_frame_published := true;
    Keeper_operation_runner.Operation_deferred
  in
  let on_queued_operation_cancelled ~keeper_name:_ ~operations =
    check bool "child publishes before the run end" true !last_frame_published;
    Eio.Promise.resolve resolve_projected operations
  in
  let keeper_name = "queue-cancel-deferred-child" in
  let owner = start_owner_with_executor_ready ~operation_ready:(fun ~keeper_name:_ -> true)
      ~on_queued_operation_cancelled ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name
      ~initial_meta:(Some (make_meta keeper_name)) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let id = operation_id "kmsg-cancel-deferred-child" in
  Keeper_owner.submit_operation owner ~operation_id:id ~source:operation_source
    ~input:(operation_input "defer once") |> owner_ok |> ignore;
  Eio.Promise.await deferred;
  Eio.Fiber.fork ~sw (fun () ->
    let cancelled =
      match Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve resolve_cancel_context context;
        Keeper_owner.cancel_queued_operation owner id)
      with
      | Ok _ | Error _ -> false
      | exception Eio.Cancel.Cancelled _ -> true
    in
    Eio.Promise.resolve resolve_caller_left cancelled);
  let context = Eio.Promise.await cancel_context in
  let still_queued = Keeper_owner.exact_operation owner id |> owner_ok |> Option.get in
  check bool "no terminal record while the child still publishes" true
    (Chat_operation.state_name still_queued.state = Chat_operation.State_name.Queued);
  Eio.Cancel.cancel context (Failure "cancel while waiting for the publishing child");
  let left = Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
    Ok (Eio.Promise.await caller_left))
  in
  Eio.Promise.resolve resolve_release ();
  (match left with
   | Ok true -> ()
   | Ok false -> fail "cancellation was answered before the child finished"
   | Error `Timeout -> fail "the cancelled caller could not leave before the child finished");
  (match Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
     Ok (Eio.Promise.await projected)) with
   | Ok [ (operation : Chat_operation.t) ] ->
     check bool "the committed cancellation was projected" true
       (Chat_operation.state_name operation.state = Chat_operation.State_name.Cancelled)
   | Ok operations -> failf "expected one projected operation, got %d" (List.length operations)
   | Error `Timeout -> fail "the Owner did not finish the command after the caller left");
  let cancelled = Keeper_owner.exact_operation owner id |> owner_ok |> Option.get in
  check bool "the cancellation stayed committed" true
    (Chat_operation.state_name cancelled.state = Chat_operation.State_name.Cancelled)
;;

let suites =
  [ ( "the queue and its retries"
    , [ test_case "Gate waiting releases Owner without repeated children" `Quick
            test_gate_wait_releases_owner_without_repeated_children
      ; test_case "compatible direct messages share an execution" `Quick
            test_owner_coalesces_compatible_messages_and_preserves_other_conversations
      ; test_case "interactive Enter keeps FIFO until explicit run-next" `Quick
            test_interactive_enter_preserves_queue_order_until_explicit_run_next
      ; test_case "cooling retry publishes readiness on wake" `Quick
            test_cooling_retry_readiness_refreshes_on_wake
      ; test_case "claim respects a later retry before the timer fires" `Quick
            (test_claim_observes_extended_retry_before_timer ~priority:`Normal)
      ; test_case "retry observers survive rollback" `Quick (test_batch_commit_recovery false)
      ; test_case "retry observers survive lost acknowledgement" `Quick (test_batch_commit_recovery true)
      ; test_case "mixed owner releases keep original order" `Quick
            test_mixed_retry_release_order
      ; test_case "move to end observes a retry extension" `Quick
            (test_claim_observes_extended_retry_before_timer ~priority:`End)
      ; test_case "run next observes a retry extension" `Quick
            (test_claim_observes_extended_retry_before_timer ~priority:`Next)
      ; test_case "retry read failure recovers past deadline without external wake" `Quick
            test_retry_read_failure_recovers_and_rearms_after_deadline
      ; test_case "retry deadline crossing automatically wakes" `Quick
            test_retry_deadline_crossing_automatically_wakes
      ; test_case "runtime-deferred child drains the same original operation" `Quick
            test_runtime_deferred_child_keeps_same_operation_and_drains
      ; test_case
            "queue cancel hands the committed batch to the runner"
            `Quick
            test_queue_cancel_hands_the_committed_batch_to_the_runner
      ; test_case
            "queue cancellation waits for the publishing child"
            `Quick
            test_queue_cancel_waits_for_the_publishing_child
      ] )
  ]
