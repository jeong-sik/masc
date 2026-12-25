open Masc
open Test_keeper_tool_call_log_fixture

let eio_env_test name fn =
  Alcotest.test_case name `Quick (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    fn env)

let test_async_append_defers_until_flush env =
  with_tmp_log_dir (fun _dir ->
    Eio.Switch.run (fun sw ->
      Keeper_tool_call_log.start_flush_fiber
        ~sw
        ~clock:(Eio.Stdenv.clock env);
      Keeper_tool_call_log.log_call
        ~keeper_name:"async-k"
        ~tool_name:"masc_status"
        ~input:(`Assoc [])
        ~output_text:"ok"
        ~wire_outcome:Tool_result.Ok
        ~duration_ms:1.0
        ();
      Alcotest.(check int)
        "record queued before background flush"
        1
        (Keeper_tool_call_log.queued_count_for_testing ());
      Alcotest.(check int)
        "queued record not visible before explicit flush"
        0
        (List.length (read_recent ~n:1 ()));
      Keeper_tool_call_log.flush_now ();
      Alcotest.(check int)
        "queue drained by explicit flush"
        0
        (Keeper_tool_call_log.queued_count_for_testing ());
      let entries = read_recent ~n:1 () in
      Alcotest.(check int) "record persisted after flush" 1 (List.length entries);
      match entries with
      | [ entry ] ->
        Alcotest.(check (option string))
          "keeper persisted"
          (Some "async-k")
          (Safe_ops.json_string_opt "keeper" entry)
      | _ -> Alcotest.fail "expected exactly one entry"))

let test_board_fact_commits_before_async_mcp_return env =
  with_tmp_log_dir (fun _dir ->
    Eio.Switch.run (fun sw ->
      Keeper_tool_call_log.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
      let fact = board_comment_fact 'a' in
      let typed_result = Tool_result.make_ok ~tool_name:"masc_board_comment"
          ~start_time:(Tool_timing.start ()) ~metadata:(Board_tool_evidence.metadata fact) () in
      (* Official-client MCP supplies its original typed result without a
         native invocation carrier or an explicit commit callback. *)
      Keeper_tool_call_log.log_call ~keeper_name:"async-board-keeper"
        ~tool_name:"masc_board_comment" ~input:(`Assoc []) ~output_text:"committed comment"
        ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ~typed_result
        ~execution_id:(Ids.Execution_id.of_string "exec-async-board") ();
      Alcotest.(check int) "Board evidence never enters the lossy queue" 0
        (Keeper_tool_call_log.queued_count_for_testing ());
      match read_recent ~keeper_name:"async-board-keeper" () with
      | [ row ] ->
        Alcotest.(check string) "the original producer fact is already durable"
          (Board_tool_evidence.to_yojson fact |> Yojson.Safe.to_string)
          (Yojson.Safe.Util.member "board_action_evidence" row |> Yojson.Safe.to_string)
      | _ -> Alcotest.fail "MCP Board evidence is not readable before any background flush"))

exception Post_commit_guard_failure

let test_async_append_guard_commit_boundary env =
  with_tmp_log_dir (fun _dir ->
    Eio.Switch.run (fun sw ->
      Keeper_tool_call_log.start_flush_fiber
        ~sw ~clock:(Eio.Stdenv.clock env);
      let keeper_name = "guard-k" in
      Keeper_tool_call_log.log_call ~keeper_name ~tool_name:"masc_status"
        ~input:(`Assoc []) ~output_text:"ready" ~wire_outcome:Tool_result.Ok
        ~duration_ms:1.0 ();
      Fun.protect
        ~finally:(fun () -> Dated_jsonl.set_append_guard (fun run -> run ()))
        (fun () ->
          Dated_jsonl.set_append_guard (fun _run -> ());
          (match Keeper_tool_call_log.flush_now () with
           | () -> Alcotest.fail "skipped append must not report flush success"
           | exception Dated_jsonl.Append_guard_skipped -> ());
          Alcotest.(check int) "uncommitted row remains queued" 1
            (Keeper_tool_call_log.queued_count_for_testing ());
          Dated_jsonl.set_append_guard (fun run ->
            run (); raise Post_commit_guard_failure);
          (match Keeper_tool_call_log.flush_now () with
           | () -> Alcotest.fail "post-commit failure must propagate"
           | exception Post_commit_guard_failure -> ());
          Alcotest.(check int) "committed row is not queued again" 0
            (Keeper_tool_call_log.queued_count_for_testing ());
          Dated_jsonl.set_append_guard (fun run -> run ());
          Keeper_tool_call_log.flush_now ();
          let rows = read_recent ~n:10 () |> List.filter (fun row ->
            Safe_ops.json_string_opt "keeper" row = Some keeper_name
            && Safe_ops.json_string_opt "tool" row = Some "masc_status") in
          Alcotest.(check int) "exactly one tool-call row survives" 1 (List.length rows))))

let test_committed_flush_distinguishes_post_commit_failure ~pending_failure env =
  with_tmp_log_dir (fun _dir ->
    Eio.Switch.run (fun sw ->
      Keeper_tool_call_log.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
      let keeper_name = "flush-frontier-k" in
      List.iter (fun tool_name ->
        Keeper_tool_call_log.log_call ~keeper_name ~tool_name ~input:(`Assoc [])
          ~output_text:"same" ~input_fingerprint:"input" ~output_fingerprint:"output"
          ~wire_outcome:Tool_result.Ok ~duration_ms:0. ()) ["first"; "second"];
      Fun.protect
        ~finally:(fun () -> Dated_jsonl.set_append_guard (fun run -> run ()))
        (fun () ->
          let committed = ref false in
          Dated_jsonl.set_append_guard (fun run ->
            if pending_failure && !committed
            then ()
            else (run (); committed := true; raise Post_commit_guard_failure));
          let flushed =
            try Ok (Keeper_tool_call_log.flush_committed ()) with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> Error exn
          in
          if pending_failure then (
            Alcotest.(check bool) "uncommitted row prevents a completed receipt" true
              (Result.is_error flushed);
            Alcotest.(check int) "the uncommitted row is retained" 1
              (Keeper_tool_call_log.queued_count_for_testing ()))
          else (
            Alcotest.(check bool) "all committed rows permit frontier advancement" true
              (Result.is_ok flushed);
            Alcotest.(check int) "drain continues beyond post-commit failure" 0
              (Keeper_tool_call_log.queued_count_for_testing ());
            match flushed with
            | Ok (All_committed_with_post_commit_failures _) -> ()
            | Ok All_committed -> Alcotest.fail "maintenance failure must remain observable"
            | Error exn -> raise exn);
          Dated_jsonl.set_append_guard (fun run -> run ());
          Keeper_tool_call_log.flush_now ();
          Alcotest.(check int) "both rows persist once after recovery" 2
            (List.length (read_recent ~keeper_name ~n:10 ())))))
;;

let test_commit_callback_bypasses_async_queue ~success env =
  with_tmp_log_dir (fun _dir ->
    Eio.Switch.run (fun sw ->
      Keeper_tool_call_log.start_flush_fiber
        ~sw
        ~clock:(Eio.Stdenv.clock env);
      let committed = ref false in
      Keeper_tool_call_log.log_call
        ~keeper_name:"chat-k"
        ~tool_name:"masc_status"
        ~input:(`Assoc [])
        ~output_text:"ready"
        ~wire_outcome:(if success then Tool_result.Ok else Tool_result.Error)
        ~duration_ms:1.0
        ~on_committed:(fun () ->
          (* Publication may trigger an immediate history read from here. *)
          Alcotest.(check int) "row readable inside publication callback" 1
            (List.length (read_recent ~n:1 ()));
          committed := true)
        ();
      Alcotest.(check bool) "callback observed committed row" true !committed;
      Alcotest.(check int)
        "committed row did not enter async queue"
        0
        (Keeper_tool_call_log.queued_count_for_testing ());
      Alcotest.(check int)
        "committed row is immediately readable"
        1
        (List.length (read_recent ~n:1 ()))))

(* The one pool worker is held, so the call waits for its row when the
   cancellation arrives. *)
let test_a_call_cancelled_while_the_pool_builds_its_row_keeps_the_row env =
  with_tmp_log (fun () ->
    Eio.Switch.run @@ fun sw ->
    let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Domain_pool_ref.set pool;
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
    let started, job_started = Eio.Promise.create () in
    let go, release_job = Eio.Promise.create () in
    let calling, call_started = Eio.Promise.create () in
    let committed = ref false in
    Eio.Fiber.all
      [ (fun () ->
          Domain_pool.submit_cpu ~name:"holds the worker" pool (fun () ->
            Eio.Promise.resolve job_started ();
            Eio.Promise.await go))
      ; (fun () ->
          Eio.Promise.await started;
          match
            Eio.Cancel.sub (fun cancellation ->
              Eio.Promise.resolve call_started cancellation;
              Keeper_tool_call_log.log_call ~keeper_name:"cancelled-k" ~tool_name:"Read"
                ~input:(`Assoc [ "path", `String "a.txt" ]) ~output_text:"the answer"
                ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok
                ~on_committed:(fun () -> committed := true) ();
              Eio.Fiber.check ())
          with
          | () -> Alcotest.fail "the call was not cancelled"
          | exception Eio.Cancel.Cancelled _ -> ())
      ; (fun () ->
          let cancellation = Eio.Promise.await calling in
          Eio.Fiber.yield ();
          Eio.Cancel.cancel cancellation (Failure "the turn stopped");
          Eio.Promise.resolve release_job ())
      ];
    Alcotest.(check bool) "the caller was told of the commit" true !committed;
    match read_recent ~keeper_name:"cancelled-k" () with
    | [ row ] ->
      Alcotest.(check (option string)) "the row carries the output" (Some "the answer")
        (Safe_ops.json_string_opt "output" row)
    | rows -> Alcotest.failf "the ledger holds %d rows, not 1" (List.length rows))
;;

(* The row is in the ledger before anyone is told, and a call stopped while
   the one it tells keeps it waiting ends there. *)
let test_a_stopped_call_does_not_wait_for_whom_it_tells () =
  with_tmp_log (fun () ->
    let telling, told = Eio.Promise.create () in
    let ended =
      Eio.Fiber.first
        (fun () ->
          Keeper_tool_call_log.log_call ~keeper_name:"stopped-k" ~tool_name:"Read"
            ~input:(`Assoc [ "path", `String "a.txt" ]) ~output_text:"the answer"
            ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok
            ~on_committed:(fun () ->
              Eio.Promise.resolve told ();
              Eio.Fiber.await_cancel ()) ();
          `Reader_answered)
        (fun () -> Eio.Promise.await telling; `Stopped)
    in
    Alcotest.(check bool) "the call ended when it was stopped" true (ended = `Stopped);
    Alcotest.(check int) "its row is in the ledger" 1
      (List.length (read_recent ~keeper_name:"stopped-k" ())))
;;

let test_commit_observers_keep_durable_occurrences_and_fiber_scopes env =
  with_tmp_log (fun () -> Eio.Switch.run (fun sw ->
    Keeper_tool_call_log.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
    let first = Ids.Execution_id.generate () and second = Ids.Execution_id.generate () in
    let observe expected node target (receipt : Keeper_tool_call_log.committed_call) =
      let id = match receipt.execution_id with Some id -> id | None -> Alcotest.fail "committed source execution is missing" in
      Alcotest.(check bool) "original physical execution identity" true (Ids.Execution_id.equal expected id);
      Alcotest.(check (option string)) "original native node identity" node receipt.composition_node_id;
      let rows = read_recent ~keeper_name:"observed-k" () in
      Alcotest.(check bool) "observation follows readable durable append" true
        (List.exists (fun row -> Yojson.Safe.Util.member "execution_id" row = `String (Ids.Execution_id.to_string id)) rows);
      target := receipt :: !target in
    let left = ref [] and right = ref [] in
    let first_observer = Keeper_tool_call_log.make_commit_observer (observe first None left) in
    let second_observer = Keeper_tool_call_log.make_commit_observer (observe second (Some "original-child") right) in
    let append ?composition_node_id ?on_committed execution_id =
      Keeper_tool_call_log.log_call ~keeper_name:"observed-k" ~tool_name:"Read"
        ~input:(`Assoc []) ~output_text:"original bytes" ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok
        ~execution_id ~tool_use_id:"" ?composition_node_id ?on_committed () in
    Eio.Fiber.both
      (fun () -> Keeper_tool_call_log.with_commit_observer first_observer (fun () ->
        Eio.Fiber.yield (); append first))
      (fun () -> Keeper_tool_call_log.with_commit_observer second_observer (fun () ->
        Eio.Fiber.yield (); append ~composition_node_id:"original-child" second));
    append ~on_committed:(fun () -> ()) (Ids.Execution_id.generate ());
    Alcotest.(check int) "first scope sees only its own source" 1 (List.length !left);
    Alcotest.(check int) "second scope sees only its own source" 1 (List.length !right);
    Alcotest.(check int) "physical calls are not duplicated" 3 (List.length (read_recent ~keeper_name:"observed-k" ()));
    Alcotest.(check int) "durable observations bypass the asynchronous queue" 0
      (Keeper_tool_call_log.queued_count_for_testing ())))
;;

let test_commit_observer_capture_retains_scope_and_absence () =
  with_tmp_log (fun () ->
    let left = ref [] and right = ref [] in
    let first = Keeper_tool_call_log.make_commit_observer (fun event -> left := event :: !left) in
    let second = Keeper_tool_call_log.make_commit_observer (fun event -> right := event :: !right) in
    let append execution_id =
      Keeper_tool_call_log.log_call ~keeper_name:"actor-observed-k" ~tool_name:"Read"
        ~input:(`Assoc []) ~output_text:"original bytes" ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok
        ~execution_id ~on_committed:(fun () -> ()) () in
    let captured_id = Ids.Execution_id.generate () in
    let captured = Keeper_tool_call_log.with_commit_observer first (fun () ->
      Keeper_tool_call_log.capture_commit_observer (fun () -> append captured_id)) in
    let absent = Keeper_tool_call_log.capture_commit_observer (fun () -> append (Ids.Execution_id.generate ())) in
    Keeper_tool_call_log.with_commit_observer second (fun () ->
      captured (); absent (); append (Ids.Execution_id.generate ()));
    Alcotest.(check int) "actor handoff retains exactly the original observer" 1 (List.length !left);
    Alcotest.(check bool) "handoff preserves the physical identity" true
      (match !left with
       | [{Keeper_tool_call_log.execution_id=Some id;_}] -> Ids.Execution_id.equal id captured_id
       | [] | [{execution_id=None;_}] | _ :: _ :: _ -> false);
    Alcotest.(check int) "absent captured scope never borrows actor ambient observation" 1 (List.length !right);
    Alcotest.(check int) "all original durable calls remain" 3
      (List.length (read_recent ~keeper_name:"actor-observed-k" ())))
;;

let test_commit_observer_failure_preserves_commit_and_callback () =
  with_tmp_log (fun () ->
    let observer = Keeper_tool_call_log.make_commit_observer (fun _ -> failwith "fixture observer delivery failure") in
    let notified = ref false in
    Keeper_tool_call_log.with_commit_observer observer (fun () ->
      Keeper_tool_call_log.log_call ~keeper_name:"observer-failure" ~tool_name:"Read"
        ~input:(`Assoc []) ~output_text:"committed bytes" ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok
        ~execution_id:(Ids.Execution_id.generate ()) ~on_committed:(fun () -> notified := true) ());
    Alcotest.(check int) "coverage gap is explicit" 1 (Keeper_tool_call_log.failed_commit_deliveries observer);
    Alcotest.(check bool) "original completion callback still runs" true !notified;
    Alcotest.(check int) "committed physical effect evidence is retained" 1
      (List.length (read_recent ~keeper_name:"observer-failure" ())))
;;

let test_commit_observer_never_invents_failed_append_evidence () =
  with_tmp_corrupt_tool_call_store (fun ~dir:_ ~masc_root:_ ->
    let observed = ref 0 in
    let observer = Keeper_tool_call_log.make_commit_observer (fun _ -> incr observed) in
    let result =
      try
        Keeper_tool_call_log.with_commit_observer observer (fun () ->
          Keeper_tool_call_log.log_call ~keeper_name:"uncommitted-k" ~tool_name:"Read"
            ~input:(`Assoc []) ~output_text:"not committed" ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok ());
        Ok ()
      with
      | Eio.Cancel.Cancelled _ as error -> raise error
      | error -> Error error in
    (match result with Error _ -> () | Ok () -> Alcotest.fail "required observation used an unavailable store");
    Alcotest.(check int) "no physical commit was invented" 0 !observed)
;;

let test_commit_callback_fails_closed_without_store () =
  Keeper_tool_call_log.reset_for_testing ();
  let raised =
    try
      Keeper_tool_call_log.log_call
        ~keeper_name:"chat-k"
        ~tool_name:"masc_status"
        ~input:(`Assoc [])
        ~output_text:"unavailable"
        ~wire_outcome:Tool_result.Ok
        ~duration_ms:1.0
        ~on_committed:(fun () -> Alcotest.fail "callback must not run")
        ();
      false
    with _ -> true
  in
  Alcotest.(check bool) "required commit fails closed" true raised

let test_failed_flush_keeps_the_row_and_frontier env =
  with_tmp_corrupt_tool_call_store (fun ~dir:_ ~masc_root ->
    Eio.Switch.run (fun sw ->
      Keeper_tool_call_log.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
      Keeper_tool_call_log.log_call ~keeper_name:"alice" ~tool_name:"pending"
        ~input:(`Assoc []) ~output_text:"answer" ~wire_outcome:Tool_result.Ok ~duration_ms:0. ();
      let failed = match Keeper_tool_call_log.flush_now () with
        | () -> false
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception _ -> true in
      Alcotest.(check bool) "write failure is not reported as a successful flush" true failed;
      Alcotest.(check int) "failed row remains queued" 1 (Keeper_tool_call_log.queued_count_for_testing ());
      (match Keeper_tool_call_log.current_frontier ~keeper_name:"alice" with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "unreadable ledger supplied a successful frontier");
      Unix.unlink (Filename.concat masc_root "tool_calls");
      Fs_compat.mkdir_p (Filename.concat masc_root "tool_calls");
      Keeper_tool_call_log.flush_now ();
      Alcotest.(check int) "repair commits the retained row once" 1
        (List.length (read_recent ~keeper_name:"alice" ~n:10 ()));
      Alcotest.(check int) "successful repair drains the queue" 0
        (Keeper_tool_call_log.queued_count_for_testing ())))
;;

let suites =
  [ ( "async_append"
    , [ eio_env_test "committed flush reports maintenance failures after draining"
            (test_committed_flush_distinguishes_post_commit_failure ~pending_failure:false)
      ; eio_env_test "committed flush fails with an uncommitted row"
            (test_committed_flush_distinguishes_post_commit_failure ~pending_failure:true)
      ; eio_env_test "append guard preserves commit and queue boundaries"
            test_async_append_guard_commit_boundary
      ; eio_env_test "append queues until flush when async fiber is active"
            test_async_append_defers_until_flush
      ; eio_env_test "Board MCP fact commits before background flush"
            test_board_fact_commits_before_async_mcp_return
      ; eio_env_test "failed flush retains its row and publishes no frontier"
            test_failed_flush_keeps_the_row_and_frontier
      ; eio_env_test "commit callback runs after synchronous readable append"
            (test_commit_callback_bypasses_async_queue ~success:true)
      ; eio_env_test "failed tool row commits before publication"
            (test_commit_callback_bypasses_async_queue ~success:false)
      ; eio_env_test "a call cancelled while the pool builds its row keeps the row"
            test_a_call_cancelled_while_the_pool_builds_its_row_keeps_the_row
      ; eio_test "a stopped call does not wait for whom it tells"
            test_a_stopped_call_does_not_wait_for_whom_it_tells
      ; eio_env_test "durable commit observations retain original identities and fiber scopes"
            test_commit_observers_keep_durable_occurrences_and_fiber_scopes
      ; eio_test "actor handoff retains original observer scope and explicit absence"
            test_commit_observer_capture_retains_scope_and_absence
      ; eio_test "observer delivery failure preserves commit and original callback"
            test_commit_observer_failure_preserves_commit_and_callback
      ; eio_test "failed append emits no committed observation"
            test_commit_observer_never_invents_failed_append_evidence
      ; eio_test "commit callback fails closed without store"
            test_commit_callback_fails_closed_without_store
      ] )
  ]
