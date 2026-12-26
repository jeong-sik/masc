open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

let test_mid_turn_turn_continues_does_not_churn_history_snapshots () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "history-turn-closes-only" in
  let make ~turn_count ~created_at ~marker =
    { (make_checkpoint ~session_id:sid ~turn_count ~marker) with created_at }
  in
  let save ~boundary ckpt =
    match
      Keeper_checkpoint_store.save_agent_core_classified
        ~session_dir ~history_retained:2 ~boundary ckpt
    with
    | Ok (Keeper_checkpoint_store.Saved _) -> ()
    | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail "unexpected stale noop"
    | Error detail -> fail ("save failed: " ^ detail)
  in
  let closed_1 = make ~turn_count:1 ~created_at:1001.0 ~marker:"turn-1" in
  let closed_2 = make ~turn_count:2 ~created_at:1002.0 ~marker:"turn-2" in
  save ~boundary:Agent_core.Checkpoint_objects.Turn_closes closed_1;
  save ~boundary:Agent_core.Checkpoint_objects.Turn_closes closed_2;
  let expected_before =
    [ Keeper_checkpoint_store.agent_core_history_snapshot_id_of_checkpoint closed_2
    ; Keeper_checkpoint_store.agent_core_history_snapshot_id_of_checkpoint closed_1
    ]
  in
  check (list string) "closed turns are archived"
    expected_before
    (Keeper_checkpoint_store.list_agent_core_history_files ~session_dir);
  (* Mid-turn saves advance the canonical file without churning rolling turn snapshots. *)
  save ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    (make ~turn_count:3 ~created_at:1003.0 ~marker:"mid-1");
  save ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    (make ~turn_count:3 ~created_at:1004.0 ~marker:"mid-2");
  save ~boundary:Agent_core.Checkpoint_objects.Turn_continues
    (make ~turn_count:3 ~created_at:1005.0 ~marker:"mid-3");
  check (list string) "Turn_continues saves leave closed-turn snapshots intact"
    expected_before
    (Keeper_checkpoint_store.list_agent_core_history_files ~session_dir)
;;

let test_checkpoint_cadence_policy () =
  let module Cadence = Masc.Keeper_checkpoint_cadence in
  let make_msgs messages =
    { (make_checkpoint ~session_id:"cadence-sess" ~turn_count:1 ~marker:"seed") with
      Agent_core.Checkpoint.messages
    }
  in
  let user_msg = Agent_core.Types.user_msg "go" in
  let assistant_tool_use : Agent_core.Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role = Agent_core.Types.Assistant
    ; content =
        [ Agent_core.Types.ToolUse
            { id = "tu-1"; name = "Read"; input = `Assoc [] }
        ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let tool_result_msg : Agent_core.Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role = Agent_core.Types.Tool
    ; content =
        [ Agent_core.Types.ToolResult
            { tool_use_id = "tu-1"
            ; content = "ok"
            ; outcome = Agent_core.Types.Tool_succeeded
            ; json = None
            ; content_blocks = None
            }
        ]
    ; name = None
    ; tool_call_id = Some "tu-1"
    ; metadata = []
    }
  in
  let assistant_final : Agent_core.Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role = Agent_core.Types.Assistant
    ; content = [ Agent_core.Types.Text "done" ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  (* 1. Even with min_interval_sec = 0.0, context-only After_context_injection
        with physically unchanged messages is skipped, while extra_messages persists. *)
  let eager = Cadence.create () in
  let msgs_tool_use = [ user_msg; assistant_tool_use ] in
  let cp_tool_use = make_msgs msgs_tool_use in
  Cadence.observe_assistant_stop_reason eager ~stop_reason:Llm_provider.Types.StopToolUse;
  check bool "eager mode persists pre-tool assistant" true
    (Cadence.decide eager ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_tool_use ~now_s:1.0 ~min_interval_sec:0.0 = Cadence.Persist);
  Cadence.record_persisted eager ~stage:Agent_core.Agent.After_assistant_collected
    ~checkpoint:cp_tool_use ~now_s:1.0;
  let msgs_results = msgs_tool_use @ [ tool_result_msg ] in
  let cp_results = make_msgs msgs_results in
  check bool "eager mode persists tool results" true
    (Cadence.decide eager ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_results ~now_s:2.0 ~min_interval_sec:0.0 = Cadence.Persist);
  Cadence.record_persisted eager ~stage:Agent_core.Agent.After_tool_results_appended
    ~checkpoint:cp_results ~now_s:2.0;
  let cp_ctx_same_msgs = make_msgs msgs_results in
  check bool "context-only injection with unchanged messages is skipped even at 0s" true
    (Cadence.decide eager ~stage:Agent_core.Agent.After_context_injection
       ~checkpoint:cp_ctx_same_msgs ~now_s:2.001 ~min_interval_sec:0.0
     = Cadence.Skip Cadence.Context_only_after_persisted_messages);
  let cp_ctx_extra_msgs = make_msgs (msgs_results @ [ Agent_core.Types.user_msg "injected" ]) in
  check bool "context injection with extra messages persists at 0s" true
    (Cadence.decide eager ~stage:Agent_core.Agent.After_context_injection
       ~checkpoint:cp_ctx_extra_msgs ~now_s:2.002 ~min_interval_sec:0.0 = Cadence.Persist);
  (* 2. With min_interval_sec = 30.0:
        - After_assistant_collected ALWAYS persists (including StopToolUse +
          pending ToolUse, both initially and within the 30s interval) so an
          open tool cycle is durable on disk before tools execute, and does not
          consume the After_tool_results_appended pacing budget.
        - First tool result persists, rapid rounds skip and retain the latest
          checkpoint for error-path flush, context-only injection right after a
          skipped tool round does not cross the threshold, persisting a next
          round's After_assistant_collected supersedes any deferred tool-result
          slot, extra_messages paces under min_interval_sec, and MaxTokens /
          rejected drop reset pacing. *)
  let paced = Cadence.create () in
  check bool "unobserved stop_reason with ToolUse persists" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_tool_use ~now_s:4.0 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.observe_assistant_stop_reason paced ~stop_reason:Llm_provider.Types.MaxTokens;
  check bool "MaxTokens carrying a truncated ToolUse block persists" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_tool_use ~now_s:4.5 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.observe_assistant_stop_reason paced ~stop_reason:Llm_provider.Types.StopToolUse;
  check bool "StopToolUse + pending ToolUse never defers even under min_interval_sec > 0" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_tool_use ~now_s:5.0 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_assistant_collected
    ~checkpoint:cp_tool_use ~now_s:5.0;
  check bool "first tool results save persists immediately after pre-tool assistant save" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_results ~now_s:6.0 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_tool_results_appended
    ~checkpoint:cp_results ~now_s:6.0;
  let round2_tool_use_msgs = msgs_results @ [ assistant_tool_use ] in
  let cp_round2_tool_use = make_msgs round2_tool_use_msgs in
  Cadence.observe_assistant_stop_reason paced ~stop_reason:Llm_provider.Types.StopToolUse;
  check bool "rapid second StopToolUse + pending ToolUse still persists within min_interval_sec" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_round2_tool_use ~now_s:10.0 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_assistant_collected
    ~checkpoint:cp_round2_tool_use ~now_s:10.0;
  let round2_msgs = round2_tool_use_msgs @ [ tool_result_msg ] in
  let cp_round2_results = make_msgs round2_msgs in
  (match
     Cadence.decide paced ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_round2_results ~now_s:35.999 ~min_interval_sec:30.0
   with
   | Cadence.Skip (Cadence.Within_min_interval { elapsed_sec; min_interval_sec }) ->
     check (float 0.01) "elapsed is ~29.999s (assistant save did not reset pacing clock)"
       29.999 elapsed_sec;
     check (float 0.001) "min interval is 30s" 30.0 min_interval_sec
   | Cadence.Persist | Cadence.Skip _ ->
     fail "expected Within_min_interval skip for rapid second tool round");
  (* Context-only injection crossing 36.001s right after skipped tool results must
     not steal the pacing clock without advancing the tool-result save count. *)
  let cp_round2_ctx = make_msgs round2_msgs in
  check bool "context-only injection after skipped tool results does not cross threshold" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_context_injection
       ~checkpoint:cp_round2_ctx ~now_s:36.001 ~min_interval_sec:30.0
     = Cadence.Skip Cadence.Context_only_after_skipped_tool_results);
  (* Deferred checkpoint is retained with After_tool_results_appended for error flush. *)
  (match Cadence.take_deferred paced with
   | Some (Agent_core.Agent.After_tool_results_appended, deferred_cp) ->
     check bool "deferred checkpoint carries refreshed context snapshot" true
       (deferred_cp == cp_round2_ctx)
   | Some _ | None -> fail "expected deferred After_tool_results_appended checkpoint");
  check bool "take_deferred clears the pending slot" true
    (Cadence.take_deferred paced = None);
  (* When a skipped tool-results checkpoint is still pending, persisting the
     next round's After_assistant_collected (which includes those tool results)
     supersedes and clears the pending deferred slot. *)
  (match
     Cadence.decide paced ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_round2_results ~now_s:35.5 ~min_interval_sec:30.0
   with
   | Cadence.Skip (Cadence.Within_min_interval _) -> ()
   | Cadence.Persist | Cadence.Skip _ ->
     fail "expected Within_min_interval before next assistant round");
  let cp_round3_tool_use = make_msgs (round2_msgs @ [ assistant_tool_use ]) in
  Cadence.observe_assistant_stop_reason paced ~stop_reason:Llm_provider.Types.StopToolUse;
  check bool "next round After_assistant_collected persists right after skipped tool results" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_round3_tool_use ~now_s:35.8 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_assistant_collected
    ~checkpoint:cp_round3_tool_use ~now_s:35.8;
  check bool "persisting next round assistant supersedes pending deferred tool results" true
    (Cadence.take_deferred paced = None);
  check bool "tool results persist once min_interval_sec has elapsed" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_round2_results ~now_s:36.0 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_tool_results_appended
    ~checkpoint:cp_round2_results ~now_s:36.0;
  (* extra_messages under min_interval_sec > 0 is paced and recorded for flush. *)
  (match
     Cadence.decide paced ~stage:Agent_core.Agent.After_context_injection
       ~checkpoint:cp_ctx_extra_msgs ~now_s:36.5 ~min_interval_sec:30.0
   with
   | Cadence.Skip (Cadence.Within_min_interval _) -> ()
   | Cadence.Persist | Cadence.Skip _ ->
     fail "expected extra_messages context injection within interval to be paced");
  check bool "deferred extra_messages checkpoint is queued" true
    (Option.is_some (Cadence.take_deferred paced));
  (* Non-StopToolUse stop_reason (e.g. MaxTokens -> Retry_without_thinking) resets pacing. *)
  let cp_terminal = make_msgs (msgs_results @ [ assistant_final ]) in
  Cadence.observe_assistant_stop_reason paced ~stop_reason:Llm_provider.Types.MaxTokens;
  check bool "terminal non-tool assistant response always persists" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_assistant_collected
       ~checkpoint:cp_terminal ~now_s:37.0 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_assistant_collected
    ~checkpoint:cp_terminal ~now_s:37.0;
  check bool "Retry_without_thinking after MaxTokens gets a fresh pacing budget" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_round2_results ~now_s:37.5 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_tool_results_appended
    ~checkpoint:cp_round2_results ~now_s:37.5;
  check bool "input wait transition always persists" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_input_wait_changed
       ~checkpoint:cp_terminal ~now_s:38.0 ~min_interval_sec:30.0 = Cadence.Persist);
  check bool "rejected response drop always persists" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_rejected_response_dropped
       ~checkpoint:cp_results ~now_s:38.5 ~min_interval_sec:30.0 = Cadence.Persist);
  Cadence.record_persisted paced ~stage:Agent_core.Agent.After_rejected_response_dropped
    ~checkpoint:cp_results ~now_s:38.5;
  check bool "retry after dropped response resets pacing budget" true
    (Cadence.decide paced ~stage:Agent_core.Agent.After_tool_results_appended
       ~checkpoint:cp_round2_results ~now_s:39.0 ~min_interval_sec:30.0 = Cadence.Persist)
;;

(* Issue #25077: history snapshot ids arrive verbatim from the dashboard
   HTTP surface. A non-segment id must never reach the filesystem — delete
   reports it [refused], load reports [Not_found] — and a file outside the
   session directory must stay unreachable through either entry point. *)
let test_history_snapshot_id_containment () =
  let session_dir = temp_dir () in
  let outside = Filename.concat (Filename.dirname session_dir) "victim.json" in
  Fun.protect
    ~finally:(fun () ->
      (try Unix.unlink outside with Unix.Unix_error _ -> ());
      cleanup_dir session_dir)
    (fun () ->
      Fs_compat.save_file outside "outside-session";
      let escape = "../victim.json" in
      (match
         Keeper_checkpoint_store.delete_agent_core_history_files ~session_dir
           ~snapshot_ids:[ escape ]
       with
       | [ Keeper_checkpoint_store.History_refused refused ] ->
         check string "escaping id is reported refused" escape refused
       | results ->
         fail (Printf.sprintf "unexpected delete outcome count: %d" (List.length results)));
      check bool "file outside the session dir survives" true
        (Sys.file_exists outside);
      match
        Keeper_checkpoint_store.summarize_agent_core_history_file ~session_dir
          ~snapshot_id:escape ~latest:(fun _ -> None)
      with
      | Error Keeper_checkpoint_store.Not_found -> ()
      | Ok _ -> fail "escaping snapshot_id read succeeded"
      | Error _ ->
        fail "escaping snapshot_id read returned a non-Not_found error")

let test_history_link_keeps_transaction_until_cancelled_job_finishes () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let clock = Eio.Stdenv.clock env in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let session_id = "history-cancel" in
  let checkpoint turn_count = make_checkpoint ~session_id ~turn_count ~marker:(string_of_int turn_count) in
  save_ok ~session_dir (checkpoint 1) "seed";
  let canonical = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let history = Keeper_checkpoint_store.agent_core_history_path ~session_dir
    ~snapshot_id:(Keeper_checkpoint_store.agent_core_history_snapshot_id_of_checkpoint (checkpoint 1)) in
  let turn path =
    match Agent_core.Checkpoint_objects.head_of_string (Fs_compat.load_file path) with
    | Ok head -> head.header.turn_count
    | Error _ -> fail "checkpoint bytes were corrupted"
  in
  let caller_thread = Thread.id (Thread.self ()) in
  let entered = Atomic.make false in
  let observed_thread = Atomic.make None in
  let mutex = Mutex.create () in
  let condition = Condition.create () in
  let released = ref false in
  let release () =
    Mutex.lock mutex;
    released := true;
    Condition.broadcast condition;
    Mutex.unlock mutex
  in
  let before_link () =
    if Atomic.compare_and_set entered false true then (
      Atomic.set observed_thread (Some (Thread.id (Thread.self ())));
      if Thread.id (Thread.self ()) = caller_thread then
        fail "history link blocked the caller thread";
      Mutex.lock mutex;
      Fun.protect ~finally:(fun () -> Mutex.unlock mutex) (fun () ->
        while not !released do Condition.wait condition mutex done))
  in
  let context, context_u = Eio.Promise.create () in
  let first_done, first_done_u = Eio.Promise.create () in
  let next_done, next_done_u = Eio.Promise.create () in
  Keeper_checkpoint_store.For_testing.with_before_history_link before_link @@ fun () ->
  Fun.protect ~finally:release @@ fun () ->
  Eio.Fiber.fork ~sw (fun () ->
    let result = try
      Eio.Cancel.sub (fun cc ->
        Eio.Promise.resolve context_u cc;
        save_ok ~session_dir (checkpoint 2) "cancelled writer");
      Ok ()
    with Eio.Cancel.Cancelled _ -> Ok () | exn -> Error exn in
    Eio.Promise.resolve first_done_u result);
  Eio.Time.with_timeout_exn clock 2. (fun () ->
    while Option.is_none (Atomic.get observed_thread) do Eio.Time.sleep clock 0.001 done);
  check bool "history link runs on another system thread" true
    (Option.get (Atomic.get observed_thread) <> caller_thread);
  check int "canonical commit precedes history link" 2 (turn canonical);
  check int "previous history still exists while replacement pauses" 1 (turn history);
  Eio.Cancel.cancel (Eio.Promise.await context) (Failure "cancel history writer");
  Eio.Fiber.fork ~sw (fun () ->
    let result = try save_ok ~session_dir (checkpoint 3) "next writer"; Ok ()
      with exn -> Error exn in
    Eio.Promise.resolve next_done_u result);
  Eio.Time.sleep clock 0.01;
  check bool "cancelled writer waits for accepted link job" false (Eio.Promise.is_resolved first_done);
  check bool "next writer cannot leave transaction early" false (Eio.Promise.is_resolved next_done);
  check int "next writer cannot replace canonical during accepted link" 2 (turn canonical);
  release ();
  List.iter (fun promise ->
    match Eio.Time.with_timeout_exn clock 2. (fun () -> Eio.Promise.await promise) with
    | Ok () -> () | Error exn -> raise exn) [ first_done; next_done ];
  check int "next writer persists after lock release" 3 (turn canonical);
  check int "history follows the serialized next writer" 3 (turn history);
  check int "history remains a hardlink to committed bytes"
    (Unix.stat canonical).Unix.st_ino (Unix.stat history).Unix.st_ino

(* A busy one-domain pool holds the directory scan until its worker is free.
   This exercises the store entry point rather than only the pool wrapper. *)
let test_history_listing_waits_for_the_shared_pool () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  let previous = Domain_pool_ref.get () in
  Fun.protect ~finally:(fun () ->
    match previous with
    | None -> Domain_pool_ref.clear_for_tests ()
    | Some pool -> Domain_pool_ref.set pool) @@ fun () ->
  Domain_pool_ref.set pool;
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable @@ fun () ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let clock = Eio.Stdenv.clock env in
  let gate = Mutex.create () in
  Mutex.lock gate;
  let released = ref false in
  let release () =
    if not !released then (released := true; Mutex.unlock gate)
  in
  Fun.protect ~finally:release @@ fun () ->
  let worker_entered = Atomic.make false in
  let busy_done, busy_done_u = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
      Atomic.set worker_entered true;
      Mutex.lock gate;
      Mutex.unlock gate);
    Eio.Promise.resolve busy_done_u ());
  Eio.Time.with_timeout_exn clock 2. (fun () ->
    while not (Atomic.get worker_entered) do Eio.Time.sleep clock 0.001 done);
  let listing_started, listing_started_u = Eio.Promise.create () in
  let listing_done, listing_done_u = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve listing_started_u ();
    let files = Keeper_checkpoint_store.list_agent_core_history_files ~session_dir in
    Eio.Promise.resolve listing_done_u files);
  Eio.Promise.await listing_started;
  Eio.Time.sleep clock 0.1;
  check bool "history scan waits for the occupied shared pool" false
    (Eio.Promise.is_resolved listing_done);
  release ();
  Eio.Promise.await busy_done;
  check (list string) "empty session has no history" []
    (Eio.Time.with_timeout_exn clock 2. (fun () -> Eio.Promise.await listing_done))

let test_history_retention_after_syscall_offload () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let retained = File_setting.(read checkpoint_history_retained) in
  let checkpoint turn_count =
    { (make_checkpoint ~session_id:"history-retention" ~turn_count ~marker:"history")
      with created_at = 1000. +. float_of_int turn_count }
  in
  for turn = 1 to retained + 2 do save_ok ~session_dir (checkpoint turn) "history save" done;
  let files = Keeper_checkpoint_store.list_agent_core_history_files ~session_dir in
  check int "rolling history retains its exact existing window" retained (List.length files);
  let snapshot turn = Keeper_checkpoint_store.agent_core_history_snapshot_id_of_checkpoint (checkpoint turn) in
  check bool "oldest snapshot was pruned" false (List.mem (snapshot 1) files);
  check bool "second expired snapshot was pruned" false (List.mem (snapshot 2) files);
  check bool "oldest retained snapshot survives" true (List.mem (snapshot 3) files);
  check bool "newest snapshot survives" true (List.mem (snapshot (retained + 2)) files)

(* The window an operator sets has to reach the prune. [save_ok] reads the
   setting the way production does and hands it to the save, so these two
   counts are the whole path: a save that ignored [~history_retained], or a
   prune that clamped it to the shipped default, fails one of them. Both
   directions are checked because a clamp only shows up in one. *)
let widened_history_window = 5

let narrowed_history_window = 1

let test_history_window_follows_the_runtime_setting () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  let store_name = File_setting.checkpoint_history_retained.store_name in
  Fun.protect
    ~finally:(fun () ->
      Config_boot_overrides.clear store_name;
      cleanup_dir session_dir)
  @@ fun () ->
  let default_window =
    File_setting.(read checkpoint_history_retained)
  in
  let set_window window = Config_boot_overrides.set_typed store_name (Int window) in
  let retained_files () =
    List.length (Keeper_checkpoint_store.list_agent_core_history_files ~session_dir)
  in
  let checkpoint turn_count =
    { (make_checkpoint ~session_id:"history-setting" ~turn_count ~marker:"history")
      with created_at = 2000. +. float_of_int turn_count }
  in
  let next_turn = ref 0 in
  let save_one () =
    incr next_turn;
    save_ok ~session_dir (checkpoint !next_turn) "history save"
  in
  set_window widened_history_window;
  for _ = 1 to widened_history_window + 2 do save_one () done;
  check int "a window wider than the default keeps that many"
    widened_history_window (retained_files ());
  set_window narrowed_history_window;
  save_one ();
  check int "narrowing it cuts the history down on the very next save"
    narrowed_history_window (retained_files ());
  Config_boot_overrides.clear store_name;
  for _ = 1 to default_window + 1 do save_one () done;
  check int "a key taken out of the file puts the default window back"
    default_window (retained_files ())

let suites =
  [ ( "history snapshots"
    , [ test_case "history syscall retains transaction through cancellation" `Quick
            test_history_link_keeps_transaction_until_cancelled_job_finishes
      ; test_case "history listing waits for the shared pool" `Quick
            test_history_listing_waits_for_the_shared_pool
      ; test_case "history syscall retains exact rolling window" `Quick
            test_history_retention_after_syscall_offload
      ; test_case "history window follows the runtime setting" `Quick
            test_history_window_follows_the_runtime_setting
      ; test_case "history snapshot ids cannot reach outside the session" `Quick
            test_history_snapshot_id_containment
      ; test_case "mid-turn Turn_continues saves do not churn history snapshots" `Quick
            test_mid_turn_turn_continues_does_not_churn_history_snapshots
      ; test_case "mid-turn checkpoint cadence policy" `Quick
            test_checkpoint_cadence_policy
      ] )
  ]
