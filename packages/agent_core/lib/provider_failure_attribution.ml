(** Closed ownership and detailed error evidence for resolved provider calls. *)

module Http_error = Llm_provider.Http_error
module Retry = Llm_provider.Retry

type failure_ownership =
  | Attempt_local
  | Session_local
  | Credential_pool
  | Runtime_binding
  | Endpoint
  | Provider_region
  | Provider
  | Unclassified

type evidence =
  | Http_status of int
  | Network of Http_error.network_error_kind
  | Connect_failed of Http_error.network_error_kind
  | Timeout of Http_error.timeout_phase
  | Accept_rejected
  | Provider_terminal of Http_error.provider_terminal_kind
  | Provider_failure of Http_error.provider_failure_kind
  | Provider_configuration
  | Request_validation
  | Response_parse
  | Coarse_api_error
  | Coarse_provider_error

type t =
  { ownership : failure_ownership
  ; binding : Binding_identity.t option
  ; evidence : evidence
  }

type detailed_error =
  { error : Error.t
  ; provider_failure : t option
  }

let core_error_of_http_error ?provider err =
  match err with
  | Http_error.HttpError { code; body; retry_after_header } ->
    Error.Api (Retry.classify_refusal ~retry_after_header ~status:code ~body)
  | Http_error.NetworkError { message; kind } ->
    Error.Api (Retry.NetworkError { message; kind })
  | Http_error.Connect_failed { message; kind } ->
    Error.Api (Retry.Connect_failed { message; kind })
  | Http_error.TimeoutError _ -> Error.Provider (Llm_provider.Error.of_http_error ?provider err)
  | Http_error.AcceptRejected { reason } ->
    Error.Api (Retry.InvalidRequest { message = reason; reason = Retry.Attempt_rejected })
  | Http_error.ProviderFailure { kind = Http_error.Context_overflow { limit }; message } ->
    (* agent-core boundary: a provider-reported context overflow (e.g. glm 1261) is the
       same consumer contract as a ContextWindowExceeded empty turn — only the
       consumer's context recovery (compaction/shrink) can make progress, so
       it must surface as the typed [Api ContextOverflow] and never as a
       generic invalid-request. *)
    Error.Api (Retry.ContextOverflow { message; limit })
  | Http_error.ProviderFailure { kind = Http_error.Empty_completion { stop_reason }; message } ->
    (* The #2621 empty-completion overflow rule is centralised in
       [Retry.verdict_of_empty_completion]. A ContextWindowExceeded empty turn
       surfaces as [Api ContextOverflow] so downstream overflow classifiers fire
       on the streaming path exactly as for HTTP-classified overflows; a
       recognized non-overflow stop_reason falls through to the same
       provider-unavailability handling as [ProviderTerminal] / other
       [ProviderFailure]. This site's [Error.Api] wrapper is preserved.

       An unknown token stays a typed empty response with its original provider
       and diagnostic detail. It is neither an invalid request nor proof of
       overflow. Consumer recovery classifies the retained stop reason. *)
    (match Retry.verdict_of_empty_completion ~stop_reason ~message with
     | Retry.Empty_overflow overflow -> Error.Api overflow
     | Retry.Empty_attributed | Retry.Empty_unattributed _ ->
       Error.Provider (Llm_provider.Error.of_http_error ?provider err))
  | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure
      { kind =
          ( Http_error.Capacity_exhausted _
          | Http_error.Hard_quota _
          | Http_error.Capability_mismatch _
          | Http_error.Cli_policy_invalid _
          | Http_error.Cli_startup_failed _
          | Http_error.Provider_parse_error _
          | Http_error.Provider_wire_error _
          | Http_error.Provider_reported_error _
          | Http_error.Provider_interrupted
          | Http_error.Response_body_too_large _
          | Http_error.Unknown_provider_failure _ )
      ; _
      } -> Error.Provider (Llm_provider.Error.of_http_error ?provider err)
;;

let of_core_error error =
  let provider_failure =
    match error with
    | Error.Api _ ->
      Some { ownership = Unclassified; binding = None; evidence = Coarse_api_error }
    | Error.Provider _ ->
      Some { ownership = Unclassified; binding = None; evidence = Coarse_provider_error }
    | Error.Agent _
    | Error.Mcp _
    | Error.Config _
    | Error.Serialization _
    | Error.Io _
    | Error.Orchestration _
    | Error.Media _
    | Error.Internal _
    | Error.Internal_carried _ -> None
  in
  { error; provider_failure }
;;

let of_provider_configuration_error error =
  { error
  ; provider_failure =
      Some { ownership = Unclassified; binding = None; evidence = Provider_configuration }
  }
;;

let of_attempt_error ~binding ~evidence error =
  { error
  ; provider_failure =
      Some { ownership = Attempt_local; binding = Some binding; evidence }
  }
;;

let of_request_validation_error ~binding error =
  of_attempt_error ~binding ~evidence:Request_validation error
;;

(* The reply came back from the binding's endpoint, so the attempt itself is
   not the owner. Which of endpoint, region or provider produced the bad body
   is not known from the body alone, the same as a generic server status in
   [ownership_of_http_status]. *)
let of_response_parse_error ~binding error =
  { error
  ; provider_failure =
      Some { ownership = Unclassified; binding = Some binding; evidence = Response_parse }
  }
;;

let credential_owned binding =
  if Binding_identity.has_credential_identity binding
  then Credential_pool
  else Unclassified
;;

let ownership_of_http_status ~binding code =
  match code with
  | 400 | 413 | 422 -> Attempt_local
  | 401 | 402 -> credential_owned binding
  | 404 -> Runtime_binding
  (* A generic server status does not identify whether the fault belongs to
     this binding, endpoint, region, or provider.  Only richer typed provider
     evidence may widen it beyond [Unclassified]. *)
  | _ -> Unclassified
;;

let ownership_of_network = function
  | Http_error.Connection_refused
  | Http_error.Dns_failure
  | Http_error.Tls_error
  | Http_error.Connection_reset
  | Http_error.End_of_file -> Endpoint
  | Http_error.Local_resource_exhaustion -> Attempt_local
  (* [Unreachable]: the kernel found no route. That is this host's network
     as often as the endpoint's path, so it names neither (#52045). *)
  | Http_error.Unreachable | Http_error.Timeout | Http_error.Unknown -> Unclassified
;;

let ownership_of_timeout = function
  | Http_error.Queue | Http_error.Capacity_backpressure -> Attempt_local
  | Http_error.First_token
  | Http_error.Wall_clock
  | Http_error.Http_operation
  | Http_error.Non_streaming_body
  | Http_error.Stream_body
  | Http_error.Stream_idle _
  | Http_error.Provider_step
  | Http_error.Unknown_timeout -> Unclassified
;;

let ownership_of_capacity ~binding = function
  | Http_error.Failure_scope_model -> Runtime_binding
  | Http_error.Failure_scope_account -> credential_owned binding
  | Http_error.Failure_scope_region -> Provider_region
  | Http_error.Failure_scope_provider -> Provider
  | Http_error.Failure_scope_unknown -> Unclassified
;;

let ownership_of_cli_startup ~binding = function
  | Http_error.Executable_unavailable | Http_error.Configuration_invalid -> Runtime_binding
  | Http_error.Authentication_unavailable -> credential_owned binding
  | Http_error.Session_conflict_at_startup -> Session_local
  | Http_error.Unknown_cli_startup_failure -> Unclassified
;;

let ownership_of_provider_failure ~binding = function
  | Http_error.Capacity_exhausted { scope; _ } -> ownership_of_capacity ~binding scope
  | Http_error.Hard_quota _ -> credential_owned binding
  | Http_error.Capability_mismatch _
  | Http_error.Cli_policy_invalid _
  | Http_error.Provider_parse_error _
  | Http_error.Provider_wire_error _
  | Http_error.Response_body_too_large _
  | Http_error.Empty_completion _
  | Http_error.Context_overflow _ -> Attempt_local
  | Http_error.Cli_startup_failed { reason } -> ownership_of_cli_startup ~binding reason
  (* An interruption names no owner: the provider stopped generating and said
     nothing about which of its parts failed. Whether it belongs to the
     endpoint, the region or the provider is unmeasured, so it stays with the
     other unowned provider evidence. *)
  | Http_error.Provider_interrupted
  | Http_error.Provider_reported_error _
  | Http_error.Unknown_provider_failure _ -> Unclassified
;;

let attribution_of_http_error ~binding = function
  | Http_error.HttpError { code = 429; body; retry_after_header } ->
    (* HTTP 429 alone carries no provider-specific evidence of which lane
       is exhausted (model/account/region/provider) — that finer signal
       only exists in [Http.Capacity_exhausted] from transports that parse
       it out of provider-specific payloads. A raw 429 is honestly
       [Failure_scope_unknown] rather than a guess, but it is still routed
       through the typed capacity vocabulary (not the generic [Http_status]
       catch-all) so the retry_after evidence survives into attribution
       instead of being visible only in the classified [Retry.api_error]. *)
    let retry_after =
      Retry.resolve_retry_after
        ~body:(Http_error.refusal_body_text body)
        ~header:retry_after_header
    in
    let kind =
      Http_error.Capacity_exhausted
        { scope = Http_error.Failure_scope_unknown; retry_after; model = None }
    in
    { ownership = ownership_of_provider_failure ~binding kind
    ; binding = Some binding
    ; evidence = Provider_failure kind
    }
  | Http_error.HttpError { code; _ } ->
    { ownership = ownership_of_http_status ~binding code
    ; binding = Some binding
    ; evidence = Http_status code
    }
  | Http_error.NetworkError { kind; _ } ->
    { ownership = ownership_of_network kind
    ; binding = Some binding
    ; evidence = Network kind
    }
  | Http_error.Connect_failed { kind; _ } ->
    { ownership = ownership_of_network kind
    ; binding = Some binding
    ; evidence = Connect_failed kind
    }
  | Http_error.TimeoutError { phase; _ } ->
    { ownership = ownership_of_timeout phase
    ; binding = Some binding
    ; evidence = Timeout phase
    }
  | Http_error.AcceptRejected _ ->
    { ownership = Attempt_local; binding = Some binding; evidence = Accept_rejected }
  | Http_error.ProviderTerminal { kind; _ } ->
    { ownership = Session_local
    ; binding = Some binding
    ; evidence = Provider_terminal kind
    }
  | Http_error.ProviderFailure { kind; _ } ->
    { ownership = ownership_of_provider_failure ~binding kind
    ; binding = Some binding
    ; evidence = Provider_failure kind
    }
;;

let of_http_error ?provider ~binding http_error =
  { error = core_error_of_http_error ?provider http_error
  ; provider_failure = Some (attribution_of_http_error ~binding http_error)
  }
;;

