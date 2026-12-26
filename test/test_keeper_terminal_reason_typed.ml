(* Typed terminal reason: spelling and disposition.

   Two properties are pinned:

   1. Every producer value in the corpus below writes the spelling the
      receipt row has always carried for it. Dashboards, [bin/masc-trace] and
      the status sentences read that spelling.

   2. [Keeper_execution_receipt.operator_disposition], which matches the
      typed reason and [Keeper_terminal_reason.failure_class], returns the
      same pair as an independent oracle over the spelling, across the small
      finite field matrix the classifier branches on. The oracle shares no
      code with production, so a priority-order regression in production is
      caught here. *)

module R = Masc.Keeper_execution_receipt
module EC = Masc.Keeper_error_classify
module C = Masc.Keeper_contract_classifier
module Tr = Keeper_terminal_reason
module UTS = Masc.Keeper_unified_turn_success.For_testing
module KTP = Masc.Keeper_terminal_effect_policy
module KOAR = Masc.Keeper_observability_artifact_registry
module Health_fleet = Server_routes_http_runtime_health_fleet
module KMC = Masc.Keeper_meta_contract
module KMS = Masc.Keeper_meta_store
module Keeper_identity = Masc.Keeper_identity
module Agent_run_receipt = Masc.Keeper_agent_run_receipt.For_testing

let compute_model_metrics ~base_path ~window_minutes =
  match Model_inference_metrics.compute ~base_path ~window_minutes with
  | Ok aggregate -> aggregate
  | Error error -> failwith (Model_inference_metrics.read_error_to_string error)

let failures = ref []
let check name cond = if not cond then failures := name :: !failures

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let meta_fixture_exn json =
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> failwith ("meta fixture parse failed: " ^ err)
;;

let write_meta_exn config meta =
  match KMS.replace_snapshot config meta with
  | Ok () -> ()
  | Error err -> failwith ("write_meta failed: " ^ err)
;;

let read_meta_exn config keeper_name =
  match KMS.read_meta config keeper_name with
  | Ok (Some meta) -> meta
  | Ok None -> failwith ("missing persisted meta for " ^ keeper_name)
  | Error err -> failwith ("read_meta failed: " ^ err)
;;

let with_owner_inventory config f =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  (match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok _ -> ()
   | Error error ->
     failwith (Masc.Keeper_owner_registry.install_error_to_string error));
  f ()
;;

(* ------------------------------------------------------------------ *)
(* 1. Typed corpus: one value per producer site, with the spelling the *)
(*    receipt row carries for it.                                      *)
(* ------------------------------------------------------------------ *)

module KIE = Keeper_internal_error
module Http_error = Llm_provider.Http_error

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

let () =
  let module T = Masc.Keeper_turn_terminal in
  let module D = Masc.Keeper_turn_disposition in
  List.iter
    (fun error ->
       let wire = Tr.code_of_core_error error in
       let terminal = T.of_failure ~raw_error:"no diagnostic text" error in
       let row = T.to_json terminal in
       check "the ledger keeps the typed error's original code"
         (T.code terminal = wire && Json_util.get_string_nonempty row "code" = Some wire);
       check "a turn with a possible tool effect asks for a check before another attempt"
         (Json_util.get_string_nonempty row "next_action" = Some "review_effect_before_retry");
       let decoded = Option.get (T.of_json row) in
       check "review reason and diagnostic code survive the ledger"
         (D.equal terminal.disposition decoded.disposition && T.code decoded = wire
          && decoded.next_action = terminal.next_action);
       let fields = Yojson.Safe.Util.to_assoc row in
       check "duplicate review reason is not authoritative"
         (T.of_json (`Assoc (("effect_review_reason", `String "unknown") :: fields)) = None);
       check "a conflicting diagnostic is not a typed review"
         (T.of_json (`Assoc (("code", `String "success") :: List.remove_assoc "code" fields)) = None);
       let contradictory =
         ("code", `String "success") :: ("disposition", `String "success")
         :: (fields |> List.remove_assoc "code" |> List.remove_assoc "disposition")
       in
       check "a review cannot bless two matching success labels"
         (T.of_json (`Assoc contradictory) = None);
       check "an action on a success row cannot establish a review"
         (T.of_json (`Assoc (List.remove_assoc "effect_review_reason" contradictory)) = None);
       check "a persisted code alone cannot confer typed replay authority"
         (not (D.equal terminal.disposition (D.of_wire wire))))
    [ KIE.core_error_of_masc_internal_error fenced_error
    ; KIE.core_error_of_masc_internal_error lost_error
    ; terminal_effect_tool_failure
    ];
  List.iter (fun fields ->
    check "an ambiguous legacy result has no verdict" (T.of_json (`Assoc fields) = None))
    [ [ "code", `String "success"; "disposition", `String "checkpoint" ]
    ; [ "code", `String "success"; "code", `String "checkpoint" ]
    ; [ "disposition", `String "success"; "disposition", `String "checkpoint" ]
    ];
  let ordinary =
    T.of_failure ~raw_error:KIE.terminal_effect_failed_kind
      (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "server busy" }))
  in
  check "a lookalike diagnostic cannot redirect a provider failure"
    (ordinary.next_action = Some "inspect_latest_error")
;;

(* A failed tool can outlive the provider attempt. While the registry still
   has the typed failure, its decision must survive an unavailable or older
   receipt, including when the next turn will wake on its own. *)
let check_effect_review error =
  let module K = Masc.Keeper_unified_turn_types in
  let module B = Masc.Keeper_status_bridge_blocker in
  let module Status = Masc.Keeper_status_bridge in
  let module A = Masc.Keeper_attention_reason in
  let raw_error = Agent_core.Error.to_string error in
  let terminal = Masc.Keeper_turn_terminal.of_failure ~raw_error error in
  let reason =
    K.registry_failure_reason_of_terminal_reason
      ~core_error:error terminal ~raw_error
      ~terminal_error_origin:(K.Terminal_error_from { runtime_id = "runtime-1"; attempt = 1 })
    |> Option.get
  in
  let label = Tr.code_of_core_error error in
  check ("the roster preserves the effect review for " ^ label)
    (Masc.Keeper_tool_surface_ops.keeper_failure_cause reason = "effect_review_required");
  let blocker =
    B.runtime_blocker_surface_of_failure_reason
      ~latest_receipt:(fun () -> failwith "a typed failure needs no receipt read") reason
    |> Option.get
  in
  check ("the blocker preserves the effect review for " ^ label)
    (B.runtime_blocker_class_to_string blocker.blocker_class = "effect_review_required");
  let meta =
    meta_fixture_exn
      (`Assoc [ "name", `String "effect-fixture"; "trace_id", `String "effect-fixture" ])
  in
  List.iter
    (fun disposition ->
       let attention =
         Status.attention_of_surface_reading
           ~disposition ~keepalive_running:true ~meta (Some blocker)
           (Status.Approval_queue_ready 0)
       in
       check ("a person checks the effect for " ^ label)
         (Option.map A.to_wire attention = Some "effect_review_required"
          && Option.map A.next_human_action attention = terminal.next_action))
    [ None; Some (R.Disp_retry_later, R.Reason_provider_runtime_error)
    ; Some (R.Disp_pass, R.Reason_healthy) ]
;;

let () =
  List.iter check_effect_review
    [ KIE.core_error_of_masc_internal_error fenced_error
    ; KIE.core_error_of_masc_internal_error lost_error
    ; terminal_effect_tool_failure
    ]
;;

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

let () =
  List.iter
    (fun (expected, reason) ->
       let got = Tr.to_wire reason in
       check
         (Printf.sprintf "spelling: want %S got %S" expected got)
         (String.equal got expected))
    corpus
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

let () =
  List.iter
    (fun wire ->
       check
         (Printf.sprintf "authorization refusal: %s" wire)
         (match Tr.failure_class (failure_of wire) with
          | Tr.Authorization_refused -> true
          | Tr.Runtime_exhausted
          | Tr.Config_invalid
          | Tr.Provider_runtime_failure _
          | Tr.Transcript_corruption
          | Tr.Official_client_session_refused _
          | Tr.Effect_review_required _
          | Tr.Accept_rejected
          | Tr.Internal_error
          | Tr.No_failure_policy -> false))
    [ "api_error_auth"
    ; "api_error_authorization"
    ; "provider_error_auth"
    ; "provider_error_authorization"
    ]
;;

(* ------------------------------------------------------------------ *)
(* 2. (disposition, reason) equivalence vs an independent strict-wire *)
(*    oracle.                                                           *)
(* ------------------------------------------------------------------ *)

(* Independent copy of the intended policy, read off the spelling. DO NOT
   refactor to call production helpers — this is the oracle. *)

(* RFC #52028 §2.3 added [api_error_connect_failed]: a connection that did not
   open waits and is tried again, as a dropped one does. A provider timeout,
   a provider network timeout and a provider connect timeout wait the same
   way. *)
let frozen_is_transient_provider_runtime_failure terminal_reason =
  String.equal terminal_reason "api_error_timeout"
  || String.equal terminal_reason "api_error_network"
  || String.equal terminal_reason "api_error_connect_failed"
  || String.equal terminal_reason "provider_error_timeout"
  || String.starts_with ~prefix:"provider_error_timeout:" terminal_reason
  || String.equal terminal_reason "provider_error_network:timeout"
  || String.starts_with ~prefix:"provider_error_network:timeout:" terminal_reason
  || String.equal terminal_reason "provider_error_connect_failed:timeout"
;;

let frozen_is_request_rejected_provider_failure = function
  | "api_error_invalid_request"
  | "api_error_payment_required"
  | "api_error_not_found"
  | "provider_error_invalid_request"
  | "provider_error_not_found" -> true
  | _ -> false
;;

(* Two predicates in the oracle, matching the two production classes. Every
   spelling in either set reaches [Disp_operator_action_required]; the reason
   is what tells them apart. *)
let frozen_is_config_invalid_wire = function
  | "config_error" -> true
  | wire -> String.starts_with ~prefix:"provider_error_invalid_config:" wire
;;

let frozen_is_authorization_refused_wire = function
  | "api_error_auth"
  | "api_error_authorization"
  | "provider_error_auth"
  | "provider_error_authorization" -> true
  | _ -> false
;;

let frozen_operator_disposition (receipt : R.t)
  : R.operator_disposition_kind * R.operator_disposition_reason
  =
  let terminal_reason = Tr.to_wire receipt.terminal_reason in
  let provider_runtime_failure =
    String.starts_with ~prefix:"api_error_" terminal_reason
    || String.starts_with ~prefix:"provider_error_" terminal_reason
    || String.equal terminal_reason "runtime_connection_closed"
  in
  let config_invalid = frozen_is_config_invalid_wire terminal_reason in
  let authorization_refused = frozen_is_authorization_refused_wire terminal_reason in
  if String.equal terminal_reason "input_required"
  then R.Disp_pass, R.Reason_input_required
  else if String.equal terminal_reason "runtime_exhausted"
  then R.Disp_fail_open_next_runtime, R.Reason_runtime_exhausted
  else if
    String.equal terminal_reason Keeper_internal_error.incomplete_tool_transcript_kind
  then R.Disp_operator_action_required, R.Reason_transcript_corruption
  else if
    String.equal
      terminal_reason
      Keeper_internal_error.provider_attempt_effect_fenced_kind
  then R.Disp_effect_review_required, R.Reason_provider_attempt_effect_fenced
  else if
    String.equal terminal_reason Keeper_internal_error.tool_correction_lost_kind
  then R.Disp_effect_review_required, R.Reason_tool_correction_lost
  else if
    String.equal terminal_reason "terminal_effect_failed"
    || String.starts_with ~prefix:"terminal_effect_failed:" terminal_reason
  then R.Disp_effect_review_required, R.Reason_terminal_effect_failed
  else if config_invalid
  then R.Disp_operator_action_required, R.Reason_config_invalid
  else if authorization_refused
  then R.Disp_operator_action_required, R.Reason_authorization_refused
  else if
    provider_runtime_failure
    && (Option.is_some receipt.degraded_retry_applied
        || Option.is_some receipt.degraded_retry_deferred)
  then R.Disp_fail_open_next_runtime, R.Reason_degraded_retry
  else if
    provider_runtime_failure
    && (receipt.runtime_fallback_applied
        || receipt.runtime_outcome = R.Runtime_passed_to_next_model)
  then R.Disp_pass_next_model, R.Reason_runtime_fallback
  else if
    provider_runtime_failure
    && frozen_is_transient_provider_runtime_failure terminal_reason
  then R.Disp_retry_later, R.Reason_transient_runtime_retry
  else if
    provider_runtime_failure
    && frozen_is_request_rejected_provider_failure terminal_reason
  then R.Disp_operator_action_required, R.Reason_provider_runtime_error
  else if provider_runtime_failure
  then R.Disp_retry_later, R.Reason_provider_runtime_error
  else if
    String.equal terminal_reason "internal_error"
    || String.equal terminal_reason "internal_unhandled_exception"
    || String.equal terminal_reason "internal_bridge_exception"
    || String.equal terminal_reason "internal_contract_rejected"
    || String.equal terminal_reason "host_stopped_turn"
  then (
    (* The reason is the internal error whatever the lanes did; the kind names
       a next runtime only with a degraded-retry lane on the receipt. *)
    if
      Option.is_some receipt.degraded_retry_applied
      || Option.is_some receipt.degraded_retry_deferred
    then R.Disp_fail_open_next_runtime, R.Reason_internal_error
    else R.Disp_retry_later, R.Reason_internal_error)
  else if
    Option.is_some receipt.degraded_retry_applied
    || Option.is_some receipt.degraded_retry_deferred
  then R.Disp_fail_open_next_runtime, R.Reason_degraded_retry
  else if
    receipt.runtime_fallback_applied
    || receipt.runtime_outcome = R.Runtime_passed_to_next_model
  then R.Disp_pass_next_model, R.Reason_runtime_fallback
  else (
    match receipt.outcome with
    | `Cancelled -> R.Disp_user_cancelled, R.Reason_cancelled
    | `Skipped -> R.Disp_skipped, R.Reason_phase_skipped
    | `Ok when receipt.runtime_outcome = R.Runtime_completed ->
      R.Disp_pass, R.Reason_healthy
    | `Ok when receipt.runtime_outcome = R.Runtime_not_dispatched ->
      R.Disp_pass, R.Reason_healthy
    | _ when String.equal terminal_reason "accept_rejected" ->
      R.Disp_retry_later, R.Reason_accept_rejected
    | _ -> R.Disp_unknown, R.Reason_unmapped_runtime_state)
;;

(* ------------------------------------------------------------------ *)
(* Base receipt + field-matrix axes.                                   *)
(* ------------------------------------------------------------------ *)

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
  ; actionable_signal = Some C.No_actionable_signal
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

let () =
  let intervention = R.Review_effect Tr.Terminal_effect_failed in
  let prior = R.intervention_disposition intervention in
  let actions ?(active = true) (receipt : R.t) =
    let trace_id = receipt.trace_id in
    let trace = Result.get_ok (Keeper_id.Trace_id.of_string trace_id) in
    let observation : R.latest_observation =
      { row = Some (R.observe_row (R.to_json receipt))
      ; diagnosis = Ok (lazy (failwith "action selection does not need a second read")) }
    in
    let result = R.operator_actions ~trace_id
        ~turn:(During { number = 1; started_at = 0. })
        ?failure_precedes_turn:(if active then Some (trace, 1) else None)
        ~intervention:(if active then Some intervention else None) observation
    in
    check "history always keeps the writer's verdict"
      (result.recorded = Some (R.operator_disposition receipt));
    result
  in
  let failed error =
    { base_receipt with terminal_reason = Tr.Failed error; runtime_outcome = R.Runtime_failed }
  in
  let quota = failed (Agent_core.Error.Api (Agent_core.Retry.RateLimited
      { message = "quota"; retry_after = None })) in
  let waiting = failed (KIE.core_error_of_masc_internal_error
      (KIE.Provider_paths_waiting { runtime_id = "pending"; release_at = 1_700_000_300. })) in
  let completed = { base_receipt with outcome = `Ok } in
  List.iter (fun receipt ->
    let decision = actions receipt in
    check "receipts cannot acknowledge a live effect on their own"
      (decision.receipt_current && decision.effective = Some prior
       && decision.report = Active_report intervention))
    [ quota; waiting
    ; { waiting with degraded_retry_deferred =
          Some { EC.next_runtime = "runtime-2"; fallback_reason = EC.Provider_release_wait } }
    ; failed (Agent_core.Error.Config (Agent_core.Error.MissingEnvVar { var_name = "X" }))
    ; completed; { completed with runtime_outcome = Runtime_not_dispatched } ];
  let superseding = failed (KIE.core_error_of_masc_internal_error lost_error) in
  let updated = actions superseding in
  check "a later tool effect supplies its own cause"
    (updated.report = Superseded_by_receipt
     && updated.effective = Some (R.Disp_effect_review_required, R.Reason_tool_correction_lost));
  check "a committed reset releases the earlier review"
    ((actions ~active:false completed).effective = Some (R.Disp_pass, R.Reason_healthy))
;;

let () =
  let scope = "empty-turn" in
  let cause =
    KIE.Fenced_masc
      (KIE.Accept_rejected
         { scope; model = None; reason_kind = Some KIE.Accept_no_usable_progress
         ; response_shape = Some KIE.Accept_response_empty; stop_reason = None
         ; reason = "empty assistant turn" })
  in
  List.iter (fun (effect_disposition, review) ->
    let error = KIE.core_error_of_masc_internal_error
      (KIE.Provider_attempt_effect_fenced { runtime_id = scope; effect_disposition; cause }) in
    let terminal = Masc.Keeper_turn_terminal.of_failure ~raw_error:"" error in
    let receipt = { base_receipt with terminal_reason = Tr.Failed error } in
    let expected =
      if review then R.Disp_effect_review_required, R.Reason_provider_attempt_effect_fenced
      else R.Disp_retry_later, R.Reason_transient_runtime_retry
    in
    check "receipt and ledger share the empty-turn effect evidence"
      (R.operator_disposition receipt = expected
       && (terminal.next_action = Some Masc.Keeper_turn_disposition.effect_review_action) = review))
    Keeper_provider_attempt_effect_core.[ No_effect_observed, false; Effect_attempted, true
                                       ; Observation_unavailable, true ]
;;

let () =
  let module Evidence = Keeper_runtime_walk_evidence in
  let errors =
    [Evidence.observe_failure ~runtime_id:"first.runtime" ~attempt:0
       ~dispatch:Runtime_attempt_dispatch.Dispatched
       (Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
         {message="Prompt exceeds max length";reason=Agent_core.Retry.Unknown_invalid_request}));
     Evidence.observe_failure ~runtime_id:"last.runtime" ~attempt:1
       ~dispatch:Runtime_attempt_dispatch.Dispatched
       (Agent_core.Error.Api (Agent_core.Retry.RateLimited {message="quota";retry_after=None}))] in
  let evidence = {Evidence.failures=errors;terminal=Evidence.Terminal_not_observed} in
  let receipt={base_receipt with runtime_lane_evidence=Some evidence;
    runtime_lane_attempt_count=2;runtime_fallback_applied=true} in
  let json=R.to_json receipt in
  let encoded=Yojson.Safe.Util.(json |> member "runtime" |> member "lane_evidence") in
  check "canonical receipt preserves ordered earlier candidate failures"
    (Evidence.of_yojson encoded=Ok evidence);
  let not_observed=Yojson.Safe.Util.(R.to_json base_receipt |> member "runtime" |> member "lane_evidence") in
  check "a receipt without captured walk does not claim an empty walk" (not_observed=`Null)
;;

let () =
  let module Evidence = Keeper_runtime_walk_evidence in
  let module Refusal = Keeper_account_refusal in
  let module Blocker = Masc.Keeper_status_bridge_blocker in
  let module Unified = Masc.Keeper_unified_turn_types in
  let local = Refusal.Client_needs_native_tools in
  let declared = Refusal.Native_posture_not_permitted in
  let runtime_id = "incompatible.client" and attempt = 1 in
  let error = Refusal.core_error local in
  let failure = Evidence.observe_failure ~runtime_id ~attempt
      ~dispatch:Rejected_before_dispatch error in
  let spare = {Evidence.runtime_id = "spare.model"; until = 1800000000.} in
  let walk ?(rejected = failure) ?(terminal = local) ?(checked_waits = []) held =
    Some {Evidence.failures = [rejected];
          terminal = Evidence.observe_terminal ~runtime_id ~attempt ~held ~checked_waits
                       (Refusal.core_error terminal)}
  in
  let probe ?degraded_retry_deferred ?degraded_retry_applied
        name refusal runtime_lane_evidence ~action_required =
    let core_error = Refusal.core_error refusal in
    let receipt =
      {base_receipt with terminal_reason = Tr.Failed core_error; runtime_lane_evidence;
                        degraded_retry_deferred; degraded_retry_applied;
                        runtime_lane_attempt_count = 2; runtime_outcome = R.Runtime_failed}
    in
    let disposition = R.receipt_operator_disposition (R.to_json receipt) in
    let expected =
      if action_required then R.Disp_operator_action_required, R.Reason_config_invalid
      else if Option.is_some degraded_retry_deferred || Option.is_some degraded_retry_applied
      then R.Disp_fail_open_next_runtime, R.Reason_degraded_retry
      else R.Disp_retry_later, R.Reason_provider_runtime_error
    in
    check (name ^ " receipt disposition") (disposition = Some expected);
    check (name ^ " operator notification")
      (R.needs_operator_broadcast (fst (R.operator_disposition receipt)) = action_required);
    let raw_error = "opaque" in
    let terminal = Masc.Keeper_turn_terminal.of_failure ~raw_error core_error in
    let reason = Unified.registry_failure_reason_of_terminal_reason ~core_error terminal
        ~raw_error ~terminal_error_origin:(Unified.Terminal_error_from {runtime_id;attempt})
        |> Option.get in
    let blocker = Blocker.runtime_blocker_surface_of_failure_reason
        ~latest_receipt:(fun () -> R.No_receipt) reason in
    check (name ^ " attention")
      (match Blocker.attention_of_blocker ~disposition ~wakes_on_its_own:true blocker with
       | Attention_blocked _ -> action_required
       | Attention_retrying -> not action_required
       | Attention_clear -> false)
  in
  probe "another candidate held by its provider" local (walk [spare]) ~action_required:false;
  let waiting = KIE.Provider_paths_waiting {runtime_id = spare.runtime_id; release_at = spare.until} in
  let typed = KIE.core_error_of_masc_internal_error waiting in
  let reason = EC.recoverable_runtime_failure_reason ~deferred_to:spare.runtime_id in
  check "a held path needs its actual deferral"
    (EC.recoverable_runtime_failure_reason typed = None);
  check "a hold does not describe another target"
    (EC.recoverable_runtime_failure_reason ~deferred_to:runtime_id typed = None);
  let message =
    match typed with
    | Agent_core.Error.Internal_carried {message; _} -> message
    | _ -> failwith "expected the provider wait carrier"
  in
  check "the serialized message alone cannot authorize a wait label"
    (reason (Agent_core.Error.Internal message) = None);
  let retry = {EC.next_runtime = spare.runtime_id; fallback_reason = Option.get (reason typed)} in
  let checked = walk ~checked_waits:[spare] [] in
  probe "reschedule an earlier probe" ~degraded_retry_deferred:retry local checked ~action_required:false;
  probe "first cycle after a probe" local checked ~action_required:false;
  probe "unconfirmed wait" ~degraded_retry_deferred:retry local (walk []) ~action_required:true;
  probe "only the terminal candidate checked" local
    (walk ~checked_waits:[{spare with runtime_id}] []) ~action_required:true;
  probe "inbound retry alone" ~degraded_retry_applied:retry local (walk []) ~action_required:true;
  probe "inbound retry with a held alternative" ~degraded_retry_applied:retry local (walk [spare])
    ~action_required:false;
  probe "retry on same client" ~degraded_retry_deferred:{retry with next_runtime = runtime_id}
    local (walk []) ~action_required:true;
  probe "unspecified deferral" ~degraded_retry_deferred:{retry with fallback_reason = Deferred_runtime_lane}
    local (walk []) ~action_required:true;
  probe "rescheduled without matching admission" ~degraded_retry_deferred:retry
    local None ~action_required:true;
  probe "no alternative" local (walk []) ~action_required:true;
  probe "no observation" local None ~action_required:true;
  probe "same client" local (walk [{spare with runtime_id}]) ~action_required:true;
  probe "different terminal" local (walk ~terminal:declared [spare]) ~action_required:true;
  probe "different attempt" local (walk ~rejected:{failure with attempt = 0} [spare])
    ~action_required:true;
  probe "client was invoked" local (walk ~rejected:{failure with dispatch = Dispatched} [spare])
    ~action_required:true;
  probe "declaration refused" declared
    (walk ~terminal:declared ~rejected:(Evidence.observe_failure ~runtime_id ~attempt
       ~dispatch:Rejected_before_dispatch (Refusal.core_error declared)) [spare])
    ~action_required:true
;;

let () =
  let disposition_of ?(runtime_outcome = base_receipt.runtime_outcome) wire =
    R.operator_disposition
      { base_receipt with terminal_reason = Tr.Failed (failure_of wire); runtime_outcome }
  in
  let canonical = disposition_of "config_error" in
  check
    "a configuration error requires operator action"
    (canonical = (R.Disp_operator_action_required, R.Reason_config_invalid));
  (* The point of the pair: same disposition, different reason. If the two
     classes are ever collapsed into one, this stops holding. *)
  let refused = disposition_of "api_error_authorization" in
  check
    "an authorization refusal requires operator action under its own reason"
    (refused = (R.Disp_operator_action_required, R.Reason_authorization_refused));
  check
    "a config error and an authorization refusal carry different reasons"
    (snd canonical <> snd refused);
  (* Every failure the operator-action bucket accepts, and which half it lands
     in. Exhaustive with no wildcard, so a class added later has to be
     answered here rather than silently reported as "neither". *)
  let half = function
    | Tr.Config_invalid -> "config"
    | Tr.Authorization_refused -> "authorization"
    | Tr.Runtime_exhausted
    | Tr.Provider_runtime_failure _
    | Tr.Transcript_corruption
    | Tr.Official_client_session_refused _
    | Tr.Effect_review_required _
    | Tr.Accept_rejected
    | Tr.Internal_error
    | Tr.No_failure_policy -> "neither"
  in
  List.iter
    (fun (wire, expected) ->
       check
         (Printf.sprintf "%s lands in the %s half" wire expected)
         (String.equal (half (Tr.failure_class (failure_of wire))) expected))
    [ "config_error", "config"
    ; "provider_error_invalid_config:multimodal_input", "config"
    ; "api_error_auth", "authorization"
    ; "api_error_authorization", "authorization"
    ; "provider_error_auth", "authorization"
    ; "provider_error_authorization", "authorization"
    ];
  check
    "a configuration error emits an operator broadcast"
    (R.needs_operator_broadcast (fst canonical));
  (* Nothing was dispatched, so there is no effect to review, and the broken
     history fails every later turn until an operator purges it. *)
  let transcript_corruption = disposition_of "incomplete_tool_transcript" in
  check
    "transcript corruption asks the operator to repair the history"
    (transcript_corruption
     = (R.Disp_operator_action_required, R.Reason_transcript_corruption));
  check
    "transcript corruption emits operator broadcast"
    (R.needs_operator_broadcast (fst transcript_corruption));
  let fenced_json = Keeper_internal_error.masc_internal_error_to_json fenced_error in
  check
    "provider-attempt fence codec emits the canonical kind"
    (Json_util.get_string fenced_json "kind"
     = Some Keeper_internal_error.provider_attempt_effect_fenced_kind);
  check
    "provider-attempt fence codec round-trips the typed evidence"
    (Keeper_internal_error.parse_masc_internal_error_json fenced_json
     = Some fenced_error);
  let fenced_wire = Keeper_internal_error.provider_attempt_effect_fenced_kind in
  let lost_json = Keeper_internal_error.masc_internal_error_to_json lost_error in
  check
    "tool-correction-lost codec emits the canonical kind"
    (Json_util.get_string lost_json "kind"
     = Some Keeper_internal_error.tool_correction_lost_kind);
  check
    "tool-correction-lost codec round-trips the typed evidence"
    (Keeper_internal_error.parse_masc_internal_error_json lost_json
     = Some lost_error);
  let lost_wire = Keeper_internal_error.tool_correction_lost_kind in
  let lost_disposition =
    R.operator_disposition
      { base_receipt with
        terminal_reason = Tr.Failed (failure_of lost_wire)
      ; error_kind = Some (R.error_kind_of_string "internal")
      ; outcome = `Error
      ; runtime_outcome = R.Runtime_failed
      }
  in
  check
    "tool-correction-lost asks for an effect review under its own typed reason"
    (lost_disposition
     = (R.Disp_effect_review_required, R.Reason_tool_correction_lost));
  check
    "tool-correction-lost emits an operator broadcast"
    (R.needs_operator_broadcast (fst lost_disposition));
  check
    "tool-correction-lost reason has the canonical dashboard wire"
    (String.equal
       (R.operator_disposition_reason_to_string (snd lost_disposition))
       lost_wire);
  let unmapped_metric = Keeper_metrics.(to_string ReceiptUnmappedDisposition) in
  let unmapped_before = Masc.Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let fenced_receipt =
    { base_receipt with
      terminal_reason = Tr.Failed (failure_of fenced_wire)
    ; error_kind = Some (R.error_kind_of_string "internal")
    ; outcome = `Error
    ; runtime_outcome = R.Runtime_failed
    }
  in
  let fenced_disposition = R.operator_disposition fenced_receipt in
  let unmapped_after = Masc.Otel_metric_store.metric_value_or_zero unmapped_metric () in
  check
    "provider-attempt fence asks for an effect review with a typed reason"
    (fenced_disposition
     = (R.Disp_effect_review_required, R.Reason_provider_attempt_effect_fenced));
  (* What an operator and the dashboard read is the receipt row, so check the
     wire it carries, not only the pair. *)
  check
    "a fenced receipt row carries effect_review_required"
    (Json_util.get_string (R.to_json fenced_receipt) "operator_disposition"
     = Some "effect_review_required");
  check
    "a fenced receipt row carries the fence's spelling"
    (Json_util.get_string (R.to_json fenced_receipt) "terminal_reason_code"
     = Some fenced_wire);
  check
    "provider-attempt fence reason has the canonical dashboard wire"
    (String.equal
       (R.operator_disposition_reason_to_string (snd fenced_disposition))
       fenced_wire);
  check
    "attempted provider effect still forbids same-turn retry"
    (not
       (Keeper_provider_attempt_effect_core.allows_same_turn_retry
          Keeper_provider_attempt_effect_core.Effect_attempted));
  check
    "provider-attempt fence still emits an operator broadcast"
    (R.needs_operator_broadcast (fst fenced_disposition));
  check
    "provider-attempt fence does not increment the unmapped regression metric"
    (Float.equal unmapped_before unmapped_after)
;;

let () =
  let completed_stop = (Runtime_agent.Completed { provider_turn_ordinal = 0 }) in
  let receipt =
    { base_receipt with
      outcome = `Ok
    ; terminal_reason = R.terminal_reason_of_stop_reason completed_stop
    ; completion_contract_result = R.Completion_tool_execution_observed
    ; runtime_outcome = R.Runtime_completed
    ; stop_reason = Some completed_stop
    }
  in
  let json = R.to_json receipt in
  check
    "one receipt uses canonical terminal success"
    (Json_util.get_string json "terminal_reason_code" = Some "success");
  check
    "the same receipt preserves runtime stop completed"
    (Json_util.get_string json "stop_reason" = Some "completed");
  let no_visible_output =
    { receipt with completion_contract_result = R.Completion_no_visible_output }
  in
  let disposition = fst (R.operator_disposition no_visible_output) in
  check
    "runtime completion ignores missing visible-output observation"
    (disposition = R.Disp_pass)
;;

let () =
  let input_required_receipt =
    { base_receipt with
      outcome = `Ok
    ; terminal_reason = Tr.Input_required
    ; completion_contract_result = R.Completion_observation_unknown
    ; runtime_outcome = R.Runtime_completed
    }
  in
  let got = R.operator_disposition input_required_receipt in
  let want = R.Disp_pass, R.Reason_input_required in
  check "input-required receipt stays non-paging and explicitly classified"
    (got = want)
;;

(* Field matrix axes. Kept small but covering the dimensions the
   classifier branches on. *)
let codes = List.map snd corpus

let error_kinds =
  [ None
  ; Some (R.error_kind_of_string "config")
  ; Some (R.error_kind_of_string "auth")
  ; Some (R.error_kind_of_string "api")
  ; Some (R.error_kind_of_string "mcp")
  ; Some (R.error_kind_of_string "internal")
  ; Some (R.error_kind_of_string "provider")
  ; Some (R.error_kind_of_string "io")
  ]

(* The receipt carries the two degraded-retry lanes separately: the one an
   earlier turn took up, and the one it leaves behind. Either puts the turn on
   a degraded-retry disposition, and a turn can hold both -- it took a lane up,
   failed there, and deferred another -- so the axis walks all four. *)
let applied_lane =
  { EC.next_runtime = "runtime-2"; fallback_reason = EC.Rate_limit }
;;

(* The terminal tool can succeed before the pipeline loses the durable
   acknowledgement. A previous runtime switch says nothing about that write. *)
let () =
  let module E = Agent_core.Error in
  let module T = Agent_core.Tool_contract in
  List.iter
    (fun (effect_disposition, expected_code) ->
       let invocation =
         T.Invocation.create
           ~tool_use_id:"artifact-1"
           ~turn:1
           ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1; execution_mode = T.Serial }
           ~completion:(T.Terminal_after_success (E.terminal_effect_disposition effect_disposition))
       in
       let error =
         E.Agent
           (E.TerminalToolDurabilityFailed
              { invocation; effect_disposition; detail = "receipt persistence failed" })
       in
       check_effect_review error;
       let terminal = Masc.Keeper_turn_terminal.of_failure ~raw_error:"" error in
       check "the ledger directs a lost tool receipt to the same effect review"
         (terminal.next_action = Some "review_effect_before_retry"
          && Masc.Keeper_turn_terminal.code terminal = expected_code);
       let module T = Masc.Keeper_turn_terminal in
       check "durability errors use the same review codec"
         (Option.exists (fun (read : T.t) ->
            Masc.Keeper_turn_disposition.equal read.disposition terminal.disposition)
            (T.of_json (T.to_json terminal)));
       List.iter
         (fun (degraded_retry_applied, runtime_fallback_applied) ->
            let receipt =
              { base_receipt with
                terminal_reason = Tr.Failed error
              ; runtime_outcome = R.Runtime_failed
              ; degraded_retry_applied
              ; runtime_fallback_applied
              }
            in
            let row = R.to_json receipt in
            check
              "a lost terminal tool receipt requires checking the effect before another attempt"
              (R.receipt_operator_disposition row
               = Some (R.Disp_effect_review_required, R.Reason_terminal_effect_failed));
            check
              "the receipt keeps the failed invocation and its effect disposition"
              (Json_util.get_string_nonempty row "terminal_reason_code"
               = Some expected_code))
         [ None, false; None, true; Some applied_lane, false ])
    [ ( E.proven_post_terminal_effect
      , "agent_error_terminal_tool_durability_failed:tool_use_id=artifact-1,effect_disposition=proven_post_effect" )
    ; ( E.unknown_terminal_effect
      , "agent_error_terminal_tool_durability_failed:tool_use_id=artifact-1,effect_disposition=effect_outcome_unknown" )
    ]
;;

let deferred_lane =
  { EC.next_runtime = "runtime-3"; fallback_reason = EC.Deferred_runtime_lane }
;;

let degraded_lane_label = function
  | `Neither -> "neither"
  | `Applied -> "applied"
  | `Deferred -> "deferred"
  | `Both -> "both"
;;

let degraded_lanes_of_case = function
  | `Neither -> None, None
  | `Applied -> Some applied_lane, None
  | `Deferred -> None, Some deferred_lane
  | `Both -> Some applied_lane, Some deferred_lane
;;

let degraded_cases = [ `Neither; `Applied; `Deferred; `Both ]
let fallback_bools = [ false; true ]

let runtime_outcomes =
  [ R.Runtime_completed
  ; R.Runtime_failed
  ; R.Runtime_passed_to_next_model
  ; R.Runtime_not_observed
  ; R.Runtime_not_dispatched
  ]

let completion_contract_results =
  [ R.Completion_observation_unknown
  ; R.Completion_not_dispatched
  ; R.Completion_no_visible_output
  ; R.Completion_response_observed
  ; R.Completion_tool_execution_observed
  ]

let outcomes = [ `Ok; `Error; `Cancelled; `Skipped ]

let disp_pair_to_string (d, r) =
  Printf.sprintf
    "(%s, %s)"
    (R.operator_disposition_kind_to_string d)
    (R.operator_disposition_reason_to_string r)
;;

let test_receipt_pair kind reason extras =
  R.receipt_operator_disposition
    (`Assoc ([ "operator_disposition", `String kind
             ; "operator_disposition_reason", `String reason ] @ extras))
;;

let () =
  List.iter (fun (kind, reason) ->
    check ("inconsistent receipt: " ^ kind ^ "/" ^ reason)
      (test_receipt_pair kind reason [] = None))
    [ "pass", "terminal_effect_failed"
    ; "effect_review_required", "healthy"
    ; "operator_action_required", "tool_correction_lost"
    ; "retry_later", "authorization_refused"
    ; "unknown", "healthy" ];
  List.iter (fun (field, duplicate) ->
    check ("duplicate " ^ field ^ " is ambiguous")
      (test_receipt_pair "pass" "healthy" [field, `String duplicate] = None))
    [ "operator_disposition", "pass"
    ; "operator_disposition", "effect_review_required"
    ; "operator_disposition_reason", "healthy"
    ; "operator_disposition_reason", "terminal_effect_failed" ]
;;

(* The frozen classifier and the separate session-refusal cases give
   an independent set of attainable pairs for the receipt reader. *)
let expected_pairs = Hashtbl.create (List.length R.all_of_operator_disposition_reason)

(* To keep the product bounded we vary the most behaviour-determining axes
   fully and pin the others to representative values per code, plus a
   focused sub-matrix over the provider/route axes. *)
let () =
  let count = ref 0 in
  let mismatches = ref 0 in
  List.iter
    (fun code ->
       List.iter
         (fun error_kind ->
            List.iter
              (fun degraded ->
                 List.iter
                   (fun fallback ->
                      List.iter
                        (fun runtime_outcome ->
                           List.iter
                             (fun tcr ->
                                List.iter
                                  (fun outcome ->
                                     let degraded_retry_applied, degraded_retry_deferred =
                                       degraded_lanes_of_case degraded
                                     in
                                     let receipt =
                                       { base_receipt with
                                         terminal_reason = code
                                       ; error_kind
                                       ; degraded_retry_applied
                                       ; degraded_retry_deferred
                                       ; runtime_fallback_applied = fallback
                                       ; runtime_outcome
                                       ; completion_contract_result = tcr
                                       ; outcome
                                       }
                                     in
                                     incr count;
                                     let want =
                                       frozen_operator_disposition receipt
                                     in
                                     let got =
                                       R.operator_disposition receipt
                                     in
                                     Hashtbl.replace expected_pairs want ();
                                     if want <> got
                                     then (
                                       incr mismatches;
                                       if !mismatches <= 20
                                       then
                                         check
                                           (Printf.sprintf
                                              "disp-mismatch code=%S ek=%s out=%s ro=%s tcr=%s deg=%s fb=%b want=%s got=%s"
                                              (Tr.to_wire code)
                                              (match error_kind with
                                               | None -> "none"
                                               | Some k -> R.error_kind_to_string k)
                                              (R.outcome_kind_to_string outcome)
                                              (R.runtime_outcome_to_string
                                                 runtime_outcome)
                                              (R.completion_contract_result_to_string tcr)
                                              (degraded_lane_label degraded)
                                              fallback
                                              (disp_pair_to_string want)
                                              (disp_pair_to_string got))
                                           false))
                                  outcomes)
                             completion_contract_results)
                        runtime_outcomes)
                   fallback_bools)
              degraded_cases)
         error_kinds)
    codes;
  Printf.printf
    "test_keeper_terminal_reason_typed: matrix cases=%d mismatches=%d\n"
    !count
    !mismatches
;;

(* How many failing receipts a walk below spells out in its check name. *)
let shown_failures = 10

(* [Disp_unknown] means the classifier had no arm for the receipt, and the arm
   that returns it is the one that pairs it with [Reason_unmapped_runtime_state]
   and counts [ReceiptUnmappedDisposition]. So for every receipt the three
   agree. A known cause that returns [Disp_unknown] from its own arm breaks the
   agreement: its arm names its own reason and counts nothing (#38414). The
   walk covers every receipt field the classifier branches on. *)
let () =
  let unmapped_metric = Keeper_metrics.(to_string ReceiptUnmappedDisposition) in
  let disagreements = ref [] in
  List.iter
    (fun code ->
       List.iter
         (fun outcome ->
            List.iter
              (fun runtime_outcome ->
                 List.iter
                   (fun degraded ->
                      List.iter
                        (fun runtime_fallback_applied ->
                           let degraded_retry_applied, degraded_retry_deferred =
                             degraded_lanes_of_case degraded
                           in
                           let receipt =
                             { base_receipt with
                               terminal_reason = code
                             ; outcome
                             ; runtime_outcome
                             ; degraded_retry_applied
                             ; degraded_retry_deferred
                             ; runtime_fallback_applied
                             }
                           in
                           let before =
                             Masc.Otel_metric_store.metric_value_or_zero
                               unmapped_metric
                               ()
                           in
                           let disposition, reason = R.operator_disposition receipt in
                           let after =
                             Masc.Otel_metric_store.metric_value_or_zero
                               unmapped_metric
                               ()
                           in
                           let unknown = disposition = R.Disp_unknown in
                           let unmapped_reason =
                             reason = R.Reason_unmapped_runtime_state
                           in
                           let counted = not (Float.equal before after) in
                           if not (unknown = unmapped_reason && unknown = counted)
                           then
                             disagreements
                             := Printf.sprintf
                                  "code=%S out=%s ro=%s deg=%s fb=%b got=%s counted=%b"
                                  (Tr.to_wire code)
                                  (R.outcome_kind_to_string outcome)
                                  (R.runtime_outcome_to_string runtime_outcome)
                                  (degraded_lane_label degraded)
                                  runtime_fallback_applied
                                  (disp_pair_to_string (disposition, reason))
                                  counted
                                :: !disagreements)
                        fallback_bools)
                   degraded_cases)
              runtime_outcomes)
         outcomes)
    codes;
  let disagreements = List.rev !disagreements in
  check
    (Printf.sprintf
       "Disp_unknown comes only from the unmapped arm (%d disagreement(s)): %s"
       (List.length disagreements)
       (String.concat
          "; "
          (List.filteri (fun index _ -> index < shown_failures) disagreements)))
    (disagreements = [])
;;

(* The classifier returns [Disp_fail_open_next_runtime] on two grounds only: a
   degraded-retry lane on the receipt (taken up or deferred), or a terminal
   reason that is a fact of one runtime alone ([Runtime_exhausted], and the
   official-client refusals the lane walk moves past). The matrix above pins
   the arms that exist today. This walk bounds the ones added later: it fails
   when an arm returns the kind without either ground. It covers every receipt
   field the classifier branches on, and adds the official-client refusals,
   which the corpus does not hold. *)
let () =
  let module Refusal = Keeper_official_client_session_refusal in
  let is_a_fact_of_one_runtime = function
    | Tr.Failed err ->
      (match Tr.failure_class err with
       | Tr.Runtime_exhausted -> true
       | Tr.Official_client_session_refused refusal ->
         (match Refusal.lane_step refusal with
          | Refusal.Next_candidate -> true
          | Refusal.Stop_lane -> false)
       | Tr.Config_invalid
       | Tr.Authorization_refused
       | Tr.Provider_runtime_failure _
       | Tr.Transcript_corruption
       | Tr.Effect_review_required _
       | Tr.Accept_rejected
       | Tr.Internal_error
       | Tr.No_failure_policy -> false)
    | Tr.Completed
    | Tr.Checkpoint
    | Tr.Input_required
    | Tr.Supervisor_stop
    | Tr.External_cancel
    | Tr.Phase_not_executable _
    | Tr.Registry_phase_missing -> false
  in
  let refusal_codes =
    List.map (fun refusal -> Tr.Failed (Refusal.core_error refusal)) Refusal.all
  in
  let ungrounded = ref [] in
  List.iter
    (fun code ->
       List.iter
         (fun outcome ->
            List.iter
              (fun runtime_outcome ->
                 List.iter
                   (fun degraded ->
                      List.iter
                        (fun runtime_fallback_applied ->
                           let degraded_retry_applied, degraded_retry_deferred =
                             degraded_lanes_of_case degraded
                           in
                           let receipt =
                             { base_receipt with
                               terminal_reason = code
                             ; outcome
                             ; runtime_outcome
                             ; degraded_retry_applied
                             ; degraded_retry_deferred
                             ; runtime_fallback_applied
                             }
                           in
                           let grounded =
                             Option.is_some degraded_retry_applied
                             || Option.is_some degraded_retry_deferred
                             || is_a_fact_of_one_runtime code
                           in
                           let disposition, reason = R.operator_disposition receipt in
                           if
                             disposition = R.Disp_fail_open_next_runtime
                             && not grounded
                           then
                             ungrounded
                             := Printf.sprintf
                                  "code=%S out=%s ro=%s fb=%b got=%s"
                                  (Tr.to_wire code)
                                  (R.outcome_kind_to_string outcome)
                                  (R.runtime_outcome_to_string runtime_outcome)
                                  runtime_fallback_applied
                                  (disp_pair_to_string (disposition, reason))
                                :: !ungrounded)
                        fallback_bools)
                   degraded_cases)
              runtime_outcomes)
         outcomes)
    (codes @ refusal_codes);
  let ungrounded = List.rev !ungrounded in
  check
    (Printf.sprintf
       "fail_open_next_runtime needs a degraded-retry lane or a failure of one \
        runtime alone (%d without): %s"
       (List.length ungrounded)
       (String.concat
          "; "
          (List.filteri (fun index _ -> index < shown_failures) ungrounded)))
    (ungrounded = [])
;;

(* The class of a failure, with no wildcard, so a class added later is
   answered here. *)
let class_label = function
  | Tr.Provider_runtime_failure Tr.Transient -> "transient provider failure"
  | Tr.Provider_runtime_failure Tr.Persistent -> "persistent provider failure"
  | Tr.Provider_runtime_failure Tr.Request_rejected -> "rejected provider request"
  | Tr.Runtime_exhausted -> "runtime exhausted"
  | Tr.Config_invalid -> "config invalid"
  | Tr.Authorization_refused -> "authorization refused"
  | Tr.Transcript_corruption -> "transcript corruption"
  | Tr.Official_client_session_refused _ -> "official-client session refused"
  | Tr.Effect_review_required Tr.Provider_attempt_effect_fenced -> "effect fenced"
  | Tr.Effect_review_required Tr.Tool_correction_lost -> "tool correction lost"
  | Tr.Accept_rejected -> "accept rejected"
  | Tr.Effect_review_required Tr.Terminal_effect_failed -> "terminal effect failed"
  | Tr.Internal_error -> "internal error"
  | Tr.No_failure_policy -> "no failure policy"
;;

let check_class wire expected =
  let got = class_label (Tr.failure_class (failure_of wire)) in
  check
    (Printf.sprintf "%s is a %s (got %s)" wire expected got)
    (String.equal got expected)
;;

let () =
  let code = "provider_error_timeout:http_operation" in
  check_class code "transient provider failure";
  let receipt =
    { base_receipt with
      terminal_reason = Tr.Failed (failure_of code)
    ; error_kind = Some (R.error_kind_of_string "provider")
    ; outcome = `Error
    ; runtime_outcome = R.Runtime_failed
    }
  in
  let got = R.operator_disposition receipt in
  let want = R.Disp_retry_later, R.Reason_transient_runtime_retry in
  check
    (Printf.sprintf
       "provider timeout marker disposition want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want)
  ;
  check
    "terminal transient retry-later does not page the operator"
    (not (R.needs_operator_broadcast (fst got)))
;;

(* RFC #52028 §2.3: a provider [Connect_failed] writes its kind. Only the
   [timeout] kind is transient, like the network timeout markers; a name lookup
   that did not open stays a provider runtime failure that is not retried. *)
let () =
  let code = "provider_error_connect_failed:timeout" in
  check_class code "transient provider failure";
  check
    "provider connect-failed timeout is the named wire"
    (String.equal code Tr.wire_provider_error_connect_failed_timeout);
  let receipt =
    { base_receipt with
      terminal_reason = Tr.Failed (failure_of code)
    ; error_kind = Some (R.error_kind_of_string "provider")
    ; outcome = `Error
    ; runtime_outcome = R.Runtime_failed
    }
  in
  let got = R.operator_disposition receipt in
  let want = R.Disp_retry_later, R.Reason_transient_runtime_retry in
  check
    (Printf.sprintf
       "provider connect-failed timeout disposition want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  check_class "provider_error_connect_failed:connection_refused" "persistent provider failure";
  check_class "provider_error_network:timeout" "transient provider failure";
  check_class
    "provider_error_network:connection_reset:first_token"
    "persistent provider failure";
  List.iter
    (fun wire -> check_class wire "transient provider failure")
    [ "api_error_timeout"; "api_error_network"; "api_error_connect_failed" ];
  check_class "runtime_connection_closed" "persistent provider failure";
  check_class "host_stopped_turn" "internal error"
;;

let () =
  let code = "provider_error_parse" in
  check_class code "persistent provider failure";
  let receipt =
    { base_receipt with
      terminal_reason = Tr.Failed (failure_of code)
    ; error_kind = Some (R.error_kind_of_string "provider")
    ; outcome = `Error
    ; runtime_outcome = R.Runtime_failed
    }
  in
  let got = R.operator_disposition receipt in
  let want = R.Disp_retry_later, R.Reason_provider_runtime_error in
  check
    (Printf.sprintf
       "provider parse marker disposition want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  check
    "terminal provider rejection retry-later does not page the operator"
    (not (R.needs_operator_broadcast (fst got)))
;;

(* #59904: an HTTP 400 request rejection without a fallback lane cannot succeed
   by retrying the same runtime, so it requires operator action and keeps the
   Keeper blocked on Pulse instead of retrying silently. When another lane is
   scheduled, the fallback disposition still wins. *)
let () =
  let module Blocker = Masc.Keeper_status_bridge_blocker in
  let code = "api_error_invalid_request" in
  check_class code "rejected provider request";
  let err = failure_of code in
  let receipt =
    { base_receipt with
      terminal_reason = Tr.Failed err
    ; error_kind = Some (R.error_kind_of_string "api")
    ; outcome = `Error
    ; runtime_outcome = R.Runtime_failed
    }
  in
  let got = R.operator_disposition receipt in
  let want = R.Disp_operator_action_required, R.Reason_provider_runtime_error in
  check
    (Printf.sprintf
       "invalid request disposition want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  check
    "invalid request without fallback pages the operator"
    (R.needs_operator_broadcast (fst got));
  let blocker =
    { Blocker.blocker_class = Blocker.Blocked_by_provider_runtime_error
    ; headline = "provider runtime error"
    ; summary = lazy "400 invalid_request"
    ; diagnostic = None
    }
  in
  check
    "invalid request keeps attention blocked"
    (match Blocker.attention_of_blocker ~disposition:(Some got) ~wakes_on_its_own:true (Some blocker) with
     | Blocker.Attention_blocked _ -> true
     | Blocker.Attention_clear | Blocker.Attention_retrying -> false);
  let deferred = { receipt with degraded_retry_deferred = Some deferred_lane } in
  check
    "invalid request with degraded retry defers to next runtime"
    (R.operator_disposition deferred = (R.Disp_fail_open_next_runtime, R.Reason_degraded_retry));
  List.iter
    (fun (label, reason) ->
       let retryable_err =
         Agent_core.Error.Api (Agent_core.Retry.InvalidRequest { message = label; reason })
       in
       let r = { receipt with terminal_reason = Tr.Failed retryable_err } in
       check
         (label ^ " stays retry_later")
         (R.operator_disposition r = (R.Disp_retry_later, R.Reason_provider_runtime_error)))
    [ "json_parse_error", Agent_core.Retry.Json_parse_error
    ; "refusal_body_not_received", Agent_core.Retry.Refusal_body_not_received
    ]
;;

let () =
  let completed_receipt =
    { base_receipt with
      terminal_reason = Tr.Completed
    ; outcome = `Ok
    ; runtime_outcome = R.Runtime_completed
    ; completion_contract_result = R.Completion_no_visible_output
    }
  in
  let got = R.operator_disposition completed_receipt in
  let want = R.Disp_pass, R.Reason_healthy in
  check
    (Printf.sprintf
       "completed receipt ignores missing visible-output observation want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  let active_receipt = { completed_receipt with current_task_id = Some "TASK-1" } in
  let got = R.operator_disposition active_receipt in
  let want = R.Disp_pass, R.Reason_healthy in
  check
    (Printf.sprintf
       "active-task completion observation does not alter disposition want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  check
    "completion observation does not request an operator broadcast"
    (not (R.needs_operator_broadcast (fst got)))
;;

(* Completion evidence is an observation axis only. Varying work scope and
   world-observation context must not change the terminal disposition. *)
let () =
  let coordination_receipt ?(actionable_signal = Some C.No_actionable_signal) () =
    { base_receipt with
      terminal_reason = Tr.Completed
    ; outcome = `Ok
    ; runtime_outcome = R.Runtime_completed
    ; completion_contract_result = R.Completion_no_visible_output
    ; actionable_signal
    }
  in
  let got = R.operator_disposition (coordination_receipt ()) in
  let want = R.Disp_pass, R.Reason_healthy in
  check
    (Printf.sprintf
       "coordination keeper with goals + no actionable signal is healthy want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  check
    "healthy idle coordination turn does not need an operator broadcast"
    (not (R.needs_operator_broadcast (fst got)));
  let got =
    R.operator_disposition
      (coordination_receipt ~actionable_signal:(Some C.Has_unclaimed_tasks) ())
  in
  let want = R.Disp_pass, R.Reason_healthy in
  check
    (Printf.sprintf
       "completion observation with unclaimed tasks is still healthy want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want);
  check
    "unclaimed-task completion observation does not request an operator broadcast"
    (not (R.needs_operator_broadcast (fst got)));
  let got = R.operator_disposition (coordination_receipt ~actionable_signal:None ()) in
  let want = R.Disp_pass, R.Reason_healthy in
  check
    (Printf.sprintf
       "completion evidence and world-observation absence remain independent want=%s got=%s"
       (disp_pair_to_string want)
       (disp_pair_to_string got))
    (got = want)
;;

let () =
  with_temp_dir "keeper-checkpoint-turn-persist" @@ fun workspace_dir ->
  let keeper_name = "checkpoint-turn-persist" in
  let config = Masc.Workspace.default_config workspace_dir in
  let meta : KMC.keeper_meta =
    meta_fixture_exn
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String "trace-checkpoint-turn-persist"
        ])
  in
  write_meta_exn config meta;
  let original_meta = read_meta_exn config keeper_name in
  let usage = original_meta.runtime.usage in
  let updated_meta =
    { original_meta with
      runtime =
        { original_meta.runtime with
          usage =
            { usage with
              total_turns = usage.total_turns + 1
            ; last_turn_ts = 12345.0
            }
        }
    }
  in
  let returned =
    with_owner_inventory config (fun () ->
      UTS.persist_terminal_turn_meta
        ~config
        ~original_meta
        ~updated_meta)
  in
  let persisted = read_meta_exn config keeper_name in
  check "checkpoint returns advanced turn usage"
    (returned.runtime.usage.total_turns = updated_meta.runtime.usage.total_turns);
  check
    "checkpoint persists advanced turn usage"
    (persisted.runtime.usage.total_turns = updated_meta.runtime.usage.total_turns)
;;

let scheduled_lane =
  Masc.Keeper_execution_outcome.Autonomous
    { should_run = true; channel = Scheduled_autonomous;
      verdict = Run { reasons = Scheduled_autonomous_turn, [] };
      since_last_scheduled_autonomous = None }
;;

let () =
  with_temp_dir "keeper-success-clears-stale-provider-failure" @@ fun workspace_dir ->
  let keeper_name = "success-clears-stale-provider-failure" in
  let config = Masc.Workspace.default_config workspace_dir in
  let meta : KMC.keeper_meta =
    meta_fixture_exn
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String "trace-success-clears-stale-provider-failure"
        ])
  in
  let run_result
        ?(stop_reason = (Runtime_agent.Completed { provider_turn_ordinal = 0 }))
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
  in
  let direct_outcome =
    let () =
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
      let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
      Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot) @@ fun () ->
      let runtime_path = Filename.concat workspace_dir "runtime.toml" in
      Fs_compat.save_file runtime_path {|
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
|};
      (match Runtime.init_default ~config_path:runtime_path with
       | Ok () -> () | Error detail -> failwith detail);
      (* Exercise the real success handler, durable decision serialization and
         trust reader. The request-free checkpoint must never become a human
         input request merely because both stop before ordinary completion. *)
      List.iter
        (fun (name, stop_reason, expected_code, expected_action) ->
           with_temp_dir ("keeper-stop-" ^ name) @@ fun base_path ->
           let config = Masc.Workspace.default_config base_path in
           ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
           let meta = meta_fixture_exn
             (`Assoc ["name", `String name; "trace_id", `String ("trace-" ^ name)]) in
           write_meta_exn config meta;
           Eio.Switch.run @@ fun sw ->
           (match Masc.Keeper_owner_registry.install_from_store ~sw
                    ~operation_runner:None config with
            | Ok _ -> ()
            | Error error -> failwith (Masc.Keeper_owner_registry.install_error_to_string error));
           let entry = Masc.Keeper_registry.For_testing.register
             ~base_path:config.base_path meta.name meta in
           Fun.protect
             ~finally:(fun () -> ignore (Masc.Keeper_registry.unregister_exact entry))
           @@ fun () ->
           let observation = Masc.Keeper_world_observation.observe
             ~pending_board_events:[] ~config ~meta in
           let result = { (run_result ~stop_reason ()) with
             runtime_id = "test_provider.test-model";
             turn_outcome =
               Masc.Keeper_turn_outcome.of_result_surface
                 ~response_text:"done" stop_reason } in
           let execution = Masc.Keeper_execution_outcome.create
             ~lane:Masc.Keeper_execution_outcome.Direct result in
           let Masc.Keeper_unified_turn_success.Completed updated =
             Masc.Keeper_unified_turn_success.handle ~config ~meta
               ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
               ~observation ~latency_ms:1 ~degraded_retry_applied:None
               ~degraded_retry_deferred:None ~keeper_turn_id:1 ~spend:[]
               ~settled_start:None execution in
           let metrics_store = Masc.Keeper_types_support.keeper_metrics_store config name in
           let metrics_row =
             match Dated_jsonl.read_recent_result metrics_store 1 with
             | Ok [Dated_jsonl.Parsed row] -> row
             | Ok [Dated_jsonl.Malformed_json {detail; _}] ->
                 failwith ("malformed metrics row: " ^ detail)
             | Ok _ -> failwith "expected one durable metrics row"
             | Error error -> failwith (Dated_jsonl.read_error_to_string error)
           in
           let metric_member = Yojson.Safe.Util.member in
           check (name ^ " metrics row keeps its unified turn id")
             (metric_member "keeper_turn_id" metrics_row = `Int 1);
           check (name ^ " metrics row marks the readable backlog authoritative")
             (metric_member "backlog_observation_authoritative" metrics_row = `Bool true);
           check (name ^ " metrics row records the empty claimable backlog")
             (metric_member "claimable_task_count" metrics_row = `Int 0);
           let log_path = Masc.Keeper_types_support.keeper_decision_log_path config name in
           let decision = Fs_compat.load_file log_path |> String.split_on_char '\n'
             |> List.filter (fun line -> line <> "") |> List.rev |> List.hd
             |> Yojson.Safe.from_string in
           let member = Yojson.Safe.Util.member in
           let terminal = member "terminal_reason" decision in
           check (name ^ " actual handler persists exact terminal disposition")
             (member "code" terminal = `String expected_code);
           check (name ^ " actual handler persists correct human action")
             (member "next_action" terminal = expected_action);
           check (name ^ " summary distinguishes continuation from human input")
             (member "summary" terminal = `String
                (if expected_code = "checkpoint" then "continuation checkpoint"
                 else "agent paused to request human input"));
           check (name ^ " original stop cause survives decision serialization")
             (member "stop_reason" (member "telemetry" decision)
              = `String (R.stop_reason_to_string stop_reason));
           let trust = Masc.Keeper_runtime_trust_snapshot.For_testing.snapshot_json_inner_with_pending_reader
             ~read_pending:(fun ~base_path:_ -> Ok []) ~config ~meta:updated in
           let reason = member "latest_terminal_reason" trust in
           check (name ^ " trust reads actual persisted decision") (reason = terminal);
           (* The fallback receipt projection must agree even if no decision
              row was retained. The full stop cause remains separately visible. *)
           let receipt = { base_receipt with keeper_name = name; outcome = `Ok;
             trace_id = Keeper_id.Trace_id.to_string updated.runtime.trace_id;
             turn_count = Some 1;
             runtime_outcome = R.Runtime_completed; stop_reason = Some stop_reason;
             terminal_reason = R.terminal_reason_of_stop_reason stop_reason } in
           let json = R.to_json receipt in
           check (name ^ " receipt agrees with decision classification")
             (member "terminal_reason_code" json = `String expected_code);
           check (name ^ " composite blocks input requests but not a queue yield")
             (Server_dashboard_http_composite_claims.composite_execution_blocked json
              = (expected_code = "input_required"));
           check (name ^ " receipt preserves original stop cause")
             (member "stop_reason" json = `String (R.stop_reason_to_string stop_reason));
           R.append config receipt;
           Sys.remove log_path;
           let fallback = Masc.Keeper_runtime_trust_snapshot.For_testing.snapshot_json_inner_with_pending_reader
             ~read_pending:(fun ~base_path:_ -> Ok []) ~config ~meta:updated in
           let fallback_reason = member "latest_terminal_reason" fallback in
           check (name ^ " trust fallback reads persisted receipt classification")
             (member "code" fallback_reason = `String expected_code);
           check (name ^ " trust receipt fallback preserves human-action distinction")
             (member "next_action" fallback_reason = expected_action))
        [ "queue-checkpoint", Runtime_agent.Yielded_to_durable_stimulus { turns_used = 53 ; provider_turn_ordinal = 17 },
            "checkpoint", `Null
        ; "actual-input", Runtime_agent.InputRequired
            { turns_used = 2; request =
              { request_id = "input-fixture"; participant_name = None;
                question = "Choose the fixture"; schema = None; timeout_s = None;
                created_at = 1000. } },
            "input_required", `String "provide_input_or_decline"
        ];
      (* A success whose rows land hands the execution's start back, so the
         Keeper's next execution does not read the ledger and the raw row left
         after it stays unsettled. A success whose rows the ledger declines
         keeps the start, so the next execution reads the ledger and settles
         that row. So does a success no provider turn ended: no turn row holds
         its reading, and the next execution's read settles the reading's raw
         row. *)
      let input_required = Runtime_agent.InputRequired
        { turns_used = 1; request =
          { request_id = "input-fixture"; participant_name = None;
            question = "Choose the fixture"; schema = None; timeout_s = None;
            created_at = 1000. } } in
      List.iter
        (fun (name, stop_reason, turn_reads, appends_declined, expected_resolved_rows) ->
           with_temp_dir ("keeper-success-start-" ^ name) @@ fun base_path ->
           let config = Masc.Workspace.default_config base_path in
           ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
           let meta = meta_fixture_exn
             (`Assoc ["name", `String name; "trace_id", `String ("trace-" ^ name)]) in
           write_meta_exn config meta;
           Eio.Switch.run @@ fun sw ->
           (match Masc.Keeper_owner_registry.install_from_store ~sw
                    ~operation_runner:None config with
            | Ok _ -> ()
            | Error error -> failwith (Masc.Keeper_owner_registry.install_error_to_string error));
           let entry = Masc.Keeper_registry.For_testing.register
             ~base_path:config.base_path meta.name meta in
           Fun.protect
             ~finally:(fun () -> ignore (Masc.Keeper_registry.unregister_exact entry))
           @@ fun () ->
           let masc_root = Common.masc_dir_from_base_path ~base_path:config.base_path in
           let start_execution () =
             Masc.Keeper_unsettled_spend.settle_before_execution
               ~masc_root ~agent_name:meta.name ~created_at:meta.created_at in
           let settled_start =
             match start_execution () with
             | Some start -> start
             | None -> failwith "a settled ledger hands the execution a start"
           in
           let leave_raw_row ~keeper_turn_id =
             match
               Masc.Keeper_hooks_agent_core.emit_cost_event ~masc_root ~agent_name:meta.name
                 ~task_id:None ~trace_id:("trace-" ^ name) ~keeper_turn_id
                 ~agent_core_turn_ordinal:1 ~model:"test-model" ~input_tokens:50
                 ~output_tokens:5 ~cost_usd:None
                 ~usage_projection:(Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)
                 ~spend_observation:
                   (Masc.Keeper_spend_observation.Agent_core_response
                      { response_id = ""
                      ; ordinal = 1
                      ; model = "test-model"
                      ; usage =
                          Some
                            { Masc.Keeper_usage_resolution.input_tokens = 50
                            ; output_tokens = 5
                            ; cache_creation_input_tokens = Some 0
                            ; cache_read_input_tokens = Some 0
                            ; cost_usd = None
                            }
                      })
                 ~runtime_attempt:("run-left", "test_provider.test-model", 0) ()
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
                 Masc.Keeper_turn_spend.observe_agent_core_response
                   (Masc.Keeper_turn_spend.start_attempt Masc.Keeper_turn_spend.empty
                      ~routing_run_id:"run-left" ~runtime_id:"test_provider.test-model"
                      ~lane_attempt_index:0)
                   ~response_id:"" ~ordinal:1 ~model:"test-model"
                   (Some
                      { Masc.Keeper_usage_resolution.input_tokens = 50
                      ; output_tokens = 5
                      ; cache_creation_input_tokens = Some 0
                      ; cache_read_input_tokens = Some 0
                      ; cost_usd = None
                      })
               with
               | Ok spend -> Masc.Keeper_turn_spend.attempts spend
               | Error Masc.Keeper_turn_spend.No_attempt_started ->
                 failwith "the reading found no attempt")
           in
           let observation = Masc.Keeper_world_observation.observe
             ~pending_board_events:[] ~config ~meta in
           let usage = { Agent_core.Types.zero_api_usage with input_tokens = 100; output_tokens = 10 } in
           let result = { (run_result ~stop_reason ~usage ()) with
             runtime_id = "test_provider.test-model";
             turn_outcome =
               Masc.Keeper_turn_outcome.of_result_surface
                 ~response_text:"done" stop_reason } in
           let execution = Masc.Keeper_execution_outcome.create
             ~lane:Masc.Keeper_execution_outcome.Direct result in
           let handle () =
             let (Masc.Keeper_unified_turn_success.Completed (_ : KMC.keeper_meta)) =
               Masc.Keeper_unified_turn_success.handle ~config ~meta
                 ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
                 ~observation ~latency_ms:1 ~degraded_retry_applied:None
                 ~degraded_retry_deferred:None ~keeper_turn_id:1 ~spend
                 ~settled_start:(Some settled_start) execution
             in
             ()
           in
           if appends_declined
           then (
             Dated_jsonl.set_append_guard (fun (_ : unit -> unit) -> ());
             Fun.protect
               ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
               handle)
           else handle ();
           if not turn_reads then leave_raw_row ~keeper_turn_id:2;
           ignore (start_execution () : Masc.Keeper_unsettled_spend.settled_start option);
           let resolved_rows =
             Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10
             |> List.filter (fun json ->
               match Cost_ledger.of_json json with
               | Ok { Cost_ledger.usage_projection = Cost_ledger.Raw_observation _; _ } -> false
               | Ok { usage_projection = Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _; _ } -> true
               | Error error -> failwith (Cost_ledger.decode_error_to_string error))
           in
           check (name ^ " leaves the expected resolved rows after the next execution starts")
             (List.length resolved_rows = expected_resolved_rows))
        (let completed = Runtime_agent.Completed { provider_turn_ordinal = 1 } in
         [ "rows-written", completed, false, false, 1
         ; "rows-declined", completed, false, true, 1
         ; "input-required-reading", input_required, true, false, 1
         ]);
      let meta =
        { meta with runtime =
            { meta.runtime with usage =
                { meta.runtime.usage with total_turns = 1 } } }
      in
      let call tool_name execution_outcome : Masc.Keeper_agent_result.tool_call_detail =
        { tool_name; provider = "test"; execution_outcome; typed_outcome = None
        ; latency_ms = 1.0; task_id = None; route_evidence = None
        ; input_fingerprint = None; output_fingerprint = None }
      in
      let result =
        { (run_result ()) with tool_calls =
            [ call "tool_read_file" Tool_result.Ok
            ; call "tool_read_file" Tool_result.Ok
            ; call "tool_write_file" Tool_result.Error ] }
      in
      let settlement : Masc.Keeper_agent_run.turn_settlement =
        { result = Ok result
        ; reply_capture = None
        ; degraded_retry_applied = Some applied_lane
        ; degraded_retry_deferred = None
        ; spend = []
        ; settled_start = None
        }
      in
      let observation = Masc.Keeper_world_observation.observe
        ~pending_board_events:[] ~config ~meta in
      (* The Owner allocated a turn past [meta]'s snapshot and the turn
         context cell is still empty, as for a turn that fails before tool
         hooks run (#52839). *)
      let allocated_turn_id = meta.runtime.last_turn_id + 1 in
      Masc.Keeper_unified_metrics_decision.append_decision_record
        ~config ~meta ~keeper_turn_id:allocated_turn_id ~observation ~latency_ms:3
        ~turn_end:Masc.Keeper_unified_metrics_decision.Ended_success
        ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
        ~lane:scheduled_lane
        ~degraded_retry_applied:settlement.degraded_retry_applied
        ~degraded_retry_deferred:settlement.degraded_retry_deferred
        ~result:(Some result) ();
      let log_path = Masc.Keeper_types_support.keeper_decision_log_path config meta.name in
      let row = Fs_compat.load_file log_path |> String.split_on_char '\n'
        |> List.filter (fun row -> row <> "") |> List.rev |> List.hd
        |> Yojson.Safe.from_string in
      check "decision persists the scheduler's own reasons"
        (Yojson.Safe.Util.member "wake_reasons" row = `List [`String "scheduled_autonomous_turn"]);
      check "decision persists executed call count including failed calls"
        (Yojson.Safe.Util.member "tool_call_count" row = `Int 3);
      check "decision preserves repeated canonical tool names"
        (Yojson.Safe.Util.member "tools_used" row =
         `List [ `String "tool_read_file"; `String "tool_read_file";
                 `String "tool_write_file" ]);
      check "decision row names the allocated turn, not meta's previous turn"
        (Yojson.Safe.Util.member "turn_id" row = `Int allocated_turn_id);
      check "decision carries the settlement's applied retry unchanged"
        (Yojson.Safe.Util.member "degraded_retry_applied" row
         = Masc.Keeper_execution_receipt.degraded_retry_json
             settlement.degraded_retry_applied);
      check "decision carries the settlement's absent deferred retry unchanged"
        (Yojson.Safe.Util.member "degraded_retry_deferred" row
         = Masc.Keeper_execution_receipt.degraded_retry_json
             settlement.degraded_retry_deferred);
      let aggregate = compute_model_metrics ~base_path:workspace_dir
        ~window_minutes:60 in
      let total_calls = List.fold_left
        (fun total (stats : Model_inference_metrics.model_stats) ->
           total + stats.total_tool_calls) 0 aggregate.models in
      check "persisted decision reaches dashboard model metrics" (total_calls = 3);
      (* A trace that validates has its records complete and in order, which a
         turn that called no tool has too. *)
      let traced = function
        | Ok value -> value
        | Error error -> failwith (Agent_core.Error.to_string error)
      in
      let trace_ref =
        let sink =
          traced
            (Agent_core.Raw_trace.create
               ~path:(Filename.concat workspace_dir "no-tool-turn.jsonl") ())
        in
        let run =
          traced
            (Agent_core.Raw_trace.start_run sink ~agent_name:meta.name
               ~prompt:"answer in words" ())
        in
        traced
          (Agent_core.Raw_trace.finish_run run ~final_text:(Some "completed")
             ~stop_reason:(Some "end_turn") ~error:None)
      in
      let validation = traced (Agent_core.Raw_trace_query.validate_run trace_ref) in
      check "the trace of a turn without tools validates"
        validation.Agent_core.Raw_trace.ok;
      let usage_resolution, usage_cursor =
        Masc.Keeper_usage_resolution.resolve_in ~cursor:meta.runtime.usage_cursor
          ~basis:Masc.Keeper_usage_resolution.Per_request ~observation:None
          ~observed_at:42.0
      in
      let cycle_counter = Keeper_metrics.(to_string ProactiveOutcome) in
      List.iter
        (fun (said, response_text, expected_outcome, expected_mode, visible) ->
           let result =
             { (run_result ()) with
               response_text
             ; trace_ref = Some trace_ref
             ; run_validation = Some validation
             }
           in
           let labels =
             [ "keeper", meta.name
             ; "outcome", KMC.proactive_cycle_outcome_to_string expected_outcome
             ]
           in
           let counted () =
             Masc.Otel_metric_store.metric_value_or_zero cycle_counter ~labels ()
           in
           let counted_before = counted () in
           let updated =
             Masc.Keeper_unified_metrics.update_metrics_from_result meta
               ~latency_ms:1 ~observation ~usage_resolution ~usage_cursor result
           in
           let cycle = updated.runtime.proactive_rt in
           check (said ^ ": the cycle keeps what the turn did")
             (cycle.last_outcome = expected_outcome);
           check (said ^ ": the cycle counts as visible only when it showed something")
             (cycle.visible_count_total
              = meta.runtime.proactive_rt.visible_count_total + visible);
           check (said ^ ": the cycle counter names the same outcome")
             (Float.equal (counted ()) (counted_before +. 1.0));
           Masc.Keeper_unified_metrics_decision.append_decision_record
             ~config ~meta ~keeper_turn_id:allocated_turn_id ~observation ~latency_ms:1
             ~turn_end:Masc.Keeper_unified_metrics_decision.Ended_success
             ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
             ~lane:scheduled_lane
             ~degraded_retry_applied:None ~degraded_retry_deferred:None
             ~result:(Some result) ();
           let row = Fs_compat.load_file log_path |> String.split_on_char '\n'
             |> List.filter (fun row -> row <> "") |> List.rev |> List.hd
             |> Yojson.Safe.from_string in
           check (said ^ ": the decision row does not claim a tool turn")
             (Yojson.Safe.Util.member "turn_mode" row = `String expected_mode))
        [ "text without tools", "completed", KMC.Proactive_text_response, "text_response", 1
        ; "neither text nor tools", "", KMC.Proactive_silent, "noop", 0
        ]
    in
    Masc.Keeper_execution_outcome.create
      ~lane:Masc.Keeper_execution_outcome.Direct
      (run_result ())
  in
  let autonomous_outcome =
    Masc.Keeper_execution_outcome.create
      ~lane:
        (Masc.Keeper_execution_outcome.Autonomous
           { should_run = true; channel = Reactive; verdict = Run { reasons = Mention_pending, [] };
             since_last_scheduled_autonomous = None })
      (run_result ())
  in
  check
    "direct/autonomous normalize the same response"
    (String.equal
       (Masc.Keeper_execution_outcome.response_text direct_outcome)
       (Masc.Keeper_execution_outcome.response_text autonomous_outcome));
  check
    "direct/autonomous normalize the same terminal class"
    (Masc.Keeper_execution_outcome.terminal direct_outcome
     = Masc.Keeper_execution_outcome.terminal autonomous_outcome);
  check
    "direct projects through reactive metrics channel"
    (Masc.Keeper_execution_outcome.metrics_channel direct_outcome
     = Masc.Keeper_world_observation.Reactive);
  (* The fixtures' usage reports every cache count. *)
  let reported_sample (usage : Agent_core.Types.api_usage)
    : Masc.Keeper_usage_resolution.sample
    =
    { input_tokens = usage.input_tokens
    ; output_tokens = usage.output_tokens
    ; cache_creation_input_tokens = Some usage.cache_creation_input_tokens
    ; cache_read_input_tokens = Some usage.cache_read_input_tokens
    ; cost_usd = usage.cost_usd
    }
  in
  let reactive_success
        ?(prior = meta)
        ?(usage = Masc.Inference_utils.zero_usage)
        ?(usage_scope = Runtime_usage_scope.Per_request)
        ?usage_basis
        ~last_outcome
        ~last_reason
        ()
    =
    let proactive_rt =
      { prior.runtime.proactive_rt with last_outcome; last_reason }
    in
    let prior = { prior with runtime = { prior.runtime with proactive_rt } } in
    let reactive_event : Masc.Keeper_world_observation.pending_board_event =
      { event_kind =
          Masc.Keeper_world_observation.(Board_post_created Addressed)
      ; post_id = "reactive-success"
      ; author = "peer"
      ; title = Some "Reactive wake"
      ; preview = Some "Continue ordinary work."
      ; hearth = None
      ; post_kind = Masc.Board.Human_post
      ; updated_at = 0.0
      ; explicit_mention = false
      ; matched_targets = []
      }
    in
    let observation : Masc.Keeper_world_observation.world_observation =
      { pending_messages = []
      ; pending_board_events = [ reactive_event ]
      ; idle_seconds = 0
      ; active_goals = Ok []
      ; unclaimed_task_count = 0
      ; claimable_tasks = []
      ; scheduled_automation =
          Masc.Keeper_world_observation.empty_scheduled_automation_observation
      ; approval_authority =
          { revision = 1
          ; state = Masc.Keeper_world_observation.Approval_authority_complete
          ; pending = []
          }
      ; backlog_revision = Some 1
      ; running_keeper_fiber_count = 0
      ; connected_surfaces = []
      ; connected_surface_failures = []
      ; own_recent_board_posts = []
      ; fleet_messages = []
      ; own_recent_actions = Ok []
      }
    in
    let result = run_result ~usage ~usage_scope () in
    let basis =
      Option.value
        ~default:
          (match usage_scope with
           | Runtime_usage_scope.Per_request -> Masc.Keeper_usage_resolution.Per_request
           | Runtime_usage_scope.Turn_total -> Masc.Keeper_usage_resolution.Turn_total
           | Runtime_usage_scope.Conversation_cumulative
           | Runtime_usage_scope.Usage_scope_unavailable ->
             Masc.Keeper_usage_resolution.Unavailable)
        usage_basis
    in
    let usage_resolution, usage_cursor =
      Masc.Keeper_usage_resolution.resolve_in
        ~cursor:prior.runtime.usage_cursor
        ~basis
        ~observation:(Some (reported_sample usage))
        ~observed_at:42.0
    in
    let updated = Masc.Keeper_unified_metrics.update_metrics_from_result
      prior
      ~latency_ms:1
      ~observation
      ~usage_resolution
      ~usage_cursor
      ~is_autonomous_turn:false
      result
    in
    (* This fixture represents one actual provider reading. Cost is committed
       from the same real-reading capture path as terminal success/failure,
       separately from the synthetic-capable token metric updater. *)
    let reading : Masc.Keeper_turn_spend.reading =
      {reading_index=0; response_id="metric-fixture"; ordinal=1; model="fixture";
       basis; task=Recorded_task None; observation=Some (reported_sample usage);
       count_after=Masc.Keeper_turn_spend.Count_continues} in
    let attempt : Masc.Keeper_turn_spend.attempt =
      {routing_run_id="metric-fixture";runtime_id="fixture";lane_attempt_index=0;readings=[reading]} in
    let resolved : Masc.Keeper_turn_spend.resolved =
      {routing_run_id=attempt.routing_run_id;runtime_id=attempt.runtime_id;
       lane_attempt_index=0;reading;resolution=usage_resolution} in
    let cost = Result.get_ok (Masc.Keeper_turn_spend.cost_coverage ~resolved:[resolved] [attempt]) in
    let total_cost_usd = Result.get_ok (Keeper_cost_coverage.add prior.runtime.usage.total_cost_usd cost) in
    KMC.map_usage (fun usage -> {usage with total_cost_usd}) updated
  in
  let updated =
    reactive_success
      ~last_outcome:KMC.Proactive_error
      ~last_reason:"provider failure detail without a classifier prefix"
      ()
  in
  check
    "reactive success clears typed proactive error"
    (String.equal
       updated.runtime.proactive_rt.last_reason
       "unified:reactive_success");
  (* A board-reactive turn with a visible reply is a turn, not a scheduled
     autonomous cycle: the turn clock moves, the cycle clock and count stay. *)
  let cycle_ts = 5.0 in
  let prior_with_cycle =
    { meta with
      runtime =
        { meta.runtime with
          proactive_rt = { meta.runtime.proactive_rt with last_ts = cycle_ts }
        ; usage = { meta.runtime.usage with last_turn_ts = cycle_ts }
        }
    }
  in
  let reacted =
    reactive_success
      ~prior:prior_with_cycle
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"before the reactive turn"
      ()
  in
  check
    "a reactive turn leaves the scheduled cycle time"
    (Float.equal reacted.runtime.proactive_rt.last_ts cycle_ts);
  check
    "a reactive turn leaves the scheduled cycle count"
    (reacted.runtime.proactive_rt.count_total
     = prior_with_cycle.runtime.proactive_rt.count_total);
  check
    "a reactive turn moves the turn time"
    (reacted.runtime.usage.last_turn_ts > cycle_ts);
  (* Idle counts from the last turn of any channel, so a keeper that only
     answers wakes is not reported idle since its last scheduled cycle. *)
  let wall_now = Unix.gettimeofday () in
  let answering_meta =
    { meta with
      created_at = "2020-01-01T00:00:00Z"
    ; runtime =
        { meta.runtime with
          proactive_rt =
            { meta.runtime.proactive_rt with last_ts = wall_now -. 10_000.0 }
        ; usage = { meta.runtime.usage with last_turn_ts = wall_now -. 10.0 }
        }
    }
  in
  check
    "idle counts from the last turn"
    (Masc.Keeper_world_observation_inputs.compute_idle_seconds ~meta:answering_meta
     < 1_000);
  let error_like_reason = "unified:error:display text is not state" in
  let updated =
    reactive_success
      ~last_outcome:KMC.Proactive_text_response
      ~last_reason:error_like_reason
      ()
  in
  check
    "reactive success ignores error-like reason text"
    (String.equal updated.runtime.proactive_rt.last_reason error_like_reason);
  let prior_usage =
    { meta.runtime.usage with
      total_input_tokens = 100
    ; total_output_tokens = 20
    ; total_tokens = 120
    ; total_cost_usd = Result.get_ok (Keeper_cost_coverage.unobserved_history ~known_cost_usd:1.5)
    }
  in
  let prior = { meta with runtime = { meta.runtime with usage = prior_usage } } in
  let cumulative_usage =
    { Masc.Inference_utils.zero_usage with
      input_tokens = 9_000
    ; output_tokens = 900
    ; cost_usd = Some 12.0
    }
  in
  let cumulative =
    reactive_success
      ~prior
      ~usage:cumulative_usage
      ~usage_scope:Runtime_usage_scope.Conversation_cumulative
      ~usage_basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Fresh
           })
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"cumulative usage"
      ()
  in
  check
    "fresh conversation cumulative input is the first exact delta"
    (cumulative.runtime.usage.total_input_tokens = 9_100);
  check
    "fresh conversation cumulative output is the first exact delta"
    (cumulative.runtime.usage.total_output_tokens = 920);
  check
    "fresh conversation cumulative cost is the first exact delta"
    (Float.equal cumulative.runtime.usage.total_cost_usd.known_cost_usd 13.5);
  check
    "conversation cumulative raw observation remains visible"
    (cumulative.runtime.usage.last_input_tokens = 9_000
     && cumulative.runtime.usage.last_output_tokens = 900);
  let resumed_usage =
    { cumulative_usage with
      input_tokens = 9_500
    ; output_tokens = 940
    ; cost_usd = Some 12.4
    }
  in
  let resumed =
    reactive_success
      ~prior:cumulative
      ~usage:resumed_usage
      ~usage_scope:Runtime_usage_scope.Conversation_cumulative
      ~usage_basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"resumed cumulative usage"
      ()
  in
  check
    "resumed cumulative input adds only the exact delta"
    (resumed.runtime.usage.total_input_tokens = 9_600);
  check
    "resumed cumulative output adds only the exact delta"
    (resumed.runtime.usage.total_output_tokens = 960);
  check
    "resumed cumulative cost adds only the exact delta"
    (Float.abs (resumed.runtime.usage.total_cost_usd.known_cost_usd -. 13.9) < 0.000_001);
  let resumed_without_baseline, established_cursor =
    Masc.Keeper_usage_resolution.resolve
      ~cursor:None
      ~basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-after-restart"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~observation:(Some (reported_sample cumulative_usage))
      ~observed_at:43.0
  in
  check
    "resumed cumulative without a durable baseline stays unavailable"
    (resumed_without_baseline.status = Masc.Keeper_usage_resolution.Baseline_missing
     && Option.is_none resumed_without_baseline.delta
     && Option.is_some established_cursor);
  let regressed_usage = { cumulative_usage with input_tokens = 8_999 } in
  let regressed, retained_cursor =
    Masc.Keeper_usage_resolution.resolve_in
      ~cursor:cumulative.runtime.usage_cursor
      ~basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~observation:(Some (reported_sample regressed_usage))
      ~observed_at:44.0
  in
  check
    "same-conversation counter regression is not guessed to be a reset"
    (regressed.status = Masc.Keeper_usage_resolution.Counter_regressed
     && Option.is_none regressed.delta);
  check
    "a counter regression re-baselines the cursor on the observed value"
    (Masc.Keeper_usage_resolution.find_cursor retained_cursor
       ~runtime_id:"antigravity" ~conversation_id:"conversation-1"
     = Some
         { Masc.Keeper_usage_resolution.runtime_id = "antigravity"
         ; conversation_id = "conversation-1"
         ; cumulative = reported_sample regressed_usage
         });
  (* #32463: after a regression the counter climbs again from the lower
     value. The next round stays below the old peak (9_000), so against a
     cursor kept on that peak it was Counter_regressed again and the totals
     stayed stopped until the counter passed 9_000. Only the regressed turn
     may be lost. *)
  let dropped_usage =
    { cumulative_usage with input_tokens = 4_000; output_tokens = 400 }
  in
  let dropped =
    reactive_success
      ~prior:cumulative
      ~usage:dropped_usage
      ~usage_scope:Runtime_usage_scope.Conversation_cumulative
      ~usage_basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"regressed cumulative usage"
      ()
  in
  check
    "the regressed turn adds nothing to the totals"
    (dropped.runtime.usage.total_input_tokens = 9_100
     && dropped.runtime.usage.total_output_tokens = 920
     && Float.equal dropped.runtime.usage.total_cost_usd.known_cost_usd 13.5);
  check
    "the regressed turn is recorded as a counter regression"
    (match dropped.runtime.last_usage_resolution with
     | Some resolution ->
       resolution.status = Masc.Keeper_usage_resolution.Counter_regressed
       && Option.is_none resolution.delta
     | None -> false);
  let climbing_usage =
    { cumulative_usage with
      input_tokens = 4_500
    ; output_tokens = 450
    ; cost_usd = Some 12.3
    }
  in
  let stalled, _ =
    Masc.Keeper_usage_resolution.resolve_in
      ~cursor:cumulative.runtime.usage_cursor
      ~basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~observation:(Some (reported_sample climbing_usage))
      ~observed_at:44.25
  in
  check
    "against the old peak the next round is the stall #32463 reports"
    (stalled.status = Masc.Keeper_usage_resolution.Counter_regressed
     && Option.is_none stalled.delta);
  let climbing =
    reactive_success
      ~prior:dropped
      ~usage:climbing_usage
      ~usage_scope:Runtime_usage_scope.Conversation_cumulative
      ~usage_basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"cumulative usage after a regression"
      ()
  in
  check
    "the round after a regression adds only its exact delta"
    (climbing.runtime.usage.total_input_tokens = 9_600
     && climbing.runtime.usage.total_output_tokens = 970
     && Float.abs (climbing.runtime.usage.total_cost_usd.known_cost_usd -. 13.8) < 0.000_001);
  check
    "the round after a regression is exact again"
    (match climbing.runtime.last_usage_resolution with
     | Some resolution ->
       resolution.status = Masc.Keeper_usage_resolution.Exact
       && Option.is_some resolution.delta
     | None -> false);
  (* The trade the re-baseline makes, pinned so it reads as a choice and not
     a bug: if the lower value had been a transient frame, the next turn
     that climbs past the old peak is charged from the lower cursor. Here
     4_500 -> 9_500 adds +5_000, once, where keeping the old peak would have
     counted nothing until 9_000 was passed. *)
  let past_peak_usage =
    { climbing_usage with input_tokens = 9_500; output_tokens = 950 }
  in
  let past_peak =
    reactive_success
      ~prior:climbing
      ~usage:past_peak_usage
      ~usage_scope:Runtime_usage_scope.Conversation_cumulative
      ~usage_basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"cumulative usage past the old peak"
      ()
  in
  check
    "climbing past the old peak is charged from the re-baselined cursor"
    (past_peak.runtime.usage.total_input_tokens = 14_600
     && past_peak.runtime.usage.total_output_tokens = 1_470);
  let cost_regressed_usage = { resumed_usage with cost_usd = Some 11.0 } in
  let cost_regressed, _ =
    Masc.Keeper_usage_resolution.resolve_in
      ~cursor:cumulative.runtime.usage_cursor
      ~basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity"
           ; conversation_id = "conversation-1"
           ; position = Masc.Keeper_usage_resolution.Resumed
           })
      ~observation:(Some (reported_sample cost_regressed_usage))
      ~observed_at:44.5
  in
  check
    "cost counter regression cannot be labeled exact"
    (cost_regressed.status = Masc.Keeper_usage_resolution.Counter_regressed
     && Option.is_none cost_regressed.delta);
  let switched, switched_cursor =
    Masc.Keeper_usage_resolution.resolve_in
      ~cursor:cumulative.runtime.usage_cursor
      ~basis:
        (Masc.Keeper_usage_resolution.Conversation_counter
           { runtime_id = "antigravity-next"
           ; conversation_id = "conversation-2"
           ; position = Masc.Keeper_usage_resolution.Fresh
           })
      ~observation:(Some (reported_sample cumulative_usage))
      ~observed_at:45.0
  in
  check
    "runtime and conversation switch with Fresh leaves the earlier cursor"
    ( switched.delta = Some (reported_sample cumulative_usage)
      && Option.is_some
           (Masc.Keeper_usage_resolution.find_cursor switched_cursor
              ~runtime_id:"antigravity-next" ~conversation_id:"conversation-2")
      && Option.is_some
           (Masc.Keeper_usage_resolution.find_cursor switched_cursor
              ~runtime_id:"antigravity" ~conversation_id:"conversation-1") );
  let per_request_usage =
    { Masc.Inference_utils.zero_usage with
      input_tokens = 40
    ; output_tokens = 2
    ; cost_usd = Some 0.25
    }
  in
  let per_request =
    reactive_success
      ~prior
      ~usage:per_request_usage
      ~usage_scope:Runtime_usage_scope.Per_request
      ~last_outcome:KMC.Proactive_unknown
      ~last_reason:"per-request usage"
      ()
  in
  check
    "per-request input remains additive"
    (per_request.runtime.usage.total_input_tokens = 140);
  check
    "per-request output remains additive"
    (per_request.runtime.usage.total_output_tokens = 22);
  check
    "per-request cost remains additive"
    (Float.equal per_request.runtime.usage.total_cost_usd.known_cost_usd 1.75);
  let stale_provider_failure =
    Masc.Keeper_registry.Provider_runtime_error
      { code = "api_error_invalid_request"
      ; detail = "stale quota from a previous runtime"
      ; runtime_id = Some "kimi_code.kimi-for-coding"
      ; agent_core_timeout = None
      ; fenced_empty_turn_runtime = None
      ; reason = None
      }
  in
  let registered_entry () =
    match Masc.Keeper_registry.get ~base_path:config.base_path keeper_name with
    | Some entry -> entry
    | None -> failwith ("missing registered keeper " ^ keeper_name)
  in
  let latch_stale_provider_failure () =
    Masc.Keeper_registry.increment_turn_failures
      ~base_path:config.base_path
      keeper_name;
    Masc.Keeper_registry.set_failure_reason
      ~base_path:config.base_path
      keeper_name
      (Some stale_provider_failure)
  in
  Masc.Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
       ignore
         (Masc.Keeper_registry.For_testing.register
            ~base_path:config.base_path
            keeper_name
            meta);
       latch_stale_provider_failure ();
       check "heartbeat failure recorded before the turn succeeds"
         (Masc.Keeper_registry.record_heartbeat_failure_exact
            (registered_entry ()) ~consecutive:2);
       UTS.reset_turn_failures_for_stop_reason ~config ~updated_meta:meta (run_result ());
       let entry_after_success = registered_entry () in
       check
         "successful terminal turn clears stale provider failure reason"
         (entry_after_success.last_failure_reason = None);
       check
         "successful terminal turn clears the turn failure streak"
         (entry_after_success.turn_failure_streak = None);
       check
         "successful terminal turn leaves the heartbeat failure in place"
         (match entry_after_success.heartbeat_failure with
          | Some { consecutive = 2; _ } -> true
          | Some _ | None -> false);
       check "recovered presence clears the heartbeat failure"
         (Masc.Keeper_registry.clear_heartbeat_failure_exact entry_after_success);
       Masc.Keeper_heartbeat_loop.refresh_failure_reason_after_turn
         ~registry_entry:(registered_entry ())
         ~turn_fail_count:
           (Masc.Keeper_registry.get_turn_failures
              ~base_path:config.base_path keeper_name);
       check "post-turn heartbeat refresh leaves no failure reason"
         ((registered_entry ()).last_failure_reason = None);
       let public =
         Masc.Keeper_status_bridge.runtime_blocker_fields_json config meta
       in
       check "no public blocker after the turn completes"
         (List.assoc_opt "runtime_blocker_class" public = Some `Null
          && List.assoc_opt "runtime_blocker_summary" public = Some `Null))
;;

let () =
  check
    "checkpoint failure blocks product success"
    (KTP.failure_blocks_product_success KTP.Checkpoint_store);
  check
    "receipt failure blocks product success"
    (KTP.failure_blocks_product_success KTP.Execution_receipt);
  check
    "Owner meta failure blocks product success"
    (KTP.failure_blocks_product_success KTP.Owner_meta);
  check
    "metrics failure cannot rewrite product success"
    (not (KTP.failure_blocks_product_success KTP.Metrics_snapshot));
  let observed = ref 0 in
  KTP.run_best_effort
    ~terminal_effect:KTP.Activity_graph
    ~on_error:(fun _ -> incr observed)
    (fun () -> failwith "injected activity projection failure");
  check "best-effort failure is observed once" (!observed = 1);
  let critical_rejected =
    try
      KTP.run_best_effort
        ~terminal_effect:KTP.Checkpoint_store
        ~on_error:(fun _ -> ())
        (fun () -> ());
      false
    with
    | Invalid_argument _ -> true
  in
  check "critical effect cannot enter best-effort wrapper" critical_rejected
;;

let () =
  check
    "observability artifacts all have a producer, an authority source and a consumer"
    (KOAR.validate () = []);
  check
    "observability artifacts never claim command authority"
    (match KOAR.to_yojson () with
     | `Assoc fields -> List.assoc_opt "command_authority" fields = Some (`Bool false)
     | _ -> false)
;;

let () =
  let member name = function
    | `Assoc fields -> Option.value ~default:`Null (List.assoc_opt name fields)
    | _ -> `Null
  in
  let string_member name json =
    match member name json with
    | `String value -> value
    | _ -> ""
  in
  (* Counts only, matching the durable summary: it states no status and no
     operator_action_required, so the surface below is the only place either is
     decided. *)
  let queue ~count ~oldest_age =
    `Assoc
      [ "counts_complete", `Bool true
      ; "read_error_count", `Int 0
      ; "transition_outbox_count", `Int 0
      ; "runnable_backlog_count", `Int count
      ; "runnable_oldest_source_age_seconds", oldest_age
      ; "recoverable_backlog_count", `Int 0
      ; "retained_disabled_backlog_count", `Int 0
      ; "paused_dead_backlog_count", `Int 0
      ; "shutdown_fenced_backlog_count", `Int 0
      ]
  in
  let old_source =
    Health_fleet.keeper_event_queue_health_dimensions
      ~source_unavailable:false
      (queue ~count:2 ~oldest_age:(`Float 6000.0))
  in
  check
    "old source with healthy storage is backlogged, not a measured stall"
    (String.equal (string_member "status" (member "storage_integrity" old_source)) "ok"
     && String.equal (string_member "state" (member "work_liveness" old_source)) "backlogged");
  check "old source retains warning and exact pending count"
    (String.equal (string_member "status" old_source) "warning"
     && member "runnable_backlog_count" (member "work_liveness" old_source) = `Int 2);
  let residence = member "queue_residence" (member "work_liveness" old_source) in
  check "source age is not silently used as queue residence"
    (member "oldest_age_seconds" residence = `Null
     && string_member "status" residence = "unknown"
     && string_member "reason" residence = "first_admission_not_recorded"
     && member "runnable_oldest_source_age_seconds" (member "work_liveness" old_source) = `Float 6000.0);
  check "old source alone does not demand operator intervention"
    (member "operator_action_required" old_source = `Bool false);
  check "runnable backlog is never backlog-clean"
    (member "backlog_clean" old_source = `Bool false);
  let measured_residence = Keeper_event_queue_persistence.(queue_residence_to_yojson
    (Observed { oldest_admitted_at = 100.0; oldest_age_seconds = 3.0 })) in
  let recorded_source = match queue ~count:2 ~oldest_age:(`Float 6000.0) with
    | `Assoc fields -> `Assoc (("queue_residence", measured_residence) :: fields)
    | _ -> Alcotest.fail "expected queue projection" in
  let recorded_health = Health_fleet.keeper_event_queue_health_dimensions
    ~source_unavailable:false recorded_source in
  check "health carries actual queue admission evidence"
    (member "queue_residence" recorded_health = measured_residence
     && member "queue_residence" (member "work_liveness" recorded_health) = measured_residence);
  check "measured duration does not change queue lifecycle or verdict"
    (member "status" recorded_health = member "status" old_source
     && member "state" (member "work_liveness" recorded_health) = `String "backlogged"
     && member "operator_action_required" recorded_health = `Bool false);
  let fresh_backlog =
    Health_fleet.keeper_event_queue_health_dimensions
      ~source_unavailable:false
      (queue ~count:1 ~oldest_age:(`Float 5.0))
  in
  check
    "fresh runnable backlog is explicit warning, not ok"
    (String.equal (string_member "status" fresh_backlog) "warning");
  let recoverable =
    match queue ~count:0 ~oldest_age:`Null with
    | `Assoc fields ->
      `Assoc
        (("recoverable_backlog_count", `Int 2)
         :: List.remove_assoc "recoverable_backlog_count" fields)
    | _ -> assert false
  in
  let recoverable =
    Health_fleet.keeper_event_queue_health_dimensions
      ~source_unavailable:false
      recoverable
  in
  check
    "non-runnable actionable backlog carries an explicit reason"
    (match member "status_reasons" recoverable with
     (* The fixture above sets recoverable_backlog_count to 2, and the reason
        now carries it so an operator can tell two from two hundred. *)
     | `List reasons -> List.mem (`String "recoverable_backlog=2") reasons
     | _ -> false);
  check
    "non-runnable actionable backlog is never backlog-clean"
    (member "backlog_clean" recoverable = `Bool false);
  check
    "non-runnable actionable backlog reports blocked work"
    (String.equal
       (string_member "state" (member "work_liveness" recoverable))
       "blocked"
     && member "operator_action_required" (member "work_liveness" recoverable)
        = `Bool true);
  let projection_pending =
    match queue ~count:0 ~oldest_age:`Null with
    | `Assoc fields ->
      `Assoc
        (("transition_outbox_count", `Int 1)
         :: List.remove_assoc "transition_outbox_count" fields)
    | _ -> assert false
  in
  let projection_pending =
    Health_fleet.keeper_event_queue_health_dimensions
      ~source_unavailable:false
      projection_pending
  in
  check
    "pending transition projection is never backlog-clean"
    (member "backlog_clean" projection_pending = `Bool false);
  let immediate_backlog =
    Health_fleet.keeper_event_queue_health_dimensions
      ~source_unavailable:false
      (queue ~count:1 ~oldest_age:(`Float 0.0))
  in
  check
    "new source is still pending work"
    (String.equal (string_member "status" immediate_backlog) "warning");
  check
    "new source does not demand operator action solely by age"
    (member "operator_action_required" immediate_backlog = `Bool false);
  let unavailable =
    Health_fleet.keeper_event_queue_health_dimensions
      ~source_unavailable:true
      (`Assoc
         [ "counts_complete", `Bool false
         ; "runnable_backlog_count", `Int 0
         ])
  in
  check
    "unavailable queue never claims backlog clean"
    (member "backlog_clean" unavailable = `Bool false);
  check "unavailable queue explains unknown residence"
    (string_member "reason" (member "queue_residence" unavailable) = "queue_observation_incomplete")
;;

(* The shape reported on 2026-08-29: a turn routed to two lane candidates, the
   first failed, the second completed, and the receipt read attempt_count=1
   beside fallback_applied=true. Every one of the 208 failover receipts on disk
   said 1. The two counts answer different questions and both have to survive
   the projection. *)
let () =
  check "preparation failed before the first routing"
    (Agent_run_receipt.lane_attempt_facts ~turn_succeeded:false
       ~last_attempt_index:None = (0, false));
  check "one attempted candidate can fail without a provider observation"
    (Agent_run_receipt.lane_attempt_facts ~turn_succeeded:false
       ~last_attempt_index:(Some 0) = (1, false));
  let failed_count, failed_fallback =
    Agent_run_receipt.lane_attempt_facts
      ~turn_succeeded:false
      ~last_attempt_index:(Some 1)
  in
  check
    "a failed two-candidate lane retains both attempts"
    (failed_count = 2);
  check
    "a failed second candidate is not a successful fallback"
    (not failed_fallback);
  let failed_third_count, failed_third_fallback =
    Agent_run_receipt.lane_attempt_facts
      ~turn_succeeded:false
      ~last_attempt_index:(Some 2)
  in
  check
    "a failed three-candidate lane retains all routed attempts"
    (failed_third_count = 3);
  check
    "a failed third candidate is not a successful fallback"
    (not failed_third_fallback);
  let successful_count, successful_fallback =
    Agent_run_receipt.lane_attempt_facts
      ~turn_succeeded:true
      ~last_attempt_index:(Some 1)
  in
  check
    "a successful two-candidate lane retains both attempts"
    (successful_count = 2);
  check
    "a successful second candidate remains a fallback"
    successful_fallback;
  let failed_over =
    { base_receipt with
      runtime_attempt_count = 1
    ; runtime_lane_attempt_count = 2
    ; runtime_fallback_applied = true
    }
  in
  let runtime = Yojson.Safe.Util.member "runtime" (R.to_json failed_over) in
  check
    "a failover receipt reports the candidates the lane routed to"
    (Json_util.get_int runtime "lane_attempt_count" = Some 2);
  check
    "and still reports the winning runtime's own calls"
    (Json_util.get_int runtime "attempt_count" = Some 1);
  check
    "fallback stays visible beside them"
    (Yojson.Safe.Util.member "fallback_applied" runtime = `Bool true);
  let single =
    { base_receipt with
      runtime_attempt_count = 1
    ; runtime_lane_attempt_count = 1
    ; runtime_fallback_applied = false
    }
  in
  let single_runtime = Yojson.Safe.Util.member "runtime" (R.to_json single) in
  check
    "a turn that never failed over reports one candidate, not zero"
    (Json_util.get_int single_runtime "lane_attempt_count" = Some 1)
;;

(* The shape the old bool and single runtime string could not carry: a turn
   that took up one lane and deferred another. The two used to share the
   runtime and reason slots, with the new deferral winning, so this receipt
   read "retry applied" beside the runtime nothing had run on yet (#37108).
   Each lane now travels with the reason it was deferred for. *)
let () =
  let both =
    { base_receipt with
      degraded_retry_applied = Some applied_lane
    ; degraded_retry_deferred = Some deferred_lane
    }
  in
  let runtime = Yojson.Safe.Util.member "runtime" (R.to_json both) in
  let lane key field =
    Json_util.get_string (Yojson.Safe.Util.member key runtime) field
  in
  check
    "the lane the turn took up names its own runtime"
    (lane "degraded_retry_applied" "runtime" = Some "runtime-2");
  check
    "and its own reason, not the other lane's"
    (lane "degraded_retry_applied" "reason" = Some "rate_limit");
  check
    "the lane the turn leaves behind names the other runtime"
    (lane "degraded_retry_deferred" "runtime" = Some "runtime-3");
  check
    "with the reason that deferred it"
    (lane "degraded_retry_deferred" "reason" = Some "deferred_runtime_lane");
  let neither = R.to_json base_receipt |> Yojson.Safe.Util.member "runtime" in
  check
    "a turn with no degraded retry says so with null, not an empty lane"
    (Yojson.Safe.Util.member "degraded_retry_applied" neither = `Null
     && Yojson.Safe.Util.member "degraded_retry_deferred" neither = `Null)
;;

(* The compact projection the dashboard composite reads. The receipt store has
   no version partition and [latest_json] hands back the newest row whatever
   its shape, so a keeper that has not taken a turn since the deploy is read
   here in its older shape: one bool under [degraded_retry_applied], and no
   [degraded_retry_deferred] at all. [json_member] answers `Null for a key that
   is not there, so reading the two fields on their own would mark the first
   unreadable and report the second as "this turn deferred no lane" -- a claim
   the old row cannot support. One shape verdict covers both fields. *)
let () =
  let compact runtime =
    Server_dashboard_compact_receipt_json.compact_receipt_runtime_json
      (`Assoc [ "runtime", runtime ])
  in
  let field json key name = Json_util.get_string (Yojson.Safe.Util.member key json) name in
  let unreadable json key =
    Yojson.Safe.Util.member "unreadable" (Yojson.Safe.Util.member key json)
  in
  let older_shape =
    compact
      (`Assoc
         [ "name", `String "runtime-1"
         ; "degraded_retry_applied", `Bool true
         ; "degraded_retry_runtime", `String "runtime-2"
         ; "fallback_reason", `String "rate_limit"
         ])
  in
  check
    "a row older than the split says its applied lane is unreadable"
    (unreadable older_shape "degraded_retry_applied" = `Bool true);
  check
    "and says the same of the field that did not exist yet"
    (unreadable older_shape "degraded_retry_deferred" = `Bool true);
  check
    "so the missing sibling never reads as an absent lane"
    (Yojson.Safe.Util.member "degraded_retry_deferred" older_shape <> `Null);
  let split_shape =
    compact
      (`Assoc
         [ "name", `String "runtime-1"
         ; ( "degraded_retry_applied"
           , `Assoc [ "runtime", `String "runtime-2"; "reason", `String "rate_limit" ] )
         ; "degraded_retry_deferred", `Null
         ])
  in
  check
    "a row of this generation reads the lane it took up"
    (field split_shape "degraded_retry_applied" "runtime" = Some "runtime-2"
     && field split_shape "degraded_retry_applied" "reason" = Some "rate_limit");
  check
    "and an absent lane on such a row stays absent"
    (Yojson.Safe.Util.member "degraded_retry_deferred" split_shape = `Null)
;;


(* The error preview keeps 900 bytes. After one ASCII byte, 900 bytes of
   Hangul end on the second byte of a syllable, and the preview reached the
   dashboard ending in U+FFFD. The cut now ends between characters, and
   [message_truncated] still says that the rest was left out. *)
let () =
  let message =
    "x" ^ String.concat "" (List.init 400 (fun _ -> "\xea\xb0\x80"))
  in
  let compact =
    Server_dashboard_compact_receipt_json.compact_receipt_error_json
      (`Assoc
         [ ( "error"
           , `Assoc [ "kind", `String "runtime"; "message", `String message ] )
         ])
  in
  let preview =
    match Yojson.Safe.Util.member "message_preview" compact with
    | `String preview -> preview
    | _ -> ""
  in
  check
    "a Hangul error preview decodes as UTF-8"
    (String_util.is_valid_utf8 preview);
  check
    "the preview keeps whole characters up to the budget and marks the cut"
    (String.equal preview (String.sub message 0 898 ^ "..."));
  check
    "and says the message was truncated"
    (Yojson.Safe.Util.member "message_truncated" compact = `Bool true)
;;

(* The closing tool's own failure ends the turn with the call's parameters
   after the kind, and still takes the effect-review disposition (#29929). *)
let () =
  let wire =
    Keeper_internal_error.terminal_effect_failed_kind
    ^ ":tool_use_id=call_a633eabea3a8,effect_disposition=effect_outcome_unknown"
  in
  check
    "the closing tool's failure is spelled with its call and effect"
    (String.equal (Tr.code_of_core_error terminal_effect_tool_failure) wire);
  check_class wire "terminal effect failed";
  check_class Keeper_internal_error.terminal_effect_failed_kind "terminal effect failed";
  let disposition =
    R.operator_disposition
      { base_receipt with
        terminal_reason = Tr.Failed terminal_effect_tool_failure
      ; error_kind = Some (R.error_kind_of_string "internal")
      ; outcome = `Error
      ; runtime_outcome = R.Runtime_failed
      }
  in
  check
    "a receipt for that failure asks for an effect review"
    (disposition = (R.Disp_effect_review_required, R.Reason_terminal_effect_failed));
  check
    "a receipt for that failure emits an operator broadcast"
    (R.needs_operator_broadcast (fst disposition))
;;

(* These are the wire objects written by the retired composition producers. *)
let recorded_composition_details =
  List.map Yojson.Safe.from_string
    [ {|{"kind":"composition_failed","composition_tool":"compose","cause":{"kind":"run_journal_rejected","detail":"journal closed"},"payload":{"rows":[1,null]}}|}
    ; {|{"kind":"composition_result_manifest_unpersisted","composition_tool":"compose","detail":"manifest missing"}|}
    ; {|{"kind":"composition_evidence_unpublished","composition_tool":"compose","detail":"publication declined"}|}
    ; {|{"kind":"terminal_composition_receipt_missing","composition_tool":"compose"}|}
    ]
;;

let () =
  let module Evidence = Keeper_runtime_walk_evidence in
  let module Lane = Masc.Keeper_deferred_runtime_lane_store in
  with_temp_dir "keeper-recorded-composition" @@ fun base_path ->
  let keeper_name = "recorded-composition" in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
  let store = Masc.Keeper_types_support.keeper_execution_receipt_store config keeper_name in
  let replace key value = function
    | `Assoc fields when List.mem_assoc key fields ->
      `Assoc (List.map (fun (name, old) -> name, if String.equal name key then value else old) fields)
    | _ -> failwith ("missing fixture field " ^ key)
  in
  let internal detail =
    `Assoc
      [ "kind", `String "terminal_effect_failed"
      ; "failure_class", `String (Tool_result.tool_failure_class_to_string Runtime_failure)
      ; "effect_disposition", `String (Tool_result.failure_effect_disposition_to_string Effect_outcome_unknown)
      ; "detail", detail
      ]
  in
  let request_failure detail =
    `Assoc ["cause", `Assoc ["kind", `String "masc"; "error", internal detail]]
  in
  let sibling = Evidence.observe_failure ~runtime_id:"first.runtime" ~attempt:0
      ~dispatch:Runtime_attempt_dispatch.Dispatched
      (Agent_core.Error.Api (Agent_core.Retry.RateLimited {message="quota"; retry_after=None})) in
  let write_receipt detail =
    let prior_json = Evidence.to_yojson {failures=[sibling]; terminal=Terminal_not_observed} in
    let sibling_row = Yojson.Safe.Util.(prior_json |> member "failures" |> index 0) in
    let failed_row = sibling_row
      |> replace "runtime_id" (`String "second.runtime") |> replace "attempt" (`Int 1)
      |> replace "api_candidate_fault" `Null |> replace "failure" (request_failure detail) in
    let terminal = `Assoc ["kind", `String "candidate"; "runtime_id", `String "second.runtime";
                           "attempt", `Int 1; "failure", request_failure detail;
                           "held", `List []] in
    let evidence = `Assoc ["failures", `List [sibling_row; failed_row]; "terminal", terminal] in
    let receipt = R.to_json {base_receipt with keeper_name} in
    let runtime = Yojson.Safe.Util.member "runtime" receipt |> replace "lane_evidence" evidence in
    Dated_jsonl.append store (replace "runtime" runtime receipt);
    match R.latest_json config keeper_name with
    | Some row -> R.runtime_lane_observation_of_receipt_json row
    | None -> failwith "recorded composition receipt is missing"
  in
  let lane_path = Lane.path_for ~keepers_dir:base_path ~keeper_name in
  Unix.mkdir (Filename.dirname lane_path) 0o700;
  let load_lane detail =
    Yojson.Safe.to_file lane_path
      (`Assoc ["schema", `String "keeper.deferred_runtime_lane.v1";
               "assignment_id", `String "assignment"; "failed_runtime_id", `String "second.runtime";
               "next_runtime_id", `String "third.runtime"; "later_runtime_ids", `List [`String "last.runtime"];
               "failure", `Assoc ["kind", `String "masc_internal"; "value", internal detail]]);
    Lane.load ~keepers_dir:base_path ~keeper_name
  in
  List.iter (fun detail ->
    let kind = Yojson.Safe.Util.(detail |> member "kind" |> to_string) in
    (match write_receipt detail with
     | R.Runtime_lane_observed
         {turn; evidence = {failures = [first; second]; terminal = Candidate_terminal terminal}} ->
       check ("receipt preserves the source turn and unaffected sibling for " ^ kind)
         (turn.receipt_trace_id = base_receipt.trace_id && first = sibling);
       check ("receipt preserves the recorded failure and terminal candidate for " ^ kind)
         (second.runtime_id = "second.runtime" && second.attempt = 1
          && terminal.runtime_id = second.runtime_id && terminal.attempt = second.attempt
          && Keeper_request_failure.to_yojson second.failure = request_failure detail
          && terminal.failure = second.failure)
     | R.Runtime_lane_observed
         {evidence = {terminal = (Candidate_terminal _ | Terminal_not_observed); _}; _}
     | R.Runtime_lane_not_observed _
     | R.Runtime_lane_unreadable _ ->
       check ("receipt decodes the complete walk containing " ^ kind) false);
    check ("deferred runtime lane restores its failure and remaining candidates for " ^ kind)
      (match load_lane detail with
       | Ok (Some lane) ->
         lane.assignment_id = "assignment" && lane.failed_runtime_id = "second.runtime"
         && lane.next_runtime_id = "third.runtime" && lane.later_runtime_ids = ["last.runtime"]
         && Option.map KIE.masc_internal_error_to_json (KIE.classify_masc_internal_error lane.failure)
            = Some (internal detail)
       | Ok None | Error _ -> false))
    recorded_composition_details;
  List.iter (fun (label, detail) ->
    check ("receipt rejects " ^ label)
      (match write_receipt detail with
       | R.Runtime_lane_unreadable {turn = Some _; field = "runtime.lane_evidence"} -> true
       | R.Runtime_lane_observed _ | R.Runtime_lane_not_observed _ | R.Runtime_lane_unreadable _ -> false);
    check ("deferred runtime lane rejects " ^ label)
      (match load_lane detail with
       | Error (Lane.Malformed _) -> true
       | Ok _ | Error (Lane.Invalid_keeper_name _ | Lane.Io_error _) -> false))
    [ "an unknown composition kind", `Assoc ["kind", `String "composition_abandoned"]
    ; "an invalid composition cause",
      replace "cause" (`Assoc ["kind", `String "run_journal_rejected"; "detail", `Int 1])
        (List.hd recorded_composition_details)
    ]
;;

(* A terminal effect failure says what failed as a typed value,
   and its JSON is objects all the way down. Every constructor survives the
   strict codec, and the codec refuses what it does not know instead of
   filling a default. *)
let () =
  let module D = Keeper_terminal_effect_detail in
  let samples =
    [ D.Tool_failed
        { internal_tool_name = "keeper_surface_post"; message = "dashboard append failed" }
    ; D.Terminal_tool_receipt_missing { internal_tool_name = "keeper_surface_post" }
    ; D.Output_artifact_unstored { message = "artifact store unavailable" }
    ; D.Output_over_inline_budget
        { message = "inline tool output exceeds descriptor budget (9 > 8 bytes)" }
    ; D.Result_delivery_failed { model_tool_name = "keeper_surface_post"; message = "image refused" }
    ; D.Tool_result_retention_failed { model_tool_name = "keeper_surface_post"; message = "disk full" }
    ; D.Boundary_observation_failed
        { model_tool_name = "keeper_surface_post"
        ; cause =
            Keeper_request_failure_core.of_core_error
              (Agent_core.Error.Internal "repetition snapshot invalid")
        }
    ; D.Agent_core_terminal_effect { detail = "terminal tool effect failed" }
    ]
    @ List.map
        (fun json ->
           match D.of_yojson json with
           | Ok (D.Recorded_composition _ as detail) -> detail
           | Ok (D.Tool_failed _ | D.Terminal_tool_receipt_missing _
                | D.Output_artifact_unstored _ | D.Output_over_inline_budget _
                | D.Result_delivery_failed _ | D.Tool_result_retention_failed _
                | D.Boundary_observation_failed _ | D.Agent_core_terminal_effect _) ->
             failwith "composition wire decoded as an active producer"
           | Error reason -> failwith reason)
        recorded_composition_details
  in
  (* No wildcard: a new constructor is a compile error here until it has a
     sample above. *)
  let constructor = function
    | D.Tool_failed _ -> 0
    | D.Terminal_tool_receipt_missing _ -> 1
    | D.Output_artifact_unstored _ -> 2
    | D.Output_over_inline_budget _ -> 3
    | D.Result_delivery_failed _ -> 4
    | D.Boundary_observation_failed _ -> 5
    | D.Agent_core_terminal_effect _ -> 6
    | D.Tool_result_retention_failed _ -> 7
    | D.Recorded_composition _ -> 8
  in
  check
    "terminal effect detail samples cover every constructor"
    (List.sort_uniq Int.compare (List.map constructor samples)
     = List.init 9 Fun.id);
  List.iter
    (fun detail ->
       let label = D.summary detail in
       check
         ("terminal effect detail round-trips through its codec: " ^ label)
         (D.of_yojson (Yojson.Safe.from_string (Yojson.Safe.to_string (D.to_yojson detail)))
          = Ok detail);
       let internal =
         Keeper_internal_error.Terminal_effect_failed
           { failure_class = Tool_result.Runtime_failure
           ; effect_disposition = Tool_result.Effect_outcome_unknown
           ; detail
           }
       in
       let json = Keeper_internal_error.masc_internal_error_to_json internal in
       check
         ("terminal_effect_failed carries its detail as an object: " ^ label)
         (match json with
          | `Assoc fields ->
            (match List.assoc_opt "detail" fields with
             | Some (`Assoc _) -> true
             | Some _ | None -> false)
          | _ -> false);
       check
         ("terminal_effect_failed round-trips through the internal error codec: " ^ label)
         (Keeper_internal_error.parse_masc_internal_error_json json = Some internal);
       check
         ("terminal_effect_failed has a one-line operator summary: " ^ label)
         (match Keeper_internal_error.summary_of_masc_internal_error internal with
          | Some text -> not (String.contains text '\n' || String.contains text '\r')
          | None -> false))
    samples;
  check
    "a summary stays on one line when a leaf message spans lines"
    (D.summary
       (D.Tool_failed { internal_tool_name = "keeper_surface_post"; message = "first\nsecond\rthird" })
     = "keeper_surface_post failed: first second third");
  let rejects label json =
    check label (match D.of_yojson json with Error _ -> true | Ok _ -> false)
  in
  rejects
    "terminal effect detail refuses an unknown kind"
    (`Assoc [ "kind", `String "tool_exploded"; "message", `String "boom" ]);
  rejects
    "terminal effect detail refuses a missing field"
    (`Assoc [ "kind", `String "tool_failed"; "message", `String "boom" ]);
  rejects
    "terminal effect detail refuses a field it does not know"
    (`Assoc
        [ "kind", `String "output_artifact_unstored"
        ; "message", `String "boom"
        ; "severity", `String "high"
        ]);
  List.iter (fun fields -> rejects "retention failure detail has a strict schema" (`Assoc fields))
    [ ["kind", `String "tool_result_retention_failed"; "model_tool_name", `String "Execute"]
    ; ["kind", `String "tool_result_retention_failed"; "model_tool_name", `String "Execute";
       "message", `String "disk full"; "unexpected", `Bool true]
    ; ["kind", `String "tool_result_retention_failed"; "model_tool_name", `String "Execute";
       "message", `String "disk full"; "message", `String "replacement"] ];
  rejects
    "terminal effect detail refuses a value that is not an object"
    (`String "tool output artifact storage failed");
  rejects
    "terminal effect detail refuses a message that is not a string"
    (`Assoc
        [ "kind", `String "tool_failed"
        ; "internal_tool_name", `String "keeper_surface_post"
        ; "message", `Int 7
        ]);
  check
    "terminal_effect_failed with an unreadable detail does not decode"
    (Keeper_internal_error.parse_masc_internal_error_json
       (`Assoc
           [ "kind", `String "terminal_effect_failed"
           ; "failure_class", `String "runtime_failure"
           ; "effect_disposition", `String "effect_outcome_unknown"
           ; "detail", `String "tool output artifact storage failed"
           ])
     = None)
;;

(* A fenced provider attempt names what failed it as a value. The 2026-09-15
   incident nested a MASC error inside a MASC error; written as a string that
   put a JSON document inside a JSON string, and every wrap added a layer of
   backslashes. *)
let () =
  let module D = Keeper_terminal_effect_detail in
  let core_of message =
    Keeper_request_failure_core.of_core_error (Agent_core.Error.Internal message)
  in
  let incident_detail =
    D.Tool_failed
      { internal_tool_name = "masc_msx_press"
      ; message = "no MSX machine is loaded: call masc_msx_load first"
      }
  in
  let nested_masc =
    Keeper_internal_error.Terminal_effect_failed
      { failure_class = Tool_result.Runtime_failure
      ; effect_disposition = Tool_result.Effect_outcome_unknown
      ; detail = incident_detail
      }
  in
  let causes =
    [ Keeper_internal_error.Fenced_masc nested_masc
    ; Keeper_internal_error.Fenced_core
        (core_of "Provider 'codex_app_server' unavailable: stdout closed")
    ; Keeper_internal_error.Fenced_core
        (Keeper_request_failure_core.of_core_error
           (Agent_core.Error.Api (Llm_provider.Retry.PaymentRequired
                                    { status = 402; retry_after = None; message = "Insufficient Balance" })))
    ]
  in
  (* No wildcard: a new cause arm is a compile error here until it has a
     sample above. *)
  let cause_index = function
    | Keeper_internal_error.Fenced_masc _ -> 0
    | Keeper_internal_error.Fenced_core _ -> 1
  in
  check
    "fence cause samples cover every arm"
    (List.sort_uniq Int.compare (List.map cause_index causes) = List.init 2 Fun.id);
  let envelopes =
    List.concat_map
      (fun cause ->
         [ Keeper_internal_error.Provider_attempt_effect_fenced
             { runtime_id = "claude_code.claude-sonnet-5"
             ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
             ; cause
             }
         ; Keeper_internal_error.Tool_correction_lost
             { runtime_id = "claude_code.claude-sonnet-5"
             ; effect_disposition =
                 Keeper_provider_attempt_effect_core.Observation_unavailable
             ; reject_count = 2
             ; cause
             }
         ])
      causes
  in
  List.iter
    (fun envelope ->
       let json = Keeper_internal_error.masc_internal_error_to_json envelope in
       check
         "a fence writes its cause as an object, never a string"
         (match json with
          | `Assoc fields ->
            (match List.assoc_opt "cause" fields with
             | Some (`Assoc _) -> true
             | Some _ | None -> false)
          | _ -> false);
       check
         "a fence round-trips through the internal error codec"
         (Keeper_internal_error.parse_masc_internal_error_json json = Some envelope);
       check
         "a fence survives the carried-error string boundary"
         (Keeper_internal_error.classify_masc_internal_error
            (Keeper_internal_error.core_error_of_masc_internal_error envelope)
          = Some envelope))
    envelopes;
  (* The incident: a fence whose cause is a MASC terminal effect failure.
     Serialized, it must contain no escaped quote --
     that byte pair is what buried the one sentence a person needed. *)
  let incident =
    Keeper_internal_error.Provider_attempt_effect_fenced
      { runtime_id = "claude_code.claude-sonnet-5"
      ; effect_disposition = Keeper_provider_attempt_effect_core.Effect_attempted
      ; cause = Keeper_internal_error.Fenced_masc nested_masc
      }
  in
  let serialized =
    Yojson.Safe.to_string (Keeper_internal_error.masc_internal_error_to_json incident)
  in
  let contains_escaped_quote text =
    let rec loop i =
      if i + 1 >= String.length text then false
      else if text.[i] = '\\' && text.[i + 1] = '"' then true
      else loop (i + 1)
    in
    loop 0
  in
  check
    "the incident fence serializes with no escaped JSON document inside it"
    (not (contains_escaped_quote serialized));
  let contains ~needle text =
    let n = String.length needle and t = String.length text in
    let rec loop i = i + n <= t && (String.sub text i n = needle || loop (i + 1)) in
    n = 0 || loop 0
  in
  check
    "the incident sentence survives as its own leaf"
    (contains ~needle:"no MSX machine is loaded: call masc_msx_load first" serialized);
  check
    "the incident fence round-trips whole"
    (Keeper_internal_error.parse_masc_internal_error_json
       (Yojson.Safe.from_string serialized)
     = Some incident);
  let fence_rejects label cause =
    check
      label
      (Keeper_internal_error.parse_masc_internal_error_json
         (`Assoc
             [ "kind", `String Keeper_internal_error.provider_attempt_effect_fenced_kind
             ; "runtime_id", `String "claude_code.claude-sonnet-5"
             ; "effect_disposition", `String "effect_attempted"
             ; "cause", cause
             ])
       = None)
  in
  fence_rejects
    "a fence refuses a cause written as a string"
    (`String "Provider 'codex_app_server' unavailable: stdout closed");
  fence_rejects
    "a fence refuses a cause of an unknown kind"
    (`Assoc [ "kind", `String "fenced_prose"; "core", `Assoc [] ]);
  fence_rejects
    "a fence refuses a cause with a field it does not know"
    (`Assoc
        [ "kind", `String "fenced_core"
        ; "core", `Assoc [ "category", `String "io"; "message", `String "boom" ]
        ; "severity", `String "high"
        ]);
  fence_rejects
    "a fence refuses a core cause with an unknown category"
    (`Assoc
        [ "kind", `String "fenced_core"
        ; "core"
        , `Assoc [ "category", `String "vibes"; "message", `String "boom" ]
        ]);
  fence_rejects
    "a fence refuses a core cause missing its message"
    (`Assoc [ "kind", `String "fenced_core"; "core", `Assoc [ "category", `String "io" ] ]);
  check
    "a fence refuses a missing cause"
    (Keeper_internal_error.parse_masc_internal_error_json
       (`Assoc
           [ "kind", `String Keeper_internal_error.provider_attempt_effect_fenced_kind
           ; "runtime_id", `String "claude_code.claude-sonnet-5"
           ; "effect_disposition", `String "effect_attempted"
           ])
     = None);
  (* Every agent-core category has a wire spelling this module parses back. *)
  let category_index : Agent_core.Error.category -> int = function
    | Agent_core.Error.Api_category -> 0
    | Agent_core.Error.Provider_category -> 1
    | Agent_core.Error.Agent_category -> 2
    | Agent_core.Error.Mcp_category -> 3
    | Agent_core.Error.Config_category -> 4
    | Agent_core.Error.Serialization_category -> 5
    | Agent_core.Error.Io_category -> 6
    | Agent_core.Error.Orchestration_category -> 7
    | Agent_core.Error.Internal_category -> 8
    | Agent_core.Error.Media_category -> 9
  in
  let categories =
    [ Agent_core.Error.Api_category
    ; Agent_core.Error.Provider_category
    ; Agent_core.Error.Agent_category
    ; Agent_core.Error.Mcp_category
    ; Agent_core.Error.Config_category
    ; Agent_core.Error.Serialization_category
    ; Agent_core.Error.Io_category
    ; Agent_core.Error.Orchestration_category
    ; Agent_core.Error.Internal_category
    ; Agent_core.Error.Media_category
    ]
  in
  check
    "the category samples cover every agent-core category"
    (List.sort_uniq Int.compare (List.map category_index categories)
     = List.init 10 Fun.id);
  List.iter
    (fun category ->
       let core = { Keeper_request_failure_core.category; message = "boom" } in
       check
         "a core failure round-trips through its codec"
         (Keeper_request_failure_core.of_yojson
            (Keeper_request_failure_core.to_yojson core)
          = Ok core))
    categories;
  check
    "a core failure summary stays on one line"
    (Keeper_request_failure_core.summary (core_of "first\nsecond\rthird")
     = "internal: first second third");
  (* The category says "internal" once. Agent-core renders an [Internal] error
     as "Internal error: <payload>", so keeping that rendering would say it
     twice. *)
  check
    "an internal failure's message is its payload, not agent-core's rendering"
    ((core_of "snapshot fingerprint invalid").Keeper_request_failure_core.message
     = "snapshot fingerprint invalid");
  (* The other families name the specific failure, which the coarse category
     does not carry, so their rendering is kept whole. *)
  check
    "a rate limit keeps what agent-core wrote"
    ((Keeper_request_failure_core.of_core_error
        (Agent_core.Error.Api
           (Llm_provider.Retry.RateLimited
              { retry_after = None; message = "slow down" })))
       .Keeper_request_failure_core.message
     = "Rate limited: slow down (retry_after: none)")
;;

(* masc#38417: on every decision row [runtime_id] is the keeper's lane and
   [executed_runtime_id] the candidate that answered. The pair lives in
   [provider_context] alone, and model metrics credit a row from there. The
   keeper is assigned [lane]; its successful turn is answered by the lane's
   second candidate, and its failed turn names the head runtime it dispatched. *)
let () =
  with_temp_dir "keeper-decision-row-lane" @@ fun workspace_dir ->
  let keeper_name = "decision-row-lane" in
  let lane = "decision-lane" in
  let head_runtime = "primary.test-model" in
  let answering_runtime = "fallback.test-model" in
  let config = Masc.Workspace.default_config workspace_dir in
  let meta : KMC.keeper_meta =
    meta_fixture_exn
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String "trace-decision-row-lane"
        ])
  in
  let meta =
    { meta with runtime =
        { meta.runtime with usage =
            { meta.runtime.usage with total_turns = 1 } } }
  in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (Masc.Workspace.init config ~agent_name:(Some "test"));
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot) @@ fun () ->
  let runtime_path = Filename.concat workspace_dir "runtime.toml" in
  Fs_compat.save_file runtime_path
    (Printf.sprintf {|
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
       lane keeper_name lane);
  (match Runtime.init_default ~config_path:runtime_path with
   | Ok () -> () | Error detail -> failwith detail);
  let observation =
    (* The attempt was opened for the head runtime and answered on another. *)
    let capture = Runtime_observation.create_attempt_capture ~runtime_id:head_runtime () in
    Runtime_observation.runtime_observation_of_capture
      ~selected_model:None ~attempt_details_source:"official_client_fixture" ~capture ()
  in
  let prompt_metrics =
    Masc.Keeper_agent_prompt_metrics.build_prompt_metrics
      ~system_prompt:"" ~dynamic_context:"" ~user_message:""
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
  let answered_result : Masc.Keeper_agent_run.run_result =
    { response_text = "answered on the lane's second candidate"
    ; turn_outcome = Masc.Keeper_turn_outcome.Visible_reply
    ; terminal_effect_receipt = None
    ; model_used = "test-model"
    ; runtime_id = answering_runtime
    ; max_context = 1000
    ; prompt_metrics
    ; ctx_composition
    ; runtime_observation = Some observation
    ; cooperative_boundary = None
    ; turn_count = 1
    ; final_agent_core_turn_ordinal = Some 0
    ; usage = Masc.Inference_utils.zero_usage
    ; usage_reported = true
    ; usage_scope = Runtime_usage_scope.Per_request
    ; tool_calls = []
    ; completion_contract_result = R.Completion_tool_execution_observed
    ; operator_disposition = None
    ; official_client_settlement = None
    ; history = None
    ; trace_ref = None
    ; run_validation = None
    ; stop_reason = (Runtime_agent.Completed { provider_turn_ordinal = 0 })
    ; inference_telemetry = None
    ; wire_prompt_tokens = None
    ; tool_surface
    }
  in
  let world =
    Masc.Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta
  in
  let log_path = Masc.Keeper_types_support.keeper_decision_log_path config meta.name in
  let append_and_read ~turn_end ~result ?executed_runtime_id () =
    Masc.Keeper_unified_metrics_decision.append_decision_record
      ~config ~meta ~keeper_turn_id:1 ~observation:world ~latency_ms:3 ~turn_end
      ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
      ~lane:scheduled_lane
      ~degraded_retry_applied:None ~degraded_retry_deferred:None
      ~result ?executed_runtime_id ();
    Fs_compat.load_file log_path |> String.split_on_char '\n'
    |> List.filter (fun row -> row <> "") |> List.rev |> List.hd
    |> Yojson.Safe.from_string
  in
  let member_at row outer inner =
    Yojson.Safe.Util.(row |> member outer |> member inner)
  in
  let answered =
    append_and_read ~turn_end:Masc.Keeper_unified_metrics_decision.Ended_success
      ~result:(Some answered_result) ()
  in
  check "a success row carries no failure cause"
    (Yojson.Safe.Util.member "failure_cause" answered = `Null);
  check "an observed success row keeps the lane in provider_context.runtime_id"
    (member_at answered "provider_context" "runtime_id" = `String lane);
  check "an observed success row names the answerer in provider_context.executed_runtime_id"
    (member_at answered "provider_context" "executed_runtime_id"
     = `String answering_runtime);
  check "an observed success row does not repeat the pair in telemetry"
    (member_at answered "telemetry" "runtime_id" = `Null
     && member_at answered "telemetry" "executed_runtime_id" = `Null);
  let aggregate =
    compute_model_metrics ~base_path:workspace_dir ~window_minutes:60
  in
  check "model metrics credit the observed success to the answerer, not the lane"
    (List.map
       (fun (stats : Model_inference_metrics.model_stats) -> stats.model_id)
       aggregate.models
     = [ answering_runtime ^ " (runtime)" ]);
  (* No run result: the turn failed and only the runtime walk's own report
     names who was dispatched. *)
  let failed =
    append_and_read
      ~turn_end:
        (Masc.Keeper_unified_metrics_decision.Ended_failed
           Keeper_turn_failure_cause.Rate_limited)
      ~result:None ~executed_runtime_id:head_runtime ()
  in
  check "a failed row writes outcome error and the cause chosen where it ended"
    (Yojson.Safe.Util.member "outcome" failed = `String "error"
     && Yojson.Safe.Util.member "failure_cause" failed = `String "rate_limited");
  check "a failed row without a run result keeps the lane in provider_context.runtime_id"
    (member_at failed "provider_context" "runtime_id" = `String lane);
  check "a failed row names the dispatched candidate in provider_context.executed_runtime_id"
    (member_at failed "provider_context" "executed_runtime_id" = `String head_runtime);
  check "a failed row without a run result does not repeat the pair in telemetry"
    (member_at failed "telemetry" "runtime_id" = `Null
     && member_at failed "telemetry" "executed_runtime_id" = `Null);
  check "a failed row without a run result records the failure as its telemetry outcome"
    (member_at failed "telemetry" "outcome" = `String "error"
     && member_at failed "telemetry" "coverage_stage" = `String "unknown"
     && member_at failed "telemetry" "coverage_reason" = `String "error_turn");
  let aggregate =
    compute_model_metrics ~base_path:workspace_dir ~window_minutes:60
  in
  check "model metrics credit the failed row to the dispatched candidate"
    (List.exists
       (fun (stats : Model_inference_metrics.model_stats) ->
          String.equal stats.model_id (head_runtime ^ " (runtime)"))
       aggregate.models);
  (* A rest is written as its own outcome with its cause, and the model
     metrics count it as neither an error nor a success. *)
  let rested_runtime = "rested-runtime" in
  let rested =
    append_and_read
      ~turn_end:
        (Masc.Keeper_unified_metrics_decision.Ended_rested
           Keeper_turn_failure_cause.Account_busy)
      ~result:None ~executed_runtime_id:rested_runtime ()
  in
  check "a rested row writes outcome rested and its cause"
    (Yojson.Safe.Util.member "outcome" rested = `String "rested"
     && Yojson.Safe.Util.member "failure_cause" rested = `String "account_busy");
  check "a rested row records the rest as its telemetry outcome"
    (member_at rested "telemetry" "outcome" = `String "rested"
     && member_at rested "telemetry" "coverage_reason" = `String "rested_turn");
  let aggregate =
    compute_model_metrics ~base_path:workspace_dir ~window_minutes:60
  in
  check "model metrics count a rest as neither an error nor a success"
    (List.exists
       (fun (stats : Model_inference_metrics.model_stats) ->
          String.equal stats.model_id (rested_runtime ^ " (runtime)")
          && stats.error_count = 0
          && stats.success_count = 0
          && stats.coverage_status = Model_inference_metrics.Coverage_none)
       aggregate.models)
;;

(* The cause is chosen from the typed error where the turn ends. The three
   causes seen on 2026-12-18 land in their own groups, and the written label
   reads back only as itself. *)
let () =
  let cause = Keeper_turn_failure_cause.of_core_error in
  check "a subscription refusal (403) is an authorization refusal"
    (cause
       (Agent_core.Error.Provider
          (Llm_provider.Error.AuthorizationError
             { provider = "claude_code"; detail = "plan has ended" }))
     = Keeper_turn_failure_cause.Authorization_refused);
  check "a credit refusal (400) is an invalid request"
    (cause
       (Agent_core.Error.Api
          (Agent_core.Retry.InvalidRequest
             { message = "credit balance is too low"
             ; reason = Agent_core.Retry.Unknown_invalid_request
             }))
     = Keeper_turn_failure_cause.Invalid_request);
  check "a stream the parser could not read is an unreadable response"
    (cause (Agent_core.Error.Provider (Llm_provider.Error.ParseError { detail = "undeclared_reasoning_member" }))
     = Keeper_turn_failure_cause.Response_unreadable);
  check "a context overflow is its own cause"
    (cause (Agent_core.Error.Api (Agent_core.Retry.ContextOverflow { message = "485k > 400k"; limit = Some 400_000 }))
     = Keeper_turn_failure_cause.Context_overflow);
  check "a plain internal message is an opaque internal cause"
    (cause (Agent_core.Error.Internal "boom") = Keeper_turn_failure_cause.Opaque_internal);
  check "a network error that timed out is a timeout, as the Keeper reads timeouts"
    (cause
       (Agent_core.Error.Provider
          (Llm_provider.Error.NetworkError
             { provider = "p"
             ; kind = Llm_provider.Http_error.Connection_reset
             ; timeout_phase = Some Llm_provider.Http_error.First_token
             ; detail = "first byte"
             }))
     = Keeper_turn_failure_cause.Timed_out);
  check "running out of local sockets is masc's own limit"
    (cause
       (Agent_core.Error.Api
          (Agent_core.Retry.NetworkError
             { message = "EMFILE"; kind = Llm_provider.Http_error.Local_resource_exhaustion }))
     = Keeper_turn_failure_cause.Internal);
  check "a stop reason the agent could not read is an unreadable response"
    (cause (Agent_core.Error.Agent (Agent_core.Error.UnrecognizedStopReason { reason = "pause" }))
     = Keeper_turn_failure_cause.Response_unreadable);
  check "every cause reads back from its own label"
    (List.for_all
       (fun c ->
          Keeper_turn_failure_cause.of_wire (Keeper_turn_failure_cause.to_wire c) = Some c)
       Keeper_turn_failure_cause.all);
  check "every cause has its own label"
    (List.length (List.sort_uniq String.compare (List.map Keeper_turn_failure_cause.to_wire Keeper_turn_failure_cause.all))
     = List.length Keeper_turn_failure_cause.all);
  check "an unknown, padded or empty label is refused"
    (List.for_all
       (fun label -> Keeper_turn_failure_cause.of_wire label = None)
       [ "rate-limited"; " rate_limited"; ""; "Rate_limited" ])
;;

(* A fence's raw error is a JSON envelope with the cause last. The status
   surface kept only a prefix of it, so a Keeper that failed on a transport
   error showed [kind]/[runtime_id]/[effect_disposition] and no cause. The
   detail must name the cause even when the envelope is far longer than the
   preview limit. *)
let () =
  let cause_message =
    "Provider 'muse_serve' reported an error (modelError): Muse Code turn \
     failed: transport error: error sending request for url \
     (https://api.meta.ai/v1/responses) (after 4 provider attempts)"
  in
  let core =
    Keeper_request_failure_core.of_core_error
      (Agent_core.Error.Provider
         (Llm_provider.Error.ParseError { detail = cause_message }))
  in
  let fenced =
    Keeper_internal_error.Provider_attempt_effect_fenced
      { runtime_id = "muse_d242bc1a.muse-spark-1.3_75bc5a82"
      ; effect_disposition = Keeper_provider_attempt_effect_core.Observation_unavailable
      ; cause = Keeper_internal_error.Fenced_core core
      }
  in
  let core_error = Keeper_internal_error.core_error_of_masc_internal_error fenced in
  let raw_error = Agent_core.Error.to_string core_error in
  (* The expected line is built from the typed cause and disposition, so the
     check compares values rather than looking for a word inside a sentence. *)
  let expected_summary =
    Printf.sprintf
      "effect_disposition=%s; %s"
      (Keeper_provider_attempt_effect_core.to_string
         Keeper_provider_attempt_effect_core.Observation_unavailable)
      (Keeper_request_failure_core.summary core)
  in
  let prefix_preview = Masc.Keeper_types_profile.short_preview raw_error in
  check
    "fixture: the raw envelope is longer than the preview limit"
    (String.length raw_error > 220);
  check
    "the fenced summary is the typed disposition and cause"
    (Keeper_internal_error.fenced_attempt_summary fenced = Some expected_summary);
  let terminal = Masc.Keeper_turn_terminal.of_failure ~raw_error core_error in
  (match
     Masc.Keeper_unified_turn_types.registry_failure_reason_of_terminal_reason
       ~core_error terminal ~raw_error ~terminal_error_origin:Masc.Keeper_unified_turn_types.Terminal_error_not_from_a_candidate
   with
   | Some (Masc.Keeper_registry.Turn_effect_review { detail; code; _ }) ->
     check
       "a fenced attempt's registry detail is its typed summary"
       (String.equal detail (Masc.Keeper_types_profile.short_preview expected_summary));
     check
       "a fenced attempt's registry detail is no longer the prefix of the raw envelope"
       (not (String.equal detail prefix_preview));
     check
       "a fenced attempt keeps its typed code"
       (String.equal code "provider_attempt_effect_fenced")
   | Some _ | None -> check "a fenced attempt calls for effect review" false);
  (* Only fences take the cause-first path: every other error keeps the
     preview of its raw error. *)
  check
    "a non-fence masc error has no fenced summary"
    (Keeper_internal_error.fenced_attempt_summary
       (Keeper_internal_error.Receipt_persistence_failed { detail = "disk full" })
     = None)
;;

(* #38402: an official-client session refusal is its own terminal reason, not
   a configuration error. Each refusal is spelled with its own code, keeps its
   own refusal in the failure class, and takes the receipt pair that says what
   follows. The expected pair is written per constructor, without a wildcard,
   so a refusal added later has to be answered here. *)
let () =
  let module Refusal = Keeper_official_client_session_refusal in
  let expected_disposition = function
    | Refusal.Gate_continuation_unresumable
    | Refusal.Gate_context_frontier_missing
    | Refusal.Gate_canonical_context_changed
    | Refusal.Task_reference_unbound ->
      R.Disp_operator_action_required, R.Reason_official_client_session_refused
    | Refusal.Claim_held_by_this_process ->
      R.Disp_retry_later, R.Reason_official_client_session_refused
    | Refusal.Continuation_on_other_runtime ->
      R.Disp_fail_open_next_runtime, R.Reason_official_client_session_refused
  in
  List.iter
    (fun refusal ->
       let code = Refusal.code refusal in
       let error = Refusal.core_error refusal in
       check
         (Printf.sprintf "%s is the code the turn ends with" code)
         (String.equal (Tr.code_of_core_error error) code);
       check
         (Printf.sprintf "%s keeps its own refusal" code)
         (match Tr.failure_class error with
          | Tr.Official_client_session_refused decoded -> decoded = refusal
          | Tr.Runtime_exhausted | Tr.Config_invalid | Tr.Authorization_refused
          | Tr.Provider_runtime_failure _ | Tr.Transcript_corruption
          | Tr.Effect_review_required _
          | Tr.Accept_rejected
          | Tr.Internal_error | Tr.No_failure_policy -> false);
       let disposition =
         R.operator_disposition
           { base_receipt with
             terminal_reason = Tr.Failed error
           ; runtime_outcome = R.Runtime_not_dispatched
           }
       in
       Hashtbl.replace expected_pairs (expected_disposition refusal) ();
       check
         (Printf.sprintf "%s takes its own receipt pair" code)
         (disposition = expected_disposition refusal);
       check
         (Printf.sprintf "%s does not ask for a toml edit" code)
         (snd disposition <> R.Reason_config_invalid))
    Refusal.all;
  check
    "every refusal has its own code"
    (List.length (List.sort_uniq String.compare (List.map Refusal.code Refusal.all))
     = List.length Refusal.all)
;;

let () =
  List.iter (fun kind ->
    List.iter (fun reason ->
      let pair = kind, reason in
      let read =
        test_receipt_pair (R.operator_disposition_kind_to_string kind)
          (R.operator_disposition_reason_to_string reason) []
      in
      let expected = if Hashtbl.mem expected_pairs pair then Some pair else None in
      check ("receipt round trip " ^ disp_pair_to_string pair) (read = expected))
      R.all_of_operator_disposition_reason)
    R.all_of_operator_disposition_kind;
  Printf.printf "receipt pairs checked=%d attainable=%d\n"
    (List.length R.all_of_operator_disposition_kind * List.length R.all_of_operator_disposition_reason)
    (Hashtbl.length expected_pairs)
;;

let () =
  match !failures with
  | [] -> print_endline "test_keeper_terminal_reason_typed: OK"
  | xs ->
    List.iter (fun n -> print_endline ("FAIL: " ^ n)) (List.rev xs);
    failwith
      (Printf.sprintf "%d terminal-reason-typed assertion(s) failed" (List.length xs))
;;
