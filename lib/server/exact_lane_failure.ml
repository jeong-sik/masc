module Exact = Agent_core.Exact_output
module Http_error = Agent_core.Llm_provider.Http_error
module Retry = Agent_core.Llm_provider.Retry

type input_refusal =
  | Request_body
  | Invalid_request
  | Context_overflow
  | Input_capacity

type t =
  | Transient
  | Auth_refused
  | Configuration_refused
  | Input_refused of input_refusal
  | Output_unusable
  | Output_limit

(* The refusals that name the size come first, in the order
   [Keeper_exact_input_refusal.rank] gives them; [Invalid_request] names
   no cause and comes last. *)
let ending_precedence = [ Context_overflow; Input_capacity; Request_body; Invalid_request ]

let ending_input_refusal failures =
  List.find_opt (fun kind -> List.mem (Input_refused kind) failures) ending_precedence

(* A quota or billing refusal that states when the account may be called
   again is transient: the slot waits for that time, and a slot held for it
   ends as this call did (RFC-exact-lane-waits-for-a-stated-reset R5).
   Without a stated time the operator has to change the account. *)
let account_refusal retry_after =
  match Keeper_runtime_failure_route.usable_retry_after retry_after with
  | Some _ -> Transient
  | None -> Configuration_refused

let refusal ~retry_after_s = function
  | Exact.Rate_limited | Exact.Overloaded | Exact.Server_error | Exact.Network_error
  | Exact.Connect_failed | Exact.Timeout | Exact.Refusal_body_not_received -> Transient
  | Exact.Auth_failed | Exact.Authorization_refused -> Auth_refused
  | Exact.Payment_required -> account_refusal retry_after_s
  | Exact.Not_found -> Configuration_refused
  | Exact.Request_body_refused -> Input_refused Request_body
  (* A status no arm names is not a 400 or 422 refusal of the request, but
     this lane reads it as it did before the two were apart. *)
  | Exact.Invalid_request | Exact.Unclassified_status -> Input_refused Invalid_request
  | Exact.Context_overflow -> Input_refused Context_overflow
  | Exact.Input_capacity -> Input_refused Input_capacity

(* The provider failures without their own answer here are transient exactly
   when AGENT_CORE's retry policy says so; otherwise they keep the class their
   variant names. A failure with no named cause then reads as
   [Configuration_refused] (see the mli). *)
let completion (error : Http_error.http_error) =
  let unless_retryable failure =
    if Agent_core.Llm_provider.Error.is_retryable (Agent_core.Llm_provider.Error.of_http_error error)
    then Transient
    else failure
  in
  match error with
  | Http_error.ProviderFailure { kind = Http_error.Hard_quota { retry_after }; _ } -> account_refusal retry_after
  | Http_error.ProviderFailure
      { kind = Http_error.Capacity_exhausted _ | Http_error.Provider_interrupted | Http_error.Provider_reported_error _; _ } ->
    Transient
  | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
  | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure
      { kind =
          ( Http_error.Capability_mismatch _ | Http_error.Cli_policy_invalid _ | Http_error.Cli_startup_failed _
          | Http_error.Unknown_provider_failure _ )
      ; _ } -> unless_retryable Configuration_refused
  | Http_error.ProviderFailure
      { kind =
          ( Http_error.Provider_parse_error _ | Http_error.Provider_wire_error _ | Http_error.Response_body_too_large _
          | Http_error.Empty_completion _  )
      ; _ } -> unless_retryable Output_unusable
  | Http_error.ProviderFailure { kind = Http_error.Context_overflow _; _ } -> unless_retryable (Input_refused Context_overflow)

let execution = function
  | Exact.Provider_response_refused { refusal = provider_refusal; retry_after_s; _ } ->
    refusal ~retry_after_s provider_refusal
  | Exact.Provider_context_overflow { error; _ } -> completion error
  | Exact.Completion_failed { error; _ } -> completion error
  | Exact.Response_body_deadline_exceeded -> Transient
  | Exact.Output_limit_reached -> Output_limit
  (* The same classes an empty window stop and a cut text answer had before
     they had their own cause. *)
  | Exact.Window_reached { output = Exact.No_output } -> Input_refused Context_overflow
  | Exact.Window_reached { output = Exact.Partial_output }
  | Exact.Incomplete_output _ | Exact.Missing_output | Exact.Ambiguous_output _
  | Exact.Unexpected_output_content | Exact.Invalid_json_output -> Output_unusable

let candidate rejection =
  match Exact.candidate_rejection_disposition rejection with
  | Exact.Request_preparation_failed -> Transient
  (* The slot was busy, not broken: a later slot had a free seat first. *)
  | Exact.Seats_full -> Transient
  | Exact.Runtime_slot_unavailable | Exact.Runtime_contract_rejected | Exact.Output_requirement_rejected ->
    Configuration_refused
  | Exact.Input_contract_rejected -> Input_refused Invalid_request
  | Exact.Input_capacity (Exact.Context_window_exceeded _
      | Exact.Token_capacity_rejected (Exact.Capacity_input_rejected _)) -> Input_refused Input_capacity
  | Exact.Input_capacity (Exact.Token_measurement_required _
      | Exact.Token_capacity_rejected (Exact.Capacity_evidence_not_yet_valid _
          | Exact.Capacity_evidence_expired _ | Exact.Capacity_boundary_unknown _)) -> Transient

(* A spawn the same request cannot pass waits on the operator; a shortage
   passes on its own. A child setup failure whose errno arrived only as text
   has no known cause, so it keeps the transient path (#28072). *)
let spawn_refusal refusal =
  match Process_eio.spawn_refusal_outlook refusal with
  | Process_eio.Same_input_fails_again -> Configuration_refused
  | Process_eio.Resources_may_free | Process_eio.Cause_unknown -> Transient

let codex_error = function
  | Runtime_codex_app_server.Invalid_config _
  (* The same Codex answers the same thread/start the same way. *)
  | Runtime_codex_app_server.Thread_not_isolated
  | Runtime_codex_app_server.Subscription_required _
  | Runtime_codex_app_server.Unsupported_server_request _ -> Configuration_refused
  | Runtime_codex_app_server.Context_window_exceeded _ -> Input_refused Context_overflow
  | Runtime_codex_app_server.Rpc_error {code=Some (-32700 | -32600 | -32601 | -32602);_} -> Configuration_refused
  | Runtime_codex_app_server.Rpc_error _ as error ->
    (match Runtime_codex_app_server.input_capacity_refusal error with
     | Some _ -> Input_refused Input_capacity | None -> Transient)
  | Runtime_codex_app_server.Turn_failed {codex_error_info=Some info;_} ->
    (match info with
     | Runtime_codex_app_server.Codex_error_info.Cyber_policy
     | Runtime_codex_app_server.Codex_error_info.Misalignment_policy_violation
     | Runtime_codex_app_server.Codex_error_info.Bad_request -> Input_refused Invalid_request
     | Runtime_codex_app_server.Codex_error_info.Unauthorized -> Auth_refused
     | Runtime_codex_app_server.Codex_error_info.Session_budget_exceeded
     | Runtime_codex_app_server.Codex_error_info.Usage_limit_exceeded
     | Runtime_codex_app_server.Codex_error_info.Rate_limit_exceeded
     | Runtime_codex_app_server.Codex_error_info.Server_overloaded
     | Runtime_codex_app_server.Codex_error_info.Internal_server_error
     | Runtime_codex_app_server.Codex_error_info.Thread_rollback_failed
     | Runtime_codex_app_server.Codex_error_info.Sandbox_error
     | Runtime_codex_app_server.Codex_error_info.Other
     | Runtime_codex_app_server.Codex_error_info.Http_connection_failed _
     | Runtime_codex_app_server.Codex_error_info.Response_stream_connection_failed _
     | Runtime_codex_app_server.Codex_error_info.Response_stream_disconnected _
     | Runtime_codex_app_server.Codex_error_info.Response_too_many_failed_attempts _
     | Runtime_codex_app_server.Codex_error_info.Active_turn_not_steerable _
     | Runtime_codex_app_server.Codex_error_info.Unrecognized _ -> Transient)
  (* Admission also wraps transient model/list transport failures. *)
  | Runtime_codex_app_server.Reasoning_effort_admission_failed _
  | Runtime_codex_app_server.Account_read_failed _
  | Runtime_codex_app_server.Turn_failed {codex_error_info=None;_}
  | Runtime_codex_app_server.Turn_input_write_failed _
  | Runtime_codex_app_server.Protocol_error _
  | Runtime_codex_app_server.Stopped_by_host _
  | Runtime_codex_app_server.Turn_interrupted
  | Runtime_codex_app_server.Runtime_shutting_down
  | Runtime_codex_app_server.Process_exited _
  | Runtime_codex_app_server.Timeout _ -> Transient
  | Runtime_codex_app_server.Spawn_refused refusal -> spawn_refusal refusal

let claude_error = function
  | Runtime_claude_code.Invalid_config _
  | Runtime_claude_code.Subscription_required _
  | Runtime_claude_code.Unsupported_control_request _ -> Configuration_refused
  | Runtime_claude_code.Context_window_exceeded _ -> Input_refused Context_overflow
  | Runtime_claude_code.Protocol_error _
  | Runtime_claude_code.Turn_transport_interrupted _
  | Runtime_claude_code.Turn_failed _
  | Runtime_claude_code.Turn_failed_with_observation _
  | Runtime_claude_code.Startup_refused _
  | Runtime_claude_code.Stopped_by_host _
  | Runtime_claude_code.Quota_blocked _
  | Runtime_claude_code.Process_exited _
  | Runtime_claude_code.Unhandled_exception _
  | Runtime_claude_code.Timeout _ -> Transient
  | Runtime_claude_code.Spawn_refused refusal -> spawn_refusal refusal

(* What an ACP host typed about its refusal. [None]: it typed nothing. A size
   and the credentials are named as Codex's are; a quota, a rate or the
   provider's load may pass. *)
let acp_refusal (refusal : Retry.signal_refusal option) =
  match refusal with
  | Some (Retry.Signal_context_overflow _) -> Input_refused Context_overflow
  | Some (Retry.Signal_request_body_too_large _) -> Input_refused Request_body
  | Some (Retry.Signal_auth_error _ | Retry.Signal_authorization_error _) -> Auth_refused
  | Some
      ( Retry.Signal_hard_quota _
      | Retry.Signal_rate_limited _
      | Retry.Signal_provider_unavailable _ )
  | None -> Transient

let cli_failure = function
  (* Not called before the time its provider stated. The same request may
     pass after it with nothing changed: the class the account's own rest
     refusal has (RFC-exact-lane-waits-for-a-stated-reset R5). *)
  | Keeper_lane_cli_oneshot.Held _ -> Transient
  | Keeper_lane_cli_oneshot.Unknown_runtime _
  | Keeper_lane_cli_oneshot.Not_an_official_client _ -> Configuration_refused
  | Keeper_lane_cli_oneshot.Invalid_json_output _
  | Keeper_lane_cli_oneshot.Invalid_domain_output _ -> Output_unusable
  | Keeper_lane_cli_oneshot.Execution_failed {cause;_} ->
    (match cause with
     | Fusion_official_client.Missing_reply -> Output_unusable
     | Fusion_official_client.Setup_failure _ -> Configuration_refused
     | Fusion_official_client.Codex_failure error -> codex_error error
     | Fusion_official_client.Claude_failure error
     | Fusion_official_client.Claude_admission_failure error -> claude_error error
     | Fusion_official_client.Acp_failure
         (Runtime_acp_client.Invalid_config _ | Runtime_acp_client.Login_missing) ->
       Configuration_refused
     | Fusion_official_client.Acp_failure (Runtime_acp_client.Spawn_refused refusal) ->
       spawn_refusal refusal
     | Fusion_official_client.Acp_failure (Runtime_acp_client.Message_over_client_limit _) ->
       Input_refused Request_body
     | Fusion_official_client.Acp_failure
         ( Runtime_acp_client.Rpc_error { refusal; _ }
         | Runtime_acp_client.Host_turn_failed { refusal; _ } ) -> acp_refusal refusal
     | Fusion_official_client.Acp_failure
         ( Runtime_acp_client.Timeout _
         | Runtime_acp_client.Protocol_error _
         | Runtime_acp_client.Process_exited _
         | Runtime_acp_client.Client_closed ) -> Transient)
