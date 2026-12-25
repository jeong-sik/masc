type t =
  | Authorization_refused
  | Payment_required
  | Quota_exhausted
  | Rate_limited
  | Account_busy
  | Runtime_exhausted
  | Provider_unavailable
  | Context_overflow
  | Invalid_request
  | Response_unreadable
  | Provider_reported
  | Network
  | Timed_out
  | Local_admission_timeout
  | Config_invalid
  | Tool_or_agent
  | Session_refused
  | Host_stopped
  | Failed_after_effect
  | Internal
  | Opaque_internal

let all =
  [ Authorization_refused
  ; Payment_required
  ; Quota_exhausted
  ; Rate_limited
  ; Account_busy
  ; Runtime_exhausted
  ; Provider_unavailable
  ; Context_overflow
  ; Invalid_request
  ; Response_unreadable
  ; Provider_reported
  ; Network
  ; Timed_out
  ; Local_admission_timeout
  ; Config_invalid
  ; Tool_or_agent
  ; Session_refused
  ; Host_stopped
  ; Failed_after_effect
  ; Internal
  ; Opaque_internal
  ]
;;

let to_wire = function
  | Authorization_refused -> "authorization_refused"
  | Payment_required -> "payment_required"
  | Quota_exhausted -> "quota_exhausted"
  | Rate_limited -> "rate_limited"
  | Account_busy -> "account_busy"
  | Runtime_exhausted -> "runtime_exhausted"
  | Provider_unavailable -> "provider_unavailable"
  | Context_overflow -> "context_overflow"
  | Invalid_request -> "invalid_request"
  | Response_unreadable -> "response_unreadable"
  | Provider_reported -> "provider_reported"
  | Network -> "network"
  | Timed_out -> "timed_out"
  | Local_admission_timeout -> "local_admission_timeout"
  | Config_invalid -> "config_invalid"
  | Tool_or_agent -> "tool_or_agent"
  | Session_refused -> "session_refused"
  | Host_stopped -> "host_stopped"
  | Failed_after_effect -> "failed_after_effect"
  | Internal -> "internal"
  | Opaque_internal -> "opaque_internal"
;;

let of_wire s = List.find_opt (fun cause -> String.equal (to_wire cause) s) all

(* A timeout that ended in masc's own queue or capacity wait never reached the
   provider; agent-core already decides that from the typed phase. *)
let of_timeout_phase phase =
  if Llm_provider.Error.timeout_phase_is_local_admission phase
  then Local_admission_timeout
  else Timed_out
;;

(* A timed-out connection is a timeout, as the Keeper's timeout reading
   ([Keeper_agent_error]) takes it, and running out of local sockets or files
   is masc's own limit, not the network's. *)
let of_network_kind : Llm_provider.Http_error.network_error_kind -> t = function
  | Llm_provider.Http_error.Timeout -> Timed_out
  | Llm_provider.Http_error.Local_resource_exhaustion -> Internal
  | Llm_provider.Http_error.Connection_refused
  | Llm_provider.Http_error.Dns_failure
  | Llm_provider.Http_error.Unreachable
  | Llm_provider.Http_error.Tls_error
  | Llm_provider.Http_error.Connection_reset
  | Llm_provider.Http_error.End_of_file
  | Llm_provider.Http_error.Unknown -> Network
;;

let of_api_error : Agent_core.Error.api_error -> t = function
  | Agent_core.Retry.RateLimited _ -> Rate_limited
  | Agent_core.Retry.Overloaded _ | Agent_core.Retry.ServerError _ -> Provider_unavailable
  | Agent_core.Retry.AuthError _ | Agent_core.Retry.AuthorizationError _ ->
    Authorization_refused
  | Agent_core.Retry.PaymentRequired _ -> Payment_required
  | Agent_core.Retry.InvalidRequest _ | Agent_core.Retry.NotFound _ -> Invalid_request
  | Agent_core.Retry.ContextOverflow _ | Agent_core.Retry.InputCapacity _ -> Context_overflow
  | Agent_core.Retry.NetworkError { kind; _ } | Agent_core.Retry.Connect_failed { kind; _ } ->
    of_network_kind kind
  | Agent_core.Retry.Timeout { phase; _ } -> of_timeout_phase phase
;;

let of_provider_error : Agent_core.Error.provider_error -> t = function
  | Llm_provider.Error.InvalidConfig _ -> Config_invalid
  | Llm_provider.Error.ParseError _
  | Llm_provider.Error.ProviderWireError _
  | Llm_provider.Error.UnknownVariant _
  | Llm_provider.Error.EmptyCompletion _ -> Response_unreadable
  | Llm_provider.Error.ProviderReportedError _ | Llm_provider.Error.ProviderTerminal _ ->
    Provider_reported
  | Llm_provider.Error.ProviderUnavailable _
  | Llm_provider.Error.CapacityExhausted _
  | Llm_provider.Error.ServerError _ -> Provider_unavailable
  | Llm_provider.Error.RateLimit _ -> Rate_limited
  | Llm_provider.Error.HardQuota { refusal = Llm_provider.Retry.Unpaid; _ } -> Payment_required
  | Llm_provider.Error.HardQuota { refusal = Llm_provider.Retry.Limit_spent; _ } ->
    Quota_exhausted
  | Llm_provider.Error.AuthError _ | Llm_provider.Error.AuthorizationError _ ->
    Authorization_refused
  | Llm_provider.Error.NetworkError { timeout_phase = Some phase; _ } ->
    of_timeout_phase (Some phase)
  | Llm_provider.Error.NetworkError { kind; timeout_phase = None; _ }
  | Llm_provider.Error.Connect_failed { kind; _ } -> of_network_kind kind
  | Llm_provider.Error.Timeout { timeout_phase; _ } -> of_timeout_phase timeout_phase
  | Llm_provider.Error.InvalidRequest _ | Llm_provider.Error.NotFound _ -> Invalid_request
;;

let of_serialization_error : Agent_core.Error.serialization_error -> t = function
  | Agent_core.Error.StructuredOutputStateError
      (Agent_core.Error.Truncated_response Agent_core.Error.Context_limit) ->
    Context_overflow
  | Agent_core.Error.StructuredOutputStateError (Agent_core.Error.Refused_response _) ->
    Provider_reported
  | Agent_core.Error.StructuredOutputStateError
      ( Agent_core.Error.Awaiting_tool_results
      | Agent_core.Error.Truncated_response
          (Agent_core.Error.Token_limit | Agent_core.Error.Repetition_limit)
      | Agent_core.Error.Interrupted_response _ )
  | Agent_core.Error.JsonParseError _
  | Agent_core.Error.StructuredOutputParseError _
  | Agent_core.Error.VersionMismatch _
  | Agent_core.Error.UnknownVariant _ -> Response_unreadable
;;

(* The turn's failure class splits account refusals the same way. *)
let of_account_refusal refusal : t =
  match Keeper_terminal_reason.account_refusal_kind refusal with
  | Keeper_terminal_reason.Account_permission -> Authorization_refused
  | Keeper_terminal_reason.Account_setup -> Config_invalid
;;

(* A stop reason the agent could not read is a reply it could not read; the
   rest are the agent's own loop or a tool. *)
let of_agent_error : Agent_core.Error.agent_error -> t = function
  | Agent_core.Error.UnrecognizedStopReason _ -> Response_unreadable
  | Agent_core.Error.ToolRoundLimitExceeded _
  | Agent_core.Error.HookExecutionFailed _
  | Agent_core.Error.TerminalToolEffectFailed _
  | Agent_core.Error.TerminalToolDurabilityFailed _
  | Agent_core.Error.InputRequired _ -> Tool_or_agent
;;

let of_provider_refusal : Keeper_provider_refusal.t -> t = function
  | Keeper_provider_refusal.Key_refused _ -> Authorization_refused
  | Keeper_provider_refusal.Spawn_refused _ -> Provider_unavailable
  | Keeper_provider_refusal.Account_busy _ -> Account_busy
;;

let rec of_masc_internal_error : Keeper_internal_error.masc_internal_error -> t = function
  | Keeper_internal_error.Runtime_exhausted _
  | Keeper_internal_error.Provider_paths_waiting _ -> Runtime_exhausted
  | Keeper_internal_error.Resumable_cli_session _
  | Keeper_internal_error.Runtime_connection_closed _ -> Provider_unavailable
  | Keeper_internal_error.Accept_rejected _ -> Response_unreadable
  | Keeper_internal_error.Terminal_effect_failed _ -> Tool_or_agent
  | Keeper_internal_error.Host_stopped_turn _ -> Host_stopped
  | Keeper_internal_error.Provider_attempt_effect_fenced { cause; _ }
  | Keeper_internal_error.Tool_correction_lost { cause; _ } -> of_fenced_cause cause
  | Keeper_internal_error.Internal_unhandled_exception _
  | Keeper_internal_error.Internal_bridge_exception _
  | Keeper_internal_error.Internal_contract_rejected _
  | Keeper_internal_error.Incomplete_tool_transcript _
  | Keeper_internal_error.Receipt_persistence_failed _
  | Keeper_internal_error.Gate_replay_repair_required _ -> Internal

and of_fenced_cause : Keeper_internal_error.fenced_cause -> t = function
  | Keeper_internal_error.Fenced_masc error -> of_masc_internal_error error
  | Keeper_internal_error.Fenced_core _ -> Failed_after_effect
;;

(* [Internal_carried] holds an open carrier, so it is read through the one
   closed reading masc already has. Only a carrier that reading does not
   recognise is [Opaque_internal]. *)
let of_internal_cause : Keeper_terminal_reason.internal_cause -> t = function
  | Keeper_terminal_reason.Carried_agent agent_error -> of_agent_error agent_error
  | Keeper_terminal_reason.Session_refused _ -> Session_refused
  | Keeper_terminal_reason.Account_refused refusal -> of_account_refusal refusal
  | Keeper_terminal_reason.Provider_refused refusal -> of_provider_refusal refusal
  | Keeper_terminal_reason.Review_admission_refused _ -> Config_invalid
  | Keeper_terminal_reason.Masc error -> of_masc_internal_error error
  | Keeper_terminal_reason.Opaque_internal -> Opaque_internal
;;

let of_core_error (err : Agent_core.Error.t) : t =
  match err with
  | Agent_core.Error.Api api -> of_api_error api
  | Agent_core.Error.Provider provider -> of_provider_error provider
  | Agent_core.Error.Serialization serialization -> of_serialization_error serialization
  | Agent_core.Error.Agent agent_error -> of_agent_error agent_error
  | Agent_core.Error.Mcp _ -> Tool_or_agent
  | Agent_core.Error.Config _ -> Config_invalid
  | Agent_core.Error.Io _ | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _ ->
    Internal
  | Agent_core.Error.Internal _ | Agent_core.Error.Internal_carried _ ->
    of_internal_cause (Keeper_terminal_reason.internal_cause err)
;;
