(** agent-core error mapping for keeper-managed provider attempts. *)

let http_error ~code ~body =
  Llm_provider.Http_client.HttpError
    { code; body = Llm_provider.Http_client.Received body; retry_after_header = None }

let provider_error_to_http_error = function
  | Llm_provider.Error.RateLimit { retry_after; detail; _ }
  | Llm_provider.Error.HardQuota { retry_after; detail; _ } ->
    Llm_provider.Http_client.ProviderFailure
      { kind =
          Llm_provider.Http_client.Capacity_exhausted
            { scope = Failure_scope_provider; retry_after; model = None }
      ; message = detail
      }
  | Llm_provider.Error.CapacityExhausted { retry_after; detail; _ } ->
    Llm_provider.Http_client.ProviderFailure
      { kind =
          Llm_provider.Http_client.Capacity_exhausted
            { scope = Failure_scope_provider; retry_after; model = None }
      ; message = detail
      }
  | Llm_provider.Error.AuthError { detail; _ } ->
    http_error ~code:401 ~body:detail
  | Llm_provider.Error.AuthorizationError { detail; _ } ->
    http_error ~code:403 ~body:detail
  | Llm_provider.Error.ServerError { code; detail; _ } ->
    http_error ~code ~body:detail
  | Llm_provider.Error.InvalidRequest { reason; _ } ->
    http_error ~code:400 ~body:reason
  (* Structured provider terminals come from HTTP or native client results;
     [ParseError] and [UnknownVariant] below also fold into this terminal class.
     Carrying it back as the same transport value keeps the walk where
     [Runtime_attempt_fsm.should_try_next] puts every provider terminal, and
     where the failure route puts it ([Provider_integration]). *)
  | Llm_provider.Error.ProviderTerminal { kind; detail; _ } ->
    let body =
      if String.trim detail = ""
      then Llm_provider.Error.provider_terminal_reason kind
      else detail
    in
    Llm_provider.Http_client.ProviderTerminal { kind; message = body }
  | Llm_provider.Error.NotFound { detail; _ } ->
    http_error
      ~code:404
      ~body:(if String.trim detail = "" then "model not found" else detail)
  | Llm_provider.Error.Timeout { detail; timeout_phase; _ } ->
    Llm_provider.Http_client.TimeoutError
      { message = detail
      ; phase =
          Option.value
            timeout_phase
            ~default:Llm_provider.Http_client.Unknown_timeout
      }
  | Llm_provider.Error.NetworkError { detail; kind; _ } ->
    Llm_provider.Http_client.NetworkError { message = detail; kind }
  | Llm_provider.Error.Connect_failed { detail; kind; _ } ->
    Llm_provider.Http_client.Connect_failed { message = detail; kind }
  | Llm_provider.Error.ProviderWireError { format; kind; detail; _ } ->
    Llm_provider.Http_client.ProviderFailure
      { kind = Llm_provider.Http_client.Provider_wire_error { format; kind }
      ; message = detail
      }
  | Llm_provider.Error.ProviderReportedError { error_type; detail; _ } ->
    Llm_provider.Http_client.ProviderFailure
      { kind = Llm_provider.Http_client.Provider_reported_error { error_type }
      ; message = detail
      }
  | Llm_provider.Error.ParseError { detail } ->
    Llm_provider.Http_client.ProviderTerminal
      { kind = Llm_provider.Http_client.Other "protocol_error"
      ; message = detail
      }
  | Llm_provider.Error.InvalidConfig { field; detail } ->
    http_error ~code:400 ~body:(Printf.sprintf "%s: %s" field detail)
  | Llm_provider.Error.UnknownVariant { type_name; value } ->
    Llm_provider.Http_client.ProviderTerminal
      { kind = Llm_provider.Http_client.Other "unknown_variant"
      ; message = Printf.sprintf "%s: %s" type_name value
      }
  | Llm_provider.Error.ProviderUnavailable { detail; _ } ->
    Llm_provider.Http_client.NetworkError
      { message = detail; kind = Llm_provider.Http_client.Unknown }
  | Llm_provider.Error.EmptyCompletion { stop_reason; detail; _ } ->
    (match Llm_provider.Retry.verdict_of_empty_completion ~stop_reason ~message:detail with
     | Empty_attributed ->
       Llm_provider.Http_client.NetworkError
         { message = Printf.sprintf "empty completion (stop_reason=%s): %s"
             (Llm_provider.Types.stop_reason_to_string stop_reason) detail
         ; kind = Llm_provider.Http_client.Unknown }
     | Empty_unattributed {token} ->
       Llm_provider.Http_client.ProviderTerminal
         { kind = Llm_provider.Http_client.Other "unmodeled_empty_completion"
         ; message = Printf.sprintf "empty completion with unmodeled stop_reason=%S: %s" token detail }
     | Empty_overflow overflow ->
       (* Known overflow is normally promoted to Api ContextOverflow upstream.
          A directly supplied provider value is still a known context fact. *)
       Llm_provider.Http_client.ProviderFailure
         { kind = Llm_provider.Http_client.Context_overflow {limit=None}
         ; message = Llm_provider.Retry.error_message overflow })

let core_error_to_runtime_outcome err =
  match Keeper_internal_error.classify_masc_internal_error err with
  | Some (Keeper_internal_error.Resumable_cli_session { detail; _ }) ->
    Some
      (Runtime_attempt_fsm.Call_err
         (Llm_provider.Http_client.NetworkError
            { message = detail; kind = Llm_provider.Http_client.Unknown }))
  (* A closed runtime connection rotates the way agent-core's
     [ProviderUnavailable] does. The typed cause must not decide which
     runtime is tried next, so the attempt outcome is built from that
     provider error. A host stop is not in this match: [Internal]
     short-circuits to [None] below, so it carries no rotation. *)
  | Some
      (Keeper_internal_error.Runtime_connection_closed { runtime_id; detail; _ })
    ->
    Some
      (Runtime_attempt_fsm.Call_err
         (provider_error_to_http_error
            (Llm_provider.Error.ProviderUnavailable
               { provider = runtime_id; detail })))
  | Some (Keeper_internal_error.Official_client_recovery_required recovery) ->
    (* A durable session recovery belongs to this candidate's official-client
       binding. Returning a provider failure lets [lane_should_retry] rotate
       to backup candidates when available while still ending the walk on the
       last candidate. *)
    Some
      (Runtime_attempt_fsm.Call_err
         (Llm_provider.Http_client.ProviderFailure
            { kind =
                Llm_provider.Http_client.Provider_reported_error
                  { error_type = Some "official_client_recovery_required" }
            ; message =
                Keeper_internal_error.official_client_recovery_summary recovery
            }))
  | None
  | Some (Keeper_internal_error.Runtime_exhausted _)
  | Some (Keeper_internal_error.Accept_rejected _)
  | Some (Keeper_internal_error.Internal_unhandled_exception _)
  | Some (Keeper_internal_error.Internal_bridge_exception _)
  | Some (Keeper_internal_error.Internal_contract_rejected _)
  | Some (Keeper_internal_error.Incomplete_tool_transcript _)
  | Some (Keeper_internal_error.Terminal_effect_failed _)
  | Some (Keeper_internal_error.Provider_attempt_effect_fenced _)
  | Some (Keeper_internal_error.Tool_correction_lost _)
  | Some (Keeper_internal_error.Host_stopped_turn _)
  | Some (Keeper_internal_error.Receipt_persistence_failed _)
  | Some (Keeper_internal_error.Gate_replay_repair_required _)
  | Some (Keeper_internal_error.Provider_paths_waiting _) ->
    (match err with
     | Agent_core.Error.Api api_err ->
       let http_err =
         match api_err with
         | Llm_provider.Retry.InvalidRequest { message; _ } ->
           http_error ~code:400 ~body:message
         | ContextOverflow { message; _ } ->
           http_error ~code:400 ~body:message
         | InputCapacity { message; _ } ->
           http_error ~code:400 ~body:message
         | RateLimited { message; retry_after } ->
           (* Reconstruction boundary: [retry_after] is the resolved value
              (body-or-header) and the header slot is the only retry-after
              carrier on [HttpError], so it re-enters here rather than being
              dropped. *)
           Llm_provider.Http_client.HttpError
             { code = 429
    ; body = Llm_provider.Http_client.Received message
    ; retry_after_header = retry_after
    }
         | PaymentRequired { status = 402; retry_after; message } ->
           Llm_provider.Http_client.HttpError
             { code = 402
             ; body = Llm_provider.Http_client.Received message
             ; retry_after_header = retry_after
             }
         | PaymentRequired { retry_after; message; _ } ->
           (* The diagnostic no longer contains the structured quota signal.
              Replaying it as a 400, 403 or 422 would lose that judgment. *)
           Llm_provider.Http_client.ProviderFailure
             { kind = Hard_quota { retry_after }; message }
         | NotFound { message } ->
           http_error ~code:404 ~body:message
         | ServerError { status; message } ->
           http_error ~code:status ~body:message
         | AuthError { message } ->
           http_error ~code:401 ~body:message
         | AuthorizationError { message } ->
           http_error ~code:403 ~body:message
         | Overloaded { message } ->
           http_error ~code:529 ~body:message
         | NetworkError { message; kind } ->
           Llm_provider.Http_client.NetworkError { message; kind }
         | Connect_failed { message; kind } ->
           Llm_provider.Http_client.Connect_failed { message; kind }
         | Timeout { message; phase } ->
           (* [Http_client.Timeout] is the ETIMEDOUT transport kind, but
              [Retry.Timeout] also covers Queue, First_token and
              Capacity_backpressure waits that never touched a socket.
              [TimeoutError] carries the phase, so route there and keep it. *)
           Llm_provider.Http_client.TimeoutError
             { message
             ; phase =
                 (* DET-OK: [Unknown_timeout] is agent core's own constructor for an
                    unattributed timeout — it names the absence, not a real phase. *)
                 Option.value phase ~default:Llm_provider.Http_client.Unknown_timeout
             }
       in
       Some (Runtime_attempt_fsm.Call_err http_err)
     | Agent_core.Error.Provider provider_err ->
       Some (Runtime_attempt_fsm.Call_err (provider_error_to_http_error provider_err))
     | Agent_core.Error.Agent (Agent_core.Error.UnrecognizedStopReason { reason }) ->
       Some
         (Runtime_attempt_fsm.Call_err
            (Llm_provider.Http_client.AcceptRejected { reason }))
    | Agent_core.Error.Agent
        ( Agent_core.Error.ToolRoundLimitExceeded _
        | Agent_core.Error.HookExecutionFailed _
        | Agent_core.Error.TerminalToolEffectFailed _
        | Agent_core.Error.TerminalToolDurabilityFailed _
        | Agent_core.Error.InputRequired _ )
     | Agent_core.Error.Config _
     | Agent_core.Error.Mcp _
     | Agent_core.Error.Serialization _
     | Agent_core.Error.Io _
     | Agent_core.Error.Orchestration _ | Agent_core.Error.Media _
     | Agent_core.Error.Internal _ | Agent_core.Error.Internal_carried { message = _; _ } ->
       (match Keeper_provider_refusal.of_core_error err with
        | Some (Keeper_provider_refusal.Key_refused { detail; _ }) ->
          Some (Runtime_attempt_fsm.Call_err (http_error ~code:401 ~body:detail))
        | Some (Keeper_provider_refusal.Spawn_refused { detail; _ }) ->
          Some
            (Runtime_attempt_fsm.Call_err
               (Llm_provider.Http_client.NetworkError
                  { message = detail; kind = Llm_provider.Http_client.Unknown }))
        | Some (Keeper_provider_refusal.Account_busy _ as refusal) ->
          Some
            (Runtime_attempt_fsm.Call_err
               (Llm_provider.Http_client.TimeoutError
                  { message = Keeper_provider_refusal.to_string refusal
                  ; phase = Llm_provider.Http_client.Capacity_backpressure
                  }))
        | None -> None))
