(* What the tests of a turn's end share: a corpus of typed ends, one receipt
   to vary, and a loaded runtime to finish a turn on. *)

module R = Masc.Keeper_execution_receipt
module EC = Masc.Keeper_error_classify
module KIE = Keeper_internal_error
module KMC = Masc.Keeper_meta_contract
module Http_error = Llm_provider.Http_error
module Refusal = Keeper_official_client_session_refusal
module Tr = Keeper_terminal_reason

let check name cond = Alcotest.(check bool) name true cond

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let keeper_meta name : KMC.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("meta fixture parse failed: " ^ err)
;;

let masc error = Tr.Failed (KIE.core_error_of_masc_internal_error error)
let api error = Tr.Failed (Agent_core.Error.Api error)
let provider error = Tr.Failed (Agent_core.Error.Provider error)

let fenced_cause message =
  KIE.Fenced_core
    (Keeper_request_failure_core.of_core_error (Agent_core.Error.Internal message))
;;

let fenced_error =
  KIE.Provider_attempt_effect_fenced
    { runtime_id = "antigravity_subscription.gemini-3-6-flash-high"
    ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
    ; cause = fenced_cause "provider response did not prove whether the tool effect settled"
    }
;;

let lost_error =
  KIE.Tool_correction_lost
    { runtime_id = "antigravity_subscription.gemini-3-6-flash-high"
    ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
    ; reject_count = 2
    ; cause = fenced_cause "turn died after two corrective tool rejections"
    }
;;

(* The closing tool's own failure carries its call and effect after the kind. *)
let terminal_effect_tool_failure =
  Agent_core.Error.Agent
    (Agent_core.Error.TerminalToolEffectFailed
       { tool_use_id = "call_a633eabea3a8"
       ; effect_disposition = Agent_core.Error.unknown_terminal_effect
       ; detail = "artifact upload failed"
       })
;;

(* One value per producer site, with the spelling the receipt row carries for
   it. *)
let corpus : (string * Tr.t) list =
  [ "success", Tr.Completed
  ; "checkpoint", Tr.Checkpoint
  ; "input_required", Tr.Input_required
  ; "supervisor_stop", Tr.Supervisor_stop
  ; "external_cancel", Tr.External_cancel
  ; "non_executable_phase:paused", Tr.Phase_not_executable Keeper_state_machine.Paused
  ; "registry_phase_missing", Tr.Registry_phase_missing
    (* What [kind_of_masc_internal_error] emits, one per constructor. *)
  ; ( "runtime_exhausted"
    , masc (KIE.Runtime_exhausted { runtime_id = "lane"; reason = KIE.All_providers_failed })
    )
  ; ( "resumable_cli_session"
    , masc
        (KIE.Resumable_cli_session
           { runtime_id = "codex"; detail = "exited"; exit_code = Some 1 }) )
  ; ( "accept_rejected"
    , masc
        (KIE.Accept_rejected
           { scope = "turn"
           ; model = None
           ; reason_kind = Some KIE.Accept_no_usable_progress
           ; response_shape = Some KIE.Accept_response_empty
           ; stop_reason = None
           ; reason = "empty assistant turn"
           }) )
  ; ( "internal_unhandled_exception"
    , masc
        (KIE.Internal_unhandled_exception
           { site = "runner"; exn_repr = "Failure(\"x\")"; transport_error_kind = None }) )
  ; ( "internal_bridge_exception"
    , masc (KIE.Internal_bridge_exception { caller = "bridge"; exn_repr = "Not_found" }) )
  ; ( "internal_contract_rejected"
    , masc (KIE.Internal_contract_rejected { reason = "contract" }) )
  ; ( "incomplete_tool_transcript"
    , masc
        (KIE.Incomplete_tool_transcript
           { reason = KIE.Structurally_invalid; detail = "orphan tool result"; tool_use_ids = [] })
    )
  ; ( "terminal_effect_failed"
    , masc
        (KIE.Terminal_effect_failed
           { failure_class = Tool_result.Runtime_failure
           ; effect_disposition = Tool_result.Effect_outcome_unknown
           ; detail =
               Keeper_terminal_effect_detail.Agent_core_terminal_effect
                 { detail = "upload failed" }
           }) )
  ; "provider_attempt_effect_fenced", masc fenced_error
  ; "tool_correction_lost", masc lost_error
  ; ( "host_stopped_turn"
    , masc (KIE.Host_stopped_turn { runtime_id = "claude_code"; stop = KIE.Host_graceful_shutdown })
    )
  ; ( "runtime_connection_closed"
    , masc
        (KIE.Runtime_connection_closed
           { runtime_id = "claude_code"; detail = "stdout EOF"; turn_accepted = false }) )
  ; ( "receipt_persistence_failed"
    , masc (KIE.Receipt_persistence_failed { detail = "disk full" }) )
  ; ( "gate_replay_repair_required"
    , masc
        (KIE.Gate_replay_repair_required
           { approval_id = "approval-1"
           ; operation = "replay"
           ; stage = KIE.Replay_journal
           ; detail = "journal"
           }) )
  ; ( "provider_paths_waiting"
    , masc
        (KIE.Provider_paths_waiting
           { runtime_id = "glm.glm-5"
           ; release_at = 1_700_000_300.0
           }) )
  ; "internal_error", Tr.Failed (Agent_core.Error.Internal "unenveloped internal failure")
  ; ( "config_error"
    , Tr.Failed (Agent_core.Error.Config (Agent_core.Error.MissingEnvVar { var_name = "X" })) )
  ; ( "provider_error_invalid_config:multimodal_input"
    , provider
        (Llm_provider.Error.InvalidConfig { field = "multimodal_input"; detail = "unsupported" }) )
  ; "api_error_auth", api (Agent_core.Retry.AuthError { message = "bad key" })
    (* The spelling the fleet actually sends: every authorization refusal in
       the live receipts between 08-22 and 09-21 (852 turns) arrived as it. *)
  ; ( "api_error_authorization"
    , api (Agent_core.Retry.AuthorizationError { message = "weekly limit" }) )
  ; ( "provider_error_auth"
    , provider (Llm_provider.Error.AuthError { provider = "glm"; detail = "bad key" }) )
  ; ( "provider_error_authorization"
    , provider (Llm_provider.Error.AuthorizationError { provider = "glm"; detail = "limit" }) )
  ; ( "api_error_rate_limited"
    , api (Agent_core.Retry.RateLimited { message = "quota"; retry_after = None }) )
  ; "api_error_overloaded", api (Agent_core.Retry.Overloaded { message = "busy" })
  ; ( "api_error_invalid_request"
    , api
        (Agent_core.Retry.InvalidRequest
           { message = "bad request"; reason = Agent_core.Retry.Unknown_invalid_request }) )
  ; ( "api_error_payment_required"
    , api
        (Agent_core.Retry.PaymentRequired
           { status = 402; retry_after = None; message = "insufficient balance" }) )
  ; "api_error_not_found", api (Agent_core.Retry.NotFound { message = "missing model" })
  ; ( "provider_error_invalid_request"
    , provider
        (Llm_provider.Error.InvalidRequest { provider = "glm"; reason = "bad request" }) )
  ; ( "provider_error_not_found"
    , provider (Llm_provider.Error.NotFound { provider = "glm"; detail = "missing model" }) )
  ; ( "api_error_server:502"
    , api (Agent_core.Retry.ServerError { status = 502; message = "" }) )
  ; "api_error_timeout", api (Agent_core.Retry.Timeout { message = "60s"; phase = None })
  ; ( "api_error_network"
    , api (Agent_core.Retry.NetworkError { message = "ECONNRESET"; kind = Http_error.Connection_reset })
    )
  ; ( "api_error_connect_failed"
    , api
        (Agent_core.Retry.Connect_failed
           { message = "ECONNREFUSED"; kind = Http_error.Connection_refused }) )
  ; ( "api_error_context_overflow"
    , api (Agent_core.Retry.ContextOverflow { message = "ctx"; limit = Some 8192 }) )
  ; ( "provider_error_connect_failed:connection_refused"
    , provider
        (Llm_provider.Error.Connect_failed
           { provider = "glm"; kind = Http_error.Connection_refused; detail = "refused" }) )
  ; ( "provider_error_connect_failed:timeout"
    , provider
        (Llm_provider.Error.Connect_failed
           { provider = "glm"; kind = Http_error.Timeout; detail = "connect timed out" }) )
  ; ( "provider_error_timeout:http_operation"
    , provider
        (Llm_provider.Error.Timeout
           { provider = "glm"; timeout_phase = Some Http_error.Http_operation; detail = "deadline" }) )
  ; ( "provider_error_network:timeout"
    , provider
        (Llm_provider.Error.NetworkError
           { provider = "glm"; kind = Http_error.Timeout; timeout_phase = None; detail = "timed out" }) )
  ; ( "provider_error_network:connection_reset:first_token"
    , provider
        (Llm_provider.Error.NetworkError
           { provider = "glm"
           ; kind = Http_error.Connection_reset
           ; timeout_phase = Some Http_error.First_token
           ; detail = "reset"
           }) )
  ; "provider_error_parse", provider (Llm_provider.Error.ParseError { detail = "bad json" })
  ; ( "provider_error_server:500"
    , provider
        (Llm_provider.Error.ServerError
           { provider = "glm"; code = 500; transient = true; detail = "" }) )
  ; ( "provider_error_hard_quota"
    , provider
        (Llm_provider.Error.HardQuota
           { provider = "glm"
           ; refusal = Llm_provider.Retry.Limit_spent
           ; retry_after = None
           ; detail = ""
           }) )
    (* The provider's own error type is copied into the spelling as data. *)
  ; ( "provider_error_reported:overloaded_error"
    , provider
        (Llm_provider.Error.ProviderReportedError
           { provider = "anthropic"; error_type = Some "overloaded_error"; detail = "" }) )
  ; ( "mcp_error"
    , Tr.Failed (Agent_core.Error.Mcp (Agent_core.Error.InitializeFailed { detail = "boot" })) )
  ; ( "serialization_error"
    , Tr.Failed
        (Agent_core.Error.Serialization (Agent_core.Error.JsonParseError { detail = "syntax" })) )
  ; ( "io_error"
    , Tr.Failed (Agent_core.Error.Io (Agent_core.Error.ValidationFailed { detail = "vfd" })) )
  ; ( "orchestration_error"
    , Tr.Failed
        (Agent_core.Error.Orchestration (Agent_core.Error.UnknownAgent { name = "ghost" })) )
  ; ( "agent_error_unrecognized_stop_reason:abrupt"
    , Tr.Failed
        (Agent_core.Error.Agent (Agent_core.Error.UnrecognizedStopReason { reason = "abrupt" })) )
  ; ( Keeper_internal_error.terminal_effect_failed_kind
      ^ ":tool_use_id=call_a633eabea3a8,effect_disposition=effect_outcome_unknown"
    , Tr.Failed terminal_effect_tool_failure )
  ]
;;

(* The corpus entry spelled [wire] must be a failure; the tests below name
   failures by the spelling an operator sees. *)
let failure_of wire =
  match List.assoc_opt wire corpus with
  | Some (Tr.Failed err) -> err
  | Some
      ( Tr.Completed
      | Tr.Checkpoint
      | Tr.Input_required
      | Tr.Supervisor_stop
      | Tr.External_cancel
      | Tr.Phase_not_executable _
      | Tr.Registry_phase_missing )
  | None -> failwith ("the corpus has no failure spelled " ^ wire)
;;

let base_tool_surface : R.tool_surface =
  { turn_lane = Masc.Keeper_agent_tool_surface.Lane_tool_optional }
;;

let base_receipt : R.t =
  { keeper_name = "test-keeper"
  ; trace_id = "trace-1"
  ; turn_count = Some 1
  ; agent_core_turn_count = None
  ; current_task_id = None
  ; outcome = `Error
  ; terminal_reason = Tr.Completed
  ; response_text_present = false
  ; completion_contract_result = R.Completion_observation_unknown
  ; actionable_signal = Some Masc.Keeper_contract_classifier.No_actionable_signal
  ; tool_surface = base_tool_surface
  ; sandbox_kind = Keeper_types_profile_sandbox.Remote_ssh
  ; sandbox_root = None
  ; network_mode = Keeper_types_profile_sandbox.Network_none
  ; runtime_id = "runtime-1"
  ; runtime_selected_model = None
  ; runtime_attempt_count = 1
  ; runtime_lane_attempt_count = 1
  ; runtime_lane_evidence = None
  ; runtime_fallback_applied = false
  ; runtime_outcome = R.Runtime_completed
  ; agent_core_internal_runtime_allowed = true
  ; degraded_retry_applied = None
  ; degraded_retry_deferred = None
  ; stop_reason = None
  ; error_kind = None
  ; error_message = None
  ; started_at = "2026-06-03T00:00:00Z"
  ; ended_at = "2026-06-03T00:00:01Z"
  ; extra_system_context_digest = None
  ; extra_system_context_injected_size = None
  ; extra_system_context_computed_size = None
  }
;;

(* The receipt carries the two degraded-retry lanes separately: the one an
   earlier turn took up, and the one it leaves behind. *)
let applied_lane =
  { EC.next_runtime = "runtime-2"; fallback_reason = EC.Rate_limit }
;;

let deferred_lane =
  { EC.next_runtime = "runtime-3"; fallback_reason = EC.Deferred_runtime_lane }
;;

(* Loads [toml] and hands [f] the folder it is in. The configuration that was
   loaded before comes back afterwards. *)
let with_loaded_runtime ~toml f =
  with_temp_dir "keeper-turn-end" @@ fun dir ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
  @@ fun () ->
  let path = Filename.concat dir "runtime.toml" in
  Fs_compat.save_file path toml;
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> failwith detail);
  f dir
;;

let one_runtime_toml =
  {|
[runtime]
default = "main"
[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "test_provider", model = "test-model" }]
[runtime.services.test_provider.models.test-model]
max-context = 8192
tools-support = true
streaming = true
|}
;;

let run_result
      ?(stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 0 })
      ?(usage = Masc.Inference_utils.zero_usage)
      ?(usage_scope = Runtime_usage_scope.Per_request)
      ()
  : Masc.Keeper_agent_run.run_result
  =
  let prompt_metrics =
    Masc.Keeper_agent_prompt_metrics.build_prompt_metrics
      ~system_prompt:""
      ~dynamic_context:""
      ~user_message:""
  in
  let ctx_composition : Masc.Keeper_agent_prompt_metrics.ctx_composition_metrics =
    { input_tokens = None
    ; input_provenance = None
    ; attribution =
        Masc.Keeper_agent_prompt_metrics.Not_measured
          Masc.Keeper_agent_prompt_metrics.Dispatch_not_reached
    }
  in
  let tool_surface : Masc.Keeper_agent_tool_surface.tool_surface_metrics =
    { turn_lane = Masc.Keeper_agent_tool_surface.Lane_tool_optional
    ; config_root = ""
    ; runtime_config_path = None
    }
  in
  { response_text = "completed"
  ; turn_outcome = Masc.Keeper_turn_outcome.Visible_reply
  ; terminal_effect_receipt = None
  ; model_used = "test-model"
  ; runtime_id = "test-runtime"
  ; max_context = 1000
  ; prompt_metrics
  ; ctx_composition
  ; runtime_observation = None
  ; cooperative_boundary = None
  ; turn_count = 1
  ; final_agent_core_turn_ordinal = Runtime_agent.final_provider_turn_ordinal stop_reason
  ; usage
  ; usage_reported = true
  ; usage_scope
  ; tool_calls = []
  ; completion_contract_result = R.Completion_tool_execution_observed
  ; operator_disposition = None
  ; official_client_settlement = None
  ; history = None
  ; trace_ref = None
  ; run_validation = None
  ; stop_reason
  ; inference_telemetry = None
  ; wire_prompt_tokens = None
  ; tool_surface
  }
;;

(* The newest row of the Keeper's decision log. *)
let last_decision_row config keeper_name =
  Masc.Keeper_types_support.keeper_decision_log_path config keeper_name
  |> Fs_compat.load_file
  |> String.split_on_char '\n'
  |> List.filter (fun line -> line <> "")
  |> List.rev
  |> List.hd
  |> Yojson.Safe.from_string
;;
