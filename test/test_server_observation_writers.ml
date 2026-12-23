(** A source's write reaches the readers of its own workspace, and a reader
    that raises changes neither the write nor its receipt. *)

open Alcotest
open Masc

module Input = Server_observation_input

let with_workspace f =
  Eio_main.run (fun env ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Keeper_approval.Audit.For_testing.reset_store ();
      Masc_test_deps.cleanup_test_workspace base_path;
      match previous_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ())
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        (* Test watchdog only; no product timeout or freshness SLA. *)
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
          f env state)))
;;

let record_gap base_path =
  Telemetry_coverage_gap.record
    ~masc_root:(Common.masc_dir_from_base_path ~base_path)
    ~source:"execution_receipt" ~producer:"isolated-trust-test"
    ~durable_store:"test-receipts" ~dashboard_surface:"/graphql"
    ~stale_reason:"test-gap" ~keeper_name:"piano" ()
;;

let test_actual_commit_inputs_and_listener_failure () =
  with_workspace (fun _env state ->
    let config = Mcp_server.workspace_config state in
    let other_base = Filename.concat config.base_path "other-workspace" in
    let inputs = ref [] and other_inputs = ref [] in
    Eio.Switch.run (fun sw ->
      Input.subscribe ~sw ~base_path:config.base_path (fun input -> inputs := input :: !inputs);
      Input.subscribe ~sw ~base_path:other_base (fun input -> other_inputs := input :: !other_inputs);
      let bad_gap = Telemetry_coverage_gap.subscribe_changed (fun _ -> raise Exit) in
      let bad_tool = Keeper_tool_call_log.subscribe_written (fun _ -> raise Exit) in
      let bad_audit = Keeper_approval.Audit.subscribe_written (fun _ -> raise Exit) in
      Eio.Switch.on_release sw (fun () -> bad_gap (); bad_tool (); bad_audit ());
      let gap_failures = Telemetry_coverage_gap.failed_notifications ()
      and tool_failures = Keeper_tool_call_log.failed_write_notifications ()
      and audit_failures = Keeper_approval.Audit.failed_write_notifications () in
      record_gap config.base_path;
      Keeper_tool_call_log.init ~base_path:config.base_path ();
      Keeper_tool_call_log.log_call ~keeper_name:"piano" ~tool_name:"test-tool"
        ~input:(`Assoc []) ~output_text:"test result" ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
      let receipt = Keeper_approval.Audit.record ~base_path:config.base_path
          ~keeper_name:"piano" ~event_type:Keeper_approval.Audit.Gate_allowed
          ~id:"isolated-audit" ~tool_name:"test-tool" () in
      check bool "listener failure preserves the typed audit receipt" true (Result.is_ok receipt.write_result);
      check bool "gap is durable despite a failed observer" true
        (Telemetry_coverage_gap.read_recent ~masc_root:(Workspace.masc_dir config) ~n:1 <> []);
      check bool "tool result is durable despite a failed observer" true
        (Option.is_some (Keeper_tool_call_log.read_latest ~keeper_name:"piano" ()));
      (match Keeper_approval.Audit.read_recent ~base_path:config.base_path
          ~keeper_name:"piano" ~n:1 () with
       | Ok rows -> check int "audit row is durable despite a failed observer" 1 (List.length rows)
       | Error error -> fail (Keeper_approval.Audit.read_error_to_string error));
      check bool "all three actual source identities reached the scoped subscriber" true
        (List.mem (Input.Telemetry_gap {source = Some Telemetry_unified_source.Execution_receipt; keeper = Some "piano"}) !inputs
         && List.mem (Input.Keeper_tool_call {keeper = "piano"}) !inputs
         && List.mem (Input.Keeper_approval_audit {keeper = "piano"; event = Keeper_approval.Audit.Gate_allowed}) !inputs);
      check int "gap notification failure is counted" (gap_failures + 1) (Telemetry_coverage_gap.failed_notifications ());
      check int "tool notification failure is counted" (tool_failures + 1) (Keeper_tool_call_log.failed_write_notifications ());
      check int "audit notification failure is counted" (audit_failures + 1) (Keeper_approval.Audit.failed_write_notifications ());
      check int "an unrelated workspace receives no input" 0 (List.length !other_inputs);
      let own_count = List.length !inputs in
      record_gap other_base;
      check int "another workspace's gap cannot wake this reader" own_count (List.length !inputs);
      check int "the exact owner of that gap receives it" 1 (List.length !other_inputs));
    let count = List.length !inputs in
    record_gap config.base_path;
    check int "normal switch release removes the source listeners" count (List.length !inputs))
;;

let test_actual_agent_and_log_inputs_preserve_writer_outcomes () =
  with_workspace (fun _env state ->
    let config = Mcp_server.workspace_config state in
    let other_config = Workspace.default_config
        (Filename.concat config.base_path "other-agent-store") in
    let own = ref [] and other = ref [] in
    let agent name last_seen : Masc_domain.agent = {
      id = None; name; agent_type = "review"; status = Masc_domain.Active;
      capabilities = []; current_task = None;
      session_bound_at = "2026-11-05T00:00:00Z"; last_seen; meta = None } in
    let path config = Filename.concat (Workspace.agents_dir config) "source-agent.json" in
    let write config ~previous next =
      match Workspace_agent_record.write_commit_result config (path config) ~previous next with
      | Ok _ -> () | Error detail -> fail detail in
    let first = agent "source-agent" "2026-11-05T01:00:00Z" in
    Eio.Switch.run (fun sw ->
      Input.subscribe ~sw ~base_path:config.base_path (fun input -> own := input :: !own);
      Input.subscribe ~sw ~base_path:other_config.base_path (fun input -> other := input :: !other);
      let bad_agent = Workspace_agent_record.subscribe_signal_changed (fun _ -> raise Exit) in
      let bad_log = Log.Ring.subscribe_published (fun change ->
        if String.equal change.entry.module_name "FailingRingObserver" then raise Exit) in
      Eio.Switch.on_release sw (fun () -> bad_agent (); bad_log ());
      let failed_agents = Workspace_agent_record.signal_observer_failures ()
      and failed_logs = Log.Ring.failed_publication_notifications () in
      write config ~previous:None first;
      check bool "actual agent write reaches its original workspace" true
        (List.mem (Input.Workspace_agent_signal {agent = "source-agent"}) !own);
      check int "another workspace does not receive the write" 0 (List.length !other);
      (match Workspace_utils_ops.read_agent_result config (path config) with
       | Ok stored -> check string "listener failure cannot erase the exact stored record"
           first.last_seen stored.Masc_domain.last_seen
       | Error _ -> fail "the stored agent record did not read back");
      let own_count = List.length !own in
      write other_config ~previous:None (agent "foreign-agent" "2026-11-05T01:00:00Z");
      check int "a foreign write cannot wake the original workspace" own_count (List.length !own);
      check bool "the foreign write retains its own exact source identity" true
        (List.mem (Input.Workspace_agent_signal {agent = "foreign-agent"}) !other);
      write config ~previous:(Some first) first;
      check int "an unchanged record creates no writer notification" own_count (List.length !own);
      Log.legacy_stderr ~level:Log.Info ~module_name:"UnrelatedLog" "unrelated source";
      check int "unrelated process logging is not a source input" own_count (List.length !own);
      Log.legacy_stderr ~level:Log.Error
        ~module_name:"FailingRingObserver" "original process selection source";
      check int "agent observer failures are counted without changing either write"
        (failed_agents + 2) (Workspace_agent_record.signal_observer_failures ());
      check int "ring observer failure is counted without changing the log operation"
        (failed_logs + 1) (Log.Ring.failed_publication_notifications ()));
    let count = List.length !own in
    write config ~previous:(Some first) (agent "source-agent" "2026-11-05T01:05:00Z");
    check int "normal release removes actual source subscriptions" count (List.length !own))
;;

let test_async_tool_commit_keeps_its_store_owner () =
  with_workspace (fun _env state ->
    let config = Mcp_server.workspace_config state in
    let other_base = Filename.concat config.base_path "other-store" in
    let own = ref 0 and other = ref 0 in
    (* Hold only the test flush daemon's clock. The actual append is drained
       through its production API after init replaces the global reader. *)
    let flush_clock = Eio_mock.Clock.make () in
    Eio.Switch.run (fun sw ->
      Input.subscribe ~sw ~base_path:config.base_path (fun input ->
        if input = Input.Keeper_tool_call {keeper = "piano"} then incr own);
      Input.subscribe ~sw ~base_path:other_base (fun input ->
        if input = Input.Keeper_tool_call {keeper = "piano"} then incr other);
      Keeper_tool_call_log.init ~base_path:config.base_path ();
      Keeper_tool_call_log.start_flush_fiber ~sw ~clock:flush_clock;
      Keeper_tool_call_log.log_call ~keeper_name:"piano" ~tool_name:"original-store-tool"
        ~input:(`Assoc []) ~output_text:"original-store-result"
        ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
      check int "the source row is actually queued" 1 (Keeper_tool_call_log.queued_count_for_testing ());
      check int "enqueue is not a commit notification" 0 !own;
      Keeper_tool_call_log.init ~base_path:other_base ();
      (match Keeper_tool_call_log.flush_committed () with
       | Keeper_tool_call_log.All_committed -> ()
       | Keeper_tool_call_log.All_committed_with_post_commit_failures _ -> fail "isolated append cleanup failed");
      check int "the original workspace receives its actual deferred commit" 1 !own;
      check int "reinitialization cannot reassign the old row's owner" 0 !other;
      let original = Dated_jsonl.open_store
          Dated_jsonl.Store.(at (root_of_base_path ~base_path:config.base_path) Root.Tool_calls) in
      let rows = Dated_jsonl.read_recent original 1 in
      check int "the acknowledged source row is in its exact original store" 1 (List.length rows);
      check bool "the replacement reader has no such committed row" true
        (Option.is_none (Keeper_tool_call_log.read_latest ~keeper_name:"piano" ())));
    check bool "normal release removes the test daemon's timer" false
      (Eio_mock.Clock.try_advance flush_clock))
;;

let () =
  run "server observation writers"
    [ "writers",
      [ test_case "actual commits preserve writer outcomes" `Quick
          test_actual_commit_inputs_and_listener_failure
      ; test_case "actual agent and log inputs preserve original writer outcomes" `Quick
          test_actual_agent_and_log_inputs_preserve_writer_outcomes
      ; test_case "async tool commit preserves its workspace owner" `Quick
          test_async_tool_commit_keeps_its_store_owner ] ]
;;
