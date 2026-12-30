(* The decision row a turn leaves, and what the model metrics read from it. *)

open Test_keeper_terminal_reason_typed_fixture
module Decision = Masc.Keeper_unified_metrics_decision

let member = Yojson.Safe.Util.member
let member_at row outer inner = row |> member outer |> member inner

let scheduled_lane =
  Masc.Keeper_execution_outcome.Autonomous
    { should_run = true; channel = Scheduled_autonomous;
      verdict = Run { reasons = Scheduled_autonomous_turn, [] };
      since_last_scheduled_autonomous = None }
;;

let write_row
      ?(keeper_turn_id = 1)
      ?degraded_retry_applied
      ?executed_runtime_id
      ~config
      ~(meta : KMC.keeper_meta)
      ~turn_end
      result
  =
  Decision.append_decision_record
    ~config
    ~meta
    ~keeper_turn_id
    ~observation:(Masc.Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta)
    ~latency_ms:3
    ~turn_end
    ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
    ~lane:scheduled_lane
    ~degraded_retry_applied
    ~degraded_retry_deferred:None
    ~result
    ?executed_runtime_id
    ();
  last_decision_row config meta.name
;;

let models_last_hour base_path =
  match Model_inference_metrics.compute ~base_path ~window_minutes:60 with
  | Ok aggregate -> aggregate.models
  | Error error -> failwith (Model_inference_metrics.read_error_to_string error)
;;

(* A Keeper that finished one turn, in a workspace whose runtime is loaded. *)
let with_keeper ~toml name f =
  with_loaded_runtime ~toml @@ fun dir ->
  let config = Masc.Workspace.default_config dir in
  ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
  f ~dir ~config (KMC.map_usage (fun usage -> { usage with total_turns = 1 }) (keeper_meta name))
;;

let test_a_turn_with_tools () =
  with_keeper ~toml:one_runtime_toml "decision-row-tools"
  @@ fun ~dir ~config meta ->
  let call tool_name execution_outcome : Masc.Keeper_agent_result.tool_call_detail =
    { tool_name
    ; provider = "test"
    ; execution_outcome
    ; command_result = None
    ; typed_outcome = None
    ; latency_ms = 1.0
    ; task_id = None
    ; route_evidence = None
    ; input_fingerprint = None
    ; output_fingerprint = None
    }
  in
  let result =
    { (run_result ()) with
      tool_calls =
        [ call "tool_read_file" Tool_result.Ok
        ; call "tool_read_file" Tool_result.Ok
        ; call "tool_write_file" Tool_result.Error
        ]
    }
  in
  (* The Owner allocated a turn past [meta]'s snapshot and the turn context
     cell is still empty, as for a turn that fails before tool hooks run
     (#52839). *)
  let keeper_turn_id = meta.runtime.last_turn_id + 1 in
  let row =
    write_row ~keeper_turn_id ~degraded_retry_applied:applied_lane ~config ~meta
      ~turn_end:Decision.Ended_success (Some result)
  in
  check
    "the scheduler's own reasons"
    (member "wake_reasons" row = `List [ `String "scheduled_autonomous_turn" ]);
  check "every call counts, the failed one too" (member "tool_call_count" row = `Int 3);
  check
    "a tool used twice is named twice"
    (member "tools_used" row
     = `List
         [ `String "tool_read_file"; `String "tool_read_file"; `String "tool_write_file" ]);
  check
    "the row names the allocated turn, not the previous one"
    (member "turn_id" row = `Int keeper_turn_id);
  check
    "the retry it took up"
    (member "degraded_retry_applied" row = R.degraded_retry_json (Some applied_lane));
  check
    "no retry left behind"
    (member "degraded_retry_deferred" row = R.degraded_retry_json None);
  Alcotest.(check int)
    "the model metrics count the same calls"
    3
    (List.fold_left
       (fun total (stats : Model_inference_metrics.model_stats) -> total + stats.total_tool_calls)
       0
       (models_last_hour dir))
;;

(* The trace of a turn without tools has its records complete and in order,
   and validates; that says nothing about a tool having run. *)
let trace_without_tools ~dir agent_name =
  let traced = function
    | Ok value -> value
    | Error error -> failwith (Agent_core.Error.to_string error)
  in
  let sink =
    traced (Agent_core.Raw_trace.create ~path:(Filename.concat dir "no-tool-turn.jsonl") ())
  in
  let run =
    traced (Agent_core.Raw_trace.start_run sink ~agent_name ~prompt:"answer in words" ())
  in
  let trace_ref =
    traced
      (Agent_core.Raw_trace.finish_run
         run
         ~final_text:(Some "completed")
         ~stop_reason:(Some "end_turn")
         ~error:None)
  in
  trace_ref, traced (Agent_core.Raw_trace_query.validate_run trace_ref)
;;

let test_a_turn_without_tools () =
  with_keeper ~toml:one_runtime_toml "decision-row-no-tools"
  @@ fun ~dir ~config meta ->
  let trace_ref, validation = trace_without_tools ~dir meta.name in
  check "its trace validates" validation.Agent_core.Raw_trace.ok;
  let usage_resolution, usage_cursor =
    Masc.Keeper_usage_resolution.resolve_in
      ~cursor:meta.runtime.usage_cursor
      ~basis:Masc.Keeper_usage_resolution.Per_request
      ~observation:None
      ~observed_at:42.0
  in
  List.iter
    (fun (said, response_text, outcome, mode, visible) ->
       let result =
         { (run_result ()) with
           response_text
         ; trace_ref = Some trace_ref
         ; run_validation = Some validation
         }
       in
       let counted () =
         Masc.Otel_metric_store.metric_value_or_zero
           Keeper_metrics.(to_string ProactiveOutcome)
           ~labels:
             [ "keeper", meta.name; "outcome", KMC.proactive_cycle_outcome_to_string outcome ]
           ()
       in
       let before = counted () in
       let updated =
         Masc.Keeper_unified_metrics.update_metrics_from_result
           meta
           ~latency_ms:1
           ~observation:
             (Masc.Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta)
           ~usage_resolution
           ~usage_cursor
           result
       in
       let cycle = updated.runtime.proactive_rt in
       check (said ^ ": the cycle keeps what the turn did") (cycle.last_outcome = outcome);
       Alcotest.(check int)
         (said ^ ": the cycle is visible only when it showed something")
         (meta.runtime.proactive_rt.visible_count_total + visible)
         cycle.visible_count_total;
       Alcotest.(check (float 0.0))
         (said ^ ": the counter names the same outcome")
         (before +. 1.0)
         (counted ());
       check
         (said ^ ": the row does not claim a tool turn")
         (member
            "turn_mode"
            (write_row ~config ~meta ~turn_end:Decision.Ended_success (Some result))
          = `String mode))
    [ "text", "completed", KMC.Proactive_text_response, "text_response", 1
    ; "nothing", "", KMC.Proactive_silent, "noop", 0
    ]
;;

(* masc#38417: on every decision row [runtime_id] is the keeper's lane and
   [executed_runtime_id] the candidate that answered. The pair lives in
   [provider_context] alone, and model metrics credit a row from there. *)
let lane = "decision-lane"
let lane_keeper = "decision-row-lane"
let head_runtime = "primary.test-model"
let answering_runtime = "fallback.test-model"

let two_runtime_toml =
  Printf.sprintf
    {|
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "primary", model = "test-model" }]
[runtime.orders.%s]
steps = [{ service = "primary", model = "test-model" }, { service = "fallback", model = "test-model" }]
[runtime.assignments]
%s = "%s"
[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1
[runtime.services.primary.models.test-model]
max-context = 8192
tools-support = true
streaming = true
[runtime.services.fallback.models.test-model]
max-context = 8192
tools-support = true
streaming = true
|}
    lane
    lane_keeper
    lane
;;

let check_pair said row executed_runtime_id =
  check
    (said ^ ": the lane")
    (member_at row "provider_context" "runtime_id" = `String lane);
  check
    (said ^ ": the candidate")
    (member_at row "provider_context" "executed_runtime_id" = `String executed_runtime_id);
  check
    (said ^ ": telemetry does not repeat the pair")
    (member_at row "telemetry" "runtime_id" = `Null
     && member_at row "telemetry" "executed_runtime_id" = `Null)
;;

let credited runtime_id (stats : Model_inference_metrics.model_stats) =
  String.equal stats.model_id (runtime_id ^ " (runtime)")
;;

let test_the_candidate_that_answered () =
  with_keeper ~toml:two_runtime_toml lane_keeper
  @@ fun ~dir ~config meta ->
  (* The attempt was opened for the head runtime and answered on another. *)
  let runtime_observation =
    Runtime_observation.runtime_observation_of_capture
      ~selected_model:None
      ~attempt_details_source:"official_client_fixture"
      ~capture:(Runtime_observation.create_attempt_capture ~runtime_id:head_runtime ())
      ()
  in
  let row =
    write_row ~config ~meta ~turn_end:Decision.Ended_success
      (Some
         { (run_result ()) with
           runtime_id = answering_runtime
         ; runtime_observation = Some runtime_observation
         })
  in
  check "a success has no failure cause" (member "failure_cause" row = `Null);
  check_pair "success" row answering_runtime;
  match models_last_hour dir with
  | [ stats ] -> check "the metrics credit the answerer" (credited answering_runtime stats)
  | models -> Alcotest.failf "expected one model, got %d" (List.length models)
;;

(* No run result: only the runtime walk's own report names who was
   dispatched. A rest is its own outcome, neither an error nor a success. *)
let test_a_turn_without_a_result () =
  with_keeper ~toml:two_runtime_toml lane_keeper
  @@ fun ~dir ~config meta ->
  let failed =
    write_row ~config ~meta ~executed_runtime_id:head_runtime
      ~turn_end:(Decision.Ended_failed Keeper_turn_failure_cause.Rate_limited) None
  in
  check_pair "failure" failed head_runtime;
  let rested_runtime = "rested-runtime" in
  let rested =
    write_row ~config ~meta ~executed_runtime_id:rested_runtime
      ~turn_end:(Decision.Ended_rested Keeper_turn_failure_cause.Account_busy) None
  in
  List.iter
    (fun (row, outcome, cause, coverage_reason) ->
       check (outcome ^ ": outcome") (member "outcome" row = `String outcome);
       check (outcome ^ ": cause") (member "failure_cause" row = `String cause);
       check
         (outcome ^ ": telemetry outcome")
         (member_at row "telemetry" "outcome" = `String outcome);
       check
         (outcome ^ ": why there is no coverage")
         (member_at row "telemetry" "coverage_reason" = `String coverage_reason))
    [ failed, "error", "rate_limited", "error_turn"
    ; rested, "rested", "account_busy", "rested_turn"
    ];
  let models = models_last_hour dir in
  check
    "the metrics credit the failure to the dispatched candidate"
    (List.exists (credited head_runtime) models);
  check
    "a rest is neither an error nor a success"
    (List.exists
       (fun (stats : Model_inference_metrics.model_stats) ->
          credited rested_runtime stats
          && stats.error_count = 0
          && stats.success_count = 0
          && stats.coverage_status = Model_inference_metrics.Coverage_none)
       models)
;;

let suites =
  let case name run = Alcotest.test_case name `Quick run in
  [ ( "the decision row"
    , [ case "a turn with tools" test_a_turn_with_tools
      ; case "a turn without tools" test_a_turn_without_tools
      ; case "the candidate that answered" test_the_candidate_that_answered
      ; case "a turn without a result" test_a_turn_without_a_result
      ] )
  ]
;;
