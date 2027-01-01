(* What the success handler does with a turn that ended without an error: the
   rows it writes, the start it hands to the next execution, and the failure
   it clears. *)

open Test_keeper_terminal_reason_typed_fixture
module Meta_store = Masc.Keeper_meta_store
module Registry = Masc.Keeper_registry
module Success = Masc.Keeper_unified_turn_success
module Spend = Masc.Keeper_turn_spend
module Trust = Masc.Keeper_runtime_trust_snapshot.For_testing

let member = Yojson.Safe.Util.member

let write_meta config meta =
  match Meta_store.replace_snapshot config meta with
  | Ok () -> ()
  | Error err -> failwith ("write_meta failed: " ^ err)
;;

let install_owners ~sw config =
  match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
  | Ok _ -> ()
  | Error error -> failwith (Masc.Keeper_owner_registry.install_error_to_string error)
;;

(* A registered Keeper in a workspace of its own, with a loaded runtime. *)
let with_running_keeper name f =
  with_loaded_runtime ~toml:one_runtime_toml
  @@ fun dir ->
  let config = Masc.Workspace.default_config dir in
  ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
  let meta = keeper_meta name in
  write_meta config meta;
  Eio.Switch.run
  @@ fun sw ->
  install_owners ~sw config;
  let entry = Registry.For_testing.register ~base_path:config.base_path meta.name meta in
  Fun.protect ~finally:(fun () -> ignore (Registry.unregister_exact entry))
  @@ fun () -> f config meta
;;

let handle ?(keeper_turn_id = 1) ?(spend = []) ?settled_start ?usage ?(usage_reported = true)
      ?inference_telemetry ~stop_reason config meta =
  let result =
    { (run_result ~stop_reason ?usage ()) with
      runtime_id = "test_provider.test-model"
    ; usage_reported
    ; inference_telemetry
    ; turn_outcome =
        Masc.Keeper_turn_outcome.of_result_surface ~response_text:"done" stop_reason
    }
  in
  let (Success.Completed updated) =
    Success.handle
      ~config
      ~meta
      ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
      ~observation:
        (Masc.Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta)
      ~latency_ms:1
      ~degraded_retry_applied:None
      ~degraded_retry_deferred:None
      ~keeper_turn_id
      ~spend
      ~settled_start
      (Masc.Keeper_execution_outcome.create ~lane:Masc.Keeper_execution_outcome.Direct result)
  in
  updated
;;

let input_required =
  Runtime_agent.InputRequired
    { turns_used = 1
    ; request =
        { request_id = "input-fixture"
        ; participant_name = None
        ; question = "Choose the fixture"
        ; schema = None
        ; timeout_s = None
        ; created_at = 1000.
        }
    }
;;

let test_the_turn_is_stored () =
  with_temp_dir "keeper-turn-stored"
  @@ fun dir ->
  let config = Masc.Workspace.default_config dir in
  write_meta config (keeper_meta "turn-stored");
  let read () =
    match Meta_store.read_meta config "turn-stored" with
    | Ok (Some meta) -> meta
    | Ok None -> failwith "the meta is gone"
    | Error err -> failwith ("read_meta failed: " ^ err)
  in
  let original_meta = read () in
  let updated_meta =
    KMC.map_usage
      (fun usage -> { usage with total_turns = usage.total_turns + 1; last_turn_ts = 12345.0 })
      original_meta
  in
  let returned =
    Eio_main.run
    @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Switch.run
    @@ fun sw ->
    install_owners ~sw config;
    Success.For_testing.persist_terminal_turn_meta ~config ~original_meta ~updated_meta
  in
  let turns (meta : KMC.keeper_meta) = meta.runtime.usage.total_turns in
  Alcotest.(check int) "returned" (turns updated_meta) (turns returned);
  Alcotest.(check int) "stored" (turns updated_meta) (turns (read ()))
;;

let only_metrics_row config name =
  match
    Dated_jsonl.read_recent_result (Masc.Keeper_types_support.keeper_metrics_store config name) 1
  with
  | Ok [ Dated_jsonl.Parsed row ] -> row
  | Ok [ Dated_jsonl.Malformed_json { detail; _ } ] -> failwith ("malformed metrics row: " ^ detail)
  | Ok _ -> failwith "expected one durable metrics row"
  | Error error -> failwith (Dated_jsonl.read_error_to_string error)
;;

(* A checkpoint and a request for input both stop before an ordinary
   completion. Only the second asks a person for anything, and every reader
   has to keep them apart: the decision row, the trust snapshot, and the
   receipt it falls back to when no decision row was kept. *)
let check_stop ~stop_reason ~code ~action ~answered config (meta : KMC.keeper_meta) =
  let updated : KMC.keeper_meta = handle ~stop_reason config meta in
  let module Pulse = Masc.Keeper_turn_pulse in
  let check_chat () =
    match Pulse.get ~base_path:config.base_path ~keeper_name:meta.name with
    | Some { slots = [ slot ]; last_answer; _ } ->
      check "the direct turn counts once" (slot.causes.chat = 1 && slot.tally.ok = 1);
      check "the direct turn neither failed nor rested"
        (slot.tally.failed = 0 && slot.tally.rested = 0);
      check "only an answer supplies a runtime" (Option.is_some last_answer = answered)
    | Some _ | None -> Alcotest.fail "expected one chat pulse slot"
  in
  check_chat ();
  Pulse.reset_for_tests ();
  Pulse.seed_from_decision_log ~config ~keeper_name:meta.name ();
  check_chat ();
  let metrics = only_metrics_row config meta.name in
  check "metrics: the unified turn id" (member "keeper_turn_id" metrics = `Int 1);
  check
    "metrics: a readable backlog is authoritative"
    (member "backlog_observation_authoritative" metrics = `Bool true);
  check "metrics: nothing to claim" (member "claimable_task_count" metrics = `Int 0);
  let decision = last_decision_row config meta.name in
  let terminal = member "terminal_reason" decision in
  check "decision: code" (member "code" terminal = `String code);
  check "decision: what a person does" (member "next_action" terminal = action);
  let stop = `String (R.stop_reason_to_string stop_reason) in
  check "decision: the stop itself" (member "stop_reason" (member "telemetry" decision) = stop);
  check "the turn and its telemetry agree on the control outcome"
    (member "outcome" decision = `String code
     && member "outcome" (member "telemetry" decision) = `String code);
  let latest_terminal_reason () =
    Trust.snapshot_json_inner_with_pending_reader
      ~read_pending:(fun ~base_path:_ -> Ok [])
      ~config
      ~meta:updated
    |> member "latest_terminal_reason"
  in
  check "trust: the decision row" (latest_terminal_reason () = terminal);
  let receipt =
    { base_receipt with
      keeper_name = meta.name
    ; outcome = `Ok
    ; trace_id = Keeper_id.Trace_id.to_string updated.runtime.trace_id
    ; stop_reason = Some stop_reason
    ; terminal_reason = R.terminal_reason_of_stop_reason stop_reason
    }
  in
  let row = R.to_json receipt in
  check "receipt: code" (member "terminal_reason_code" row = `String code);
  check "receipt: the stop itself" (member "stop_reason" row = stop);
  Alcotest.(check bool)
    "receipt: only a request for input blocks"
    (action <> `Null)
    (Server_dashboard_http_composite_claims.composite_execution_blocked row);
  R.append config receipt;
  Sys.remove (Masc.Keeper_types_support.keeper_decision_log_path config meta.name);
  let from_receipt = latest_terminal_reason () in
  check "trust without a decision row: code" (member "code" from_receipt = `String code);
  check
    "trust without a decision row: what a person does"
    (member "next_action" from_receipt = action)
;;

let test_a_checkpoint () =
  with_running_keeper "stop-checkpoint"
    (check_stop
       ~stop_reason:
         (Runtime_agent.Yielded_to_durable_stimulus { turns_used = 53; provider_turn_ordinal = 17 })
       ~code:"checkpoint"
       ~answered:true
       ~action:`Null)
;;

let test_a_request_for_input () =
  with_running_keeper "stop-input"
    (check_stop
       ~stop_reason:input_required
       ~code:"input_required"
       ~answered:false
       ~action:(`String "provide_input_or_decline"))
;;

(* A success whose rows land hands the execution's start back, so the Keeper's
   next execution does not read the ledger and the raw row left after it stays
   unsettled. A success whose rows the ledger declines keeps the start, so the
   next execution reads the ledger and settles that row. Without a terminal
   ordinal a reading belongs to its original attempt. *)
let check_resolved_rows ~stop_reason ~turn_reads ~appends_declined ~expected
      (config : Masc.Workspace.config) (meta : KMC.keeper_meta)
  =
  let masc_root = Common.masc_dir_from_base_path ~base_path:config.base_path in
  let start_execution () =
    Masc.Keeper_unsettled_spend.settle_before_execution
      ~cursor:meta.runtime.usage_cursor
      ~masc_root
      ~agent_name:meta.name
      ~created_at:meta.created_at
  in
  let settled_start =
    match start_execution () with
    | Some start -> start
    | None -> failwith "a settled ledger hands the execution a start"
  in
  let reading : Masc.Keeper_usage_resolution.sample =
    { input_tokens = 50
    ; output_tokens = 5
    ; cache_creation_input_tokens = Some 0
    ; cache_read_input_tokens = Some 0
    ; cost_usd = None
    }
  in
  let leave_raw_row ~keeper_turn_id =
    match
      Masc.Keeper_hooks_agent_core.emit_cost_event
        ~masc_root
        ~agent_name:meta.name
        ~task_id:None
        ~trace_id:("trace-" ^ meta.name)
        ~keeper_turn_id
        ~agent_core_turn_ordinal:1
        ~model:"test-model"
        ~usage:(Some reading)
        ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
        ~spend_observation:
          (Masc.Keeper_spend_observation.Agent_core_response
             { response_id = ""; ordinal = 1; model = "test-model"; usage = Some reading })
        ~runtime_attempt:("run-left", "test_provider.test-model", 0)
        ()
    with
    | Ok () -> ()
    | Error (_ : Masc.Keeper_hooks_agent_core.append_failure) ->
      failwith "the raw row was not written"
  in
  let spend =
    if not turn_reads
    then []
    else (
      (* AfterTurn writes the reading's raw row as the spend takes it. *)
      leave_raw_row ~keeper_turn_id:1;
      match
        Spend.observe_agent_core_response
          (Spend.start_attempt
             Spend.empty
             ~routing_run_id:"run-left"
             ~runtime_id:"test_provider.test-model"
             ~lane_attempt_index:0)
          ~response_id:""
          ~ordinal:1
          ~model:"test-model"
          (Some reading)
      with
      | Ok spend -> Spend.attempts spend
      | Error Spend.No_attempt_started -> failwith "the reading found no attempt")
  in
  if appends_declined then Dated_jsonl.set_append_guard (fun (_ : unit -> unit) -> ());
  let (_ : KMC.keeper_meta) =
    Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
    @@ fun () ->
    handle
      ~spend
      ~settled_start
      ~usage:{ Agent_core.Types.zero_api_usage with input_tokens = 100; output_tokens = 10 }
      ~stop_reason
      config
      meta
  in
  if not turn_reads then leave_raw_row ~keeper_turn_id:2;
  ignore (start_execution () : Masc.Keeper_unsettled_spend.settled_start option);
  let resolved =
    Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10
    |> List.filter (fun json ->
      match Cost_ledger.of_json json with
      | Ok { Cost_ledger.usage_projection = Cost_ledger.Raw_observation _; _ } -> false
      | Ok
          { usage_projection =
              Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _
          ; _
          } -> true
      | Error error -> failwith (Cost_ledger.decode_error_to_string error))
  in
  Alcotest.(check int) "resolved rows after the next start" expected (List.length resolved)
;;

let completed = Runtime_agent.Completed { provider_turn_ordinal = 1 }

let test_a_streamed_reading_with_no_terminal_usage () =
  with_running_keeper "stream-spend"
  @@ fun (config : Masc.Workspace.config) (meta : KMC.keeper_meta) ->
  let started = Spend.start_attempt Spend.empty ~routing_run_id:"run"
      ~runtime_id:"test_provider.test-model" ~lane_attempt_index:0 in
  let count : Masc.Keeper_client_usage_report.counts =
    { input_tokens = 260; output_tokens = 3; cache_read_input_tokens = Some 170
    ; cache_creation_input_tokens = None; cost_usd = None } in
  let report : Masc.Keeper_client_usage_report.t =
    { official_turn = 1; response_id = "turn"; model = "test-model"
    ; conversation_id = "conversation"; position = Fresh
    ; usage_scope = Runtime_usage_scope.Conversation_cumulative
    ; count = Running_count count; vendor_total_tokens = None } in
  let capture_id = Agent_core_sha256.digest_string "prepared for this attempt" in
  let started = Spend.record_prompt_capture started (Some capture_id) |> Result.get_ok in
  let spend = Spend.observe_client_report started report |> Result.get_ok |> Spend.attempts in
  let telemetry = Agent_core.Types.with_reported_cache_usage
      ~cache_creation_input_tokens:None ~cache_read_input_tokens:None None in
  let updated = handle ~spend ~stop_reason:completed ~usage_reported:false
      ~inference_telemetry:telemetry config meta in
  let ledger = Cost_ledger.store_of_masc_root (Masc.Workspace.masc_dir config) in
  let json = match Dated_jsonl.read_recent ledger 10 with
    | [ json ] -> json
    | _ -> Alcotest.fail "the streamed reading must settle once"
  in
  let decoded = Result.get_ok (Cost_ledger.of_json json) in
  let usage = Cost_ledger.observed_usage decoded json in
  check "the ledger does not certify a terminal report"
    (member "terminal_usage_reported" json = `Bool false);
  check "the recorded spend is usable" (usage.input = Some 260 && usage.output = Some 3);
  check "the stream did not report writes"
    (Cost_ledger.observed_cache_tokens json = (Some 170, None));
  check "an unknown write is not a zero" (member "cache_miss_input_tokens" json = `Null);
  check "the missing price remains missing" (Option.is_none usage.price);
  check "the Keeper and the ledger count the same amount"
    (updated.runtime.usage.total_input_tokens - meta.runtime.usage.total_input_tokens = 260);
  let snapshot = only_metrics_row config meta.name in
  check "the winning attempt binds the settlement to its prompt"
    (member "prompt_capture_id" snapshot = `String (Agent_core_sha256.to_hex capture_id));
  check "the terminal response remains unmeasured" (member "usage_trust" snapshot = `String "missing");
  let decision = last_decision_row config meta.name |> member "telemetry" in
  check "terminal and stream evidence remain separate"
    (member "terminal_usage_reported" decision = `Bool false
     && member "usage_reported" decision = `Bool true);
  List.iter (fun row ->
    check "a resolved reading has its own trust" (member "usage_trust" row = `String "trusted");
    check "scope follows the stream" (member "usage_scope" row = `String "conversation_cumulative");
    check "the terminal response cannot erase stream reads" (member "cache_read_tokens" row = `Int 170))
    [ member "usage" snapshot; decision ]
;;

let test_resume_after_cancelled_turn () =
  with_running_keeper "resume-cut"
  @@ fun (config : Masc.Workspace.config) (meta : KMC.keeper_meta) ->
  let masc_root = Masc.Workspace.masc_dir config in
  let runtime_id = "test_provider.test-model" in
  let old : Masc.Keeper_client_usage_report.counts =
    { input_tokens = 260; output_tokens = 3; cache_read_input_tokens = Some 170
    ; cache_creation_input_tokens = None; cost_usd = None } in
  let start : Masc.Keeper_client_usage_report.t =
    { official_turn = 1; response_id = "first"; model = "test-model"
    ; conversation_id = "conversation"; position = Fresh
    ; usage_scope = Runtime_usage_scope.Conversation_cumulative
    ; count = Running_count old; vendor_total_tokens = None } in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  (match Masc.Keeper_hooks_agent_core.emit_cost_event
    ~masc_root ~agent_name:meta.name ~task_id:None ~trace_id ~keeper_turn_id:1
    ~agent_core_turn_ordinal:1 ~model:start.model ~usage:(Some old)
    ~usage_projection:(Cost_ledger.Raw_observation start.usage_scope)
    ~response_id:start.response_id ~conversation:(start.conversation_id, start.position)
    ~spend_observation:(Masc.Keeper_spend_observation.Client_report start)
    ~runtime_attempt:("cancelled-run", runtime_id, 0) () with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "missing raw reading");
  let settled_start = Masc.Keeper_unsettled_spend.settle_before_execution
      ~masc_root ~agent_name:meta.name ~created_at:meta.created_at
      ~cursor:meta.runtime.usage_cursor in
  let next = { start with position = Resumed; response_id = "second"; official_turn = 2
                      ; count = Running_count
                          { old with input_tokens = 400; output_tokens = 7
                                   ; cache_read_input_tokens = Some 290 } } in
  let live = Spend.start_attempt Spend.empty ~routing_run_id:"new-run" ~runtime_id
      ~lane_attempt_index:0 in
  let spend = Spend.observe_client_report live next |> Result.get_ok |> Spend.attempts in
  let updated = handle ~keeper_turn_id:2 ~spend ?settled_start ~stop_reason:completed
      ~usage_reported:false config meta in
  let usage = member "usage" (only_metrics_row config meta.name) in
  check "the following turn sees only its own input and reads"
    (member "input_tokens" usage = `Int 140 && member "cache_read_tokens" usage = `Int 120);
  check "the cancelled reading is not an additional completed turn"
    (updated.runtime.usage.total_turns = meta.runtime.usage.total_turns + 1);
  check "the Owner includes both inputs exactly once"
    (updated.runtime.usage.total_input_tokens = meta.runtime.usage.total_input_tokens + 400);
  let settled = Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10
    |> List.filter_map (fun json ->
         let row = Result.get_ok (Cost_ledger.of_json json) in
         match row.usage_projection with
         | Raw_observation _ -> None
         | Resolved_delta | Resolved_attempt_delta _ ->
           let measure = Cost_ledger.observed_usage row json in
           Some (member "keeper_turn_id" json, measure.input, Cost_ledger.observed_cache_tokens json))
  in
  check "the attempt and the winner keep separate token counts and unknown writes"
    (List.sort compare settled = [`Int 1, Some 260, (Some 170, None);
                                  `Int 2, Some 140, (Some 120, None)])
;;

let test_rows_written () =
  with_running_keeper "start-rows-written"
    (check_resolved_rows ~stop_reason:completed ~turn_reads:false ~appends_declined:false
       ~expected:1)
;;

let test_rows_declined () =
  with_running_keeper "start-rows-declined"
    (check_resolved_rows ~stop_reason:completed ~turn_reads:false ~appends_declined:true
       ~expected:1)
;;

let test_no_turn_row () =
  with_running_keeper "start-no-turn-row"
    (check_resolved_rows ~stop_reason:input_required ~turn_reads:true ~appends_declined:false
       ~expected:1)
;;

(* A failure latched by an earlier turn goes with the first turn that
   completes; a heartbeat failure is not the turn's to clear. *)
let test_the_last_failure_is_cleared () =
  with_temp_dir "keeper-last-failure"
  @@ fun dir ->
  let config = Masc.Workspace.default_config dir in
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    ignore (Masc.Workspace.init config ~agent_name:(Some "test")));
  let base_path = config.base_path in
  let name = "last-failure" in
  let meta = keeper_meta name in
  let entry () =
    match Registry.get ~base_path name with
    | Some entry -> entry
    | None -> failwith "the Keeper is not registered"
  in
  Registry.For_testing.clear ();
  Fun.protect ~finally:Registry.For_testing.clear
  @@ fun () ->
  ignore (Registry.For_testing.register ~base_path name meta);
  Registry.increment_turn_failures ~base_path name;
  Registry.set_failure_reason
    ~base_path
    name
    (Some
       (Registry.Provider_runtime_error
          { code = "api_error_invalid_request"
          ; detail = "stale quota from a previous runtime"
          ; runtime_id = Some "kimi_code.kimi-for-coding"
          ; agent_core_timeout = None
          ; fenced_empty_turn_runtime = None
          }));
  check
    "a heartbeat failure is recorded before the turn succeeds"
    (Registry.record_heartbeat_failure_exact (entry ()) ~consecutive:2);
  Success.For_testing.reset_turn_failures_for_stop_reason ~config ~updated_meta:meta (run_result ());
  let after = entry () in
  check "the failure reason is gone" (after.last_failure_reason = None);
  check "the streak is gone" (after.turn_failure_streak = None);
  check
    "the heartbeat failure stays"
    (match after.heartbeat_failure with
     | Some { consecutive = 2; _ } -> true
     | Some _ | None -> false);
  check "presence came back" (Registry.clear_heartbeat_failure_exact after);
  Masc.Keeper_heartbeat_loop.refresh_failure_reason_after_turn
    ~registry_entry:(entry ())
    ~turn_fail_count:(Registry.get_turn_failures ~base_path name);
  check "the next heartbeat finds nothing to report" ((entry ()).last_failure_reason = None);
  let public = Masc.Keeper_status_bridge.runtime_blocker_fields_json config meta in
  List.iter
    (fun field -> check field (List.assoc_opt field public = Some `Null))
    [ "runtime_blocker_class"; "runtime_blocker_summary" ]
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "a turn that ended well"
    , [ case "the turn is stored" test_the_turn_is_stored
      ; case "a checkpoint" test_a_checkpoint
      ; case "a request for input" test_a_request_for_input
      ; case "the last failure is cleared" test_the_last_failure_is_cleared
      ] )
  ; ( "the start of the next execution"
    , [ case "the rows were written" test_rows_written
      ; case "a resumed winner owns only the increase after a cancelled turn" test_resume_after_cancelled_turn
      ; case "streamed spend and missing terminal usage" test_a_streamed_reading_with_no_terminal_usage
      ; case "the ledger declined the rows" test_rows_declined
      ; case "no turn row holds the reading" test_no_turn_row
      ] )
  ]
;;
