(** Structured provider/API error evidence and typed classification. *)

type invalid_request_reason =
  | Json_parse_error
  | Attempt_rejected
  | Request_body_refused_by_provider of { status : int }
  | Refusal_body_not_received
  | Unknown_invalid_request
  | Unclassified_status of { status : int }

type input_capacity_reason =
  | Serving_constraint_rejected of Serving_constraint.admission_error
  | Token_measurement_unavailable of Input_token_count.protocol

type api_error =
  | RateLimited of
      { retry_after : float option
      ; message : string
      }
  | Overloaded of { message : string }
  | ServerError of
      { status : int
      ; message : string
      }
  | AuthError of { message : string }
  | AuthorizationError of { message : string }
  | PaymentRequired of
      { status : int
      ; retry_after : float option
      ; message : string
      }
  | InvalidRequest of
      { message : string
      ; reason : invalid_request_reason
      }
  | NotFound of { message : string }
  | ContextOverflow of
      { message : string
      ; limit : int option
      }
  | InputCapacity of
      { message : string
      ; constraint_ : Serving_constraint.t
      ; reason : input_capacity_reason
      }
  | NetworkError of
      { message : string
      ; kind : Http_client.network_error_kind
      }
  | Connect_failed of
      { message : string
      ; kind : Http_client.network_error_kind
      }
  | Timeout of
      { message : string
      ; phase : Http_client.timeout_phase option
      }

let retry_after_of_api_error : api_error -> float option = function
  | RateLimited { retry_after; _ }
  | PaymentRequired { retry_after; _ } -> retry_after
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> None
;;

type server_status_class =
  | Overloaded_status
  | Server_error_status

let server_status_class_of_code = function
  | 529 -> Some Overloaded_status
  | status when status >= 500 && status <= 599 -> Some Server_error_status
  | _ -> None
;;

let invalid_request_reason_to_string = function
  | Json_parse_error -> "json_parse_error"
  | Attempt_rejected -> "attempt_rejected"
  | Request_body_refused_by_provider { status } ->
    Printf.sprintf "request_body_refused_by_provider(status=%d)" status
  | Refusal_body_not_received -> "refusal_body_not_received"
  | Unknown_invalid_request -> "unknown"
  | Unclassified_status { status } -> Printf.sprintf "unclassified_status(status=%d)" status
;;

let error_message = function
  | RateLimited r ->
    let retry_after =
      match r.retry_after with
      | None -> " (retry_after: none)"
      | Some seconds -> Printf.sprintf " (retry_after: %.3fs)" seconds
    in
    Printf.sprintf "Rate limited: %s%s" r.message retry_after
  | Overloaded r -> Printf.sprintf "Overloaded: %s" r.message
  | ServerError r -> Printf.sprintf "Server error %d: %s" r.status r.message
  | AuthError r -> Printf.sprintf "Auth error: %s" r.message
  | AuthorizationError r -> Printf.sprintf "Authorization error: %s" r.message
  | PaymentRequired r -> Printf.sprintf "Payment required: %s" r.message
  | InvalidRequest r ->
    Printf.sprintf
      "Invalid request (%s): %s"
      (invalid_request_reason_to_string r.reason)
      r.message
  | NotFound r -> Printf.sprintf "Not found: %s" r.message
  | ContextOverflow r ->
    let limit_str =
      match r.limit with
      | Some n -> Printf.sprintf " (limit: %d)" n
      | None -> ""
    in
    Printf.sprintf "Context overflow%s: %s" limit_str r.message
  | InputCapacity r ->
    let reason =
      match r.reason with
      | Serving_constraint_rejected reason ->
        Serving_constraint.show_admission_error reason
      | Token_measurement_unavailable protocol ->
        "token_measurement_unavailable(" ^ Input_token_count.show_protocol protocol ^ ")"
    in
    Printf.sprintf "Input capacity (%s): %s" reason r.message
  | NetworkError { message; kind = Unknown } -> Printf.sprintf "Network error: %s" message
  | NetworkError
      { message
      ; kind =
          ( Http_client.Connection_refused
          | Http_client.Dns_failure
          | Http_client.Unreachable
          | Http_client.Tls_error
          | Http_client.Timeout
          | Http_client.Local_resource_exhaustion
          | Http_client.Connection_reset
          | Http_client.End_of_file ) as kind
      } ->
    Printf.sprintf "Network error (%s): %s" (Http_client.network_error_kind_to_string kind) message
  | Connect_failed { message; kind } ->
    Printf.sprintf
      "Connect failed (%s): %s"
      (Http_client.network_error_kind_to_string kind)
      message
  | Timeout r ->
    (* The phase is the whole diagnostic value of a timeout -- a stalled stream
       and a refused admission are different failures. It was carried in the
       record and dropped here, which is why the only way to see it in a log was
       to convert the error into a provider error it was not. *)
    let phase_suffix =
      match r.phase with
      | None -> ""
      | Some phase ->
        Printf.sprintf " phase=%s" (Http_client.timeout_phase_to_label phase)
    in
    Printf.sprintf "Timeout%s: %s" phase_suffix r.message
;;

let is_retryable = function
  | RateLimited _ -> true
  | Overloaded _ | ServerError _ | Timeout _ -> true
  | NetworkError { kind; _ } | Connect_failed { kind; _ } ->
    not (Http_client.network_error_kind_is_non_retryable kind)
  | InvalidRequest { reason = Json_parse_error; _ } ->
    (* Malformed JSON from model output is transient — retry may produce valid JSON. *)
    true
  | InvalidRequest { reason = Refusal_body_not_received; _ } ->
    (* The status is the provider's answer; the reason it carried is unread,
       because the caller's own window closed on the body. Nothing here says
       the request itself is what the provider refused, and the next attempt
       opens a fresh window that may read the answer. A determinate refusal
       -- one whose body arrived -- still ends the attempt. *)
    true
  | InvalidRequest
      { reason =
          ( Attempt_rejected
          | Request_body_refused_by_provider _
          | Unknown_invalid_request
          | Unclassified_status _ )
      ; _
      } -> false
  | AuthError _ | AuthorizationError _ | ContextOverflow _ | InputCapacity _ | NotFound _
    -> false
  | PaymentRequired _ -> false
;;

(** Verdict for a provider turn that produced no content blocks.

    An empty turn is never a normal outcome, and the correct recovery differs by
    attribution. [Empty_overflow] can only progress through the consumer's
    context recovery (compaction): retrying or rotating replays the same
    oversized prompt. A recognized non-overflow stop_reason ([Empty_attributed])
    keeps the existing provider-unavailability handling.

    [Empty_unattributed] is the third case, previously folded into the second:
    the provider ended an empty turn with a stop_reason token agent core does not
    model. Retrying or rotating replays the same prompt, so attributing it to
    transient provider unavailability turns an unmodeled provider contract into
    an invisible retry loop — an overflow signalled with an unmodeled token
    never reaches the consumer's compaction path and no error is raised. This
    arm exists so the condition is surfaced rather than guessed. The match is
    exhaustive (no [_] catch-all) so a new [Types.stop_reason] forces a decision
    here.

    The verdict is derived from the typed stop_reason alone — no provider
    identity is consulted, so every backend that reports an empty completion is
    classified by the same rule. *)
type empty_completion_verdict =
  | Empty_overflow of api_error
  | Empty_attributed
  | Empty_unattributed of { token : string }

let verdict_of_empty_completion ~(stop_reason : Types.stop_reason) ~message =
  match stop_reason with
  | Types.ContextWindowExceeded ->
    Empty_overflow
      (ContextOverflow
         { message =
             "empty completion (stop_reason=model_context_window_exceeded): " ^ message
         ; limit = None
         })
  | Types.EndTurn
  | Types.StopToolUse
  | Types.MaxTokens
  | Types.StopSequence
  | Types.Refusal
  | Types.ContentFilter
  | Types.RepetitionTruncation
  | Types.PauseTurn
  | Types.Compaction
  | Types.UnmatchedToolCalls -> Empty_attributed
  | Types.Unknown token -> Empty_unattributed { token }
;;

let%test "verdict_of_empty_completion: ContextWindowExceeded is Empty_overflow" =
  match
    verdict_of_empty_completion ~stop_reason:Types.ContextWindowExceeded ~message:"X"
  with
  | Empty_overflow (ContextOverflow { limit = None; _ }) -> true
  | Empty_overflow
      ( ContextOverflow { limit = Some _; _ }
      | RateLimited _
      | Overloaded _
      | ServerError _
      | AuthError _
      | AuthorizationError _
      | PaymentRequired _
      | InvalidRequest _
      | NotFound _
      | InputCapacity _
      | NetworkError _
      | Connect_failed _
      | Timeout _ )
  | Empty_attributed
  | Empty_unattributed _ -> false
;;

(* An unmodeled stop_reason token must stay distinguishable from a recognized
   non-overflow one: folding it into [Empty_attributed] sends the caller to
   provider-unavailability handling, which retries the identical prompt. *)
let%test "verdict_of_empty_completion: unmodeled token is Empty_unattributed" =
  match
    verdict_of_empty_completion
      ~stop_reason:(Types.Unknown "provider_specific_overflow")
      ~message:"X"
  with
  | Empty_unattributed { token = "provider_specific_overflow" } -> true
  | Empty_unattributed _ | Empty_overflow _ | Empty_attributed -> false
;;

(* Guard against over-classification: a recognized non-overflow stop_reason must
   not be promoted into the unattributed (fail-loud) arm. *)
let%test "verdict_of_empty_completion: recognized non-overflow is Empty_attributed" =
  List.for_all
    (fun stop_reason ->
       match verdict_of_empty_completion ~stop_reason ~message:"X" with
       | Empty_attributed -> true
       | Empty_overflow _ | Empty_unattributed _ -> false)
    [ Types.EndTurn
    ; Types.StopToolUse
    ; Types.MaxTokens
    ; Types.StopSequence
    ; Types.Refusal
    ; Types.ContentFilter
    ; Types.RepetitionTruncation
    ; Types.PauseTurn
    ; Types.Compaction
    ; Types.UnmatchedToolCalls
    ]
;;

(** Extract a human-readable error message from a provider error body.
    Error prose remains diagnostic data only and is never classified. *)
let extract_error_message = Provider_wire_boundary.extract_error_message

let usable_retry_after = Provider_wire_boundary.usable_retry_after

type structured_refusal =
  | Structured_context_overflow of
      { message : string
      ; limit : int option
      }
  | Structured_account_quota of
      { message : string
      ; retry_after : float option
      }

(* Machine-readable structured provider error signals parsed from JSON error
   fields by {!Provider_wire_boundary}. Re-exported here so existing callers
   keep a single unified type. *)
type error_signals = Provider_wire_boundary.error_signals =
  { codes : string list
  ; types : string list
  ; statuses : string list
  ; detail_reasons : string list
  ; messages : string list
  ; n_ctx : int option
  ; quota_resets_at : float option
  }

let empty_signals = Provider_wire_boundary.empty_signals
let merge_signals = Provider_wire_boundary.merge_signals
let message_of_signals = Provider_wire_boundary.message_of_signals
let retry_after_of_json = Provider_wire_boundary.retry_after_of_json
let resolve_retry_after = Provider_wire_boundary.resolve_retry_after
let http_status_of_json = Provider_wire_boundary.http_status_of_json
let signals_of_json = Provider_wire_boundary.signals_of_json
let http_signals_of_body = Provider_wire_boundary.http_signals_of_body

(* The GLM codec interprets Z.AI numeric codes through
   [Complete_common.provider_refusal] before the common HTTP classifier runs.
   All vendor wire code/type/reason tables live in [vendor_errors.toml] via
   {!Vendor_error_catalog}. *)
let http_signals_indicate_context_overflow (s : error_signals) =
  List.exists Vendor_error_catalog.is_http_context_overflow_code s.codes
  || List.exists Vendor_error_catalog.is_http_context_overflow_type s.types
  || List.exists Vendor_error_catalog.is_http_context_overflow_reason s.detail_reasons
;;

let http_signals_indicate_account_quota (s : error_signals) =
  List.exists Vendor_error_catalog.is_http_quota_code s.codes
  || List.exists Vendor_error_catalog.is_http_quota_type s.types
  || List.exists Vendor_error_catalog.is_http_quota_reason s.detail_reasons
;;

let signals_indicate_context_overflow (s : error_signals) =
  List.exists Vendor_error_catalog.is_structured_context_overflow_code s.codes
  || List.exists Vendor_error_catalog.is_structured_context_overflow_type s.types
  || List.exists Vendor_error_catalog.is_structured_context_overflow_code s.statuses
  || List.exists Vendor_error_catalog.is_structured_context_overflow_reason s.statuses
  || List.exists Vendor_error_catalog.is_structured_context_overflow_reason s.detail_reasons
;;

let signals_indicate_account_quota (s : error_signals) =
  Option.is_some s.quota_resets_at
  || List.exists Vendor_error_catalog.is_structured_quota_code s.codes
  || List.exists Vendor_error_catalog.is_structured_quota_type s.types
  || List.exists Vendor_error_catalog.is_structured_quota_code s.statuses
  || List.exists Vendor_error_catalog.is_structured_quota_reason s.statuses
  || List.exists Vendor_error_catalog.is_structured_quota_reason s.detail_reasons
;;

let signals_indicate_rate_limit (s : error_signals) =
  List.exists Vendor_error_catalog.is_structured_rate_limit_token s.codes
  || List.exists Vendor_error_catalog.is_structured_rate_limit_token s.types
  || List.exists Vendor_error_catalog.is_structured_rate_limit_token s.statuses
  || List.exists Vendor_error_catalog.is_structured_rate_limit_token s.detail_reasons
;;

let signals_indicate_auth_error (s : error_signals) =
  List.exists Vendor_error_catalog.is_structured_auth_token s.codes
  || List.exists Vendor_error_catalog.is_structured_auth_token s.types
  || List.exists Vendor_error_catalog.is_structured_auth_token s.statuses
  || List.exists Vendor_error_catalog.is_structured_auth_token s.detail_reasons
;;

let signals_indicate_authorization_error (s : error_signals) =
  List.exists Vendor_error_catalog.is_structured_authorization_token s.codes
  || List.exists Vendor_error_catalog.is_structured_authorization_token s.types
  || List.exists Vendor_error_catalog.is_structured_authorization_token s.statuses
  || List.exists Vendor_error_catalog.is_structured_authorization_token s.detail_reasons
;;

let signals_indicate_provider_unavailable (s : error_signals) =
  List.exists Vendor_error_catalog.is_structured_unavailable_token s.codes
  || List.exists Vendor_error_catalog.is_structured_unavailable_token s.types
  || List.exists Vendor_error_catalog.is_structured_unavailable_token s.statuses
  || List.exists Vendor_error_catalog.is_structured_unavailable_token s.detail_reasons
;;

let structured_refusal_of_signals_with
      ~indicates_overflow
      ~indicates_quota
      ~retry_after
      ~status
      ~message
      (signals : error_signals)
  : structured_refusal option
  =
  match status with
  | 400 | 422 ->
    if indicates_overflow signals
    then Some (Structured_context_overflow { message; limit = signals.n_ctx })
    else if indicates_quota signals
    then Some (Structured_account_quota { message; retry_after })
    else None
  | 402 -> Some (Structured_account_quota { message; retry_after })
  | 403 ->
    (* Require an explicit structured quota/billing signal on 403; a WAF/CDN
       403 carrying only Retry-After stays AuthorizationError until a provider
       usage-window read confirms the account budget is spent. *)
    if indicates_quota signals
    then Some (Structured_account_quota { message; retry_after })
    else None
  | 429 ->
    if indicates_quota signals
    then Some (Structured_account_quota { message; retry_after })
    else None
  | _ -> None
;;

let structured_refusal_of_signals ~retry_after ~status ~message (signals : error_signals)
  : structured_refusal option
  =
  structured_refusal_of_signals_with
    ~indicates_overflow:signals_indicate_context_overflow
    ~indicates_quota:signals_indicate_account_quota
    ~retry_after
    ~status
    ~message
    signals
;;

let structured_refusal_of_json ?retry_after ~status (json : Yojson.Safe.t)
  : structured_refusal option
  =
  let signals = signals_of_json json in
  let effective_retry =
    match retry_after_of_json json with
    | Some _ as from_json -> from_json
    | None -> Option.bind retry_after usable_retry_after
  in
  let message = message_of_signals signals in
  structured_refusal_of_signals ~retry_after:effective_retry ~status ~message signals
;;

let classify_structured_refusal ~retry_after_header ~status ~body : structured_refusal option =
  let message = extract_error_message body in
  let signals = http_signals_of_body body in
  let retry_after = resolve_retry_after ~body ~header:retry_after_header in
  structured_refusal_of_signals_with
    ~indicates_overflow:http_signals_indicate_context_overflow
    ~indicates_quota:http_signals_indicate_account_quota
    ~retry_after
    ~status
    ~message
    signals
;;

type signal_refusal =
  | Signal_context_overflow of
      { message : string
      ; limit : int option
      }
  | Signal_request_body_too_large of { message : string }
  | Signal_hard_quota of
      { message : string
      ; retry_after : float option
      ; resets_at : float option
      }
  | Signal_rate_limited of
      { message : string
      ; retry_after : float option
      }
  | Signal_auth_error of { message : string }
  | Signal_authorization_error of { message : string }
  | Signal_provider_unavailable of { message : string }

let refusal_http_status_opt = function
  | Some s when s >= 400 && s <= 599 -> Some s
  | Some _ | None -> None
;;

let classify_structured_signals
      ?http_status
      ?retry_after
      ?(fallback_message = "")
      (signals : error_signals)
  : signal_refusal option
  =
  let retry_after = Option.bind retry_after usable_retry_after in
  let message = message_of_signals ~fallback_message signals in
  let resets_at = signals.quota_resets_at in
  let classify_non_quota_overflow_fields () =
    if signals_indicate_rate_limit signals
    then Some (Signal_rate_limited { message; retry_after })
    else if signals_indicate_auth_error signals
    then Some (Signal_auth_error { message })
    else if signals_indicate_authorization_error signals
    then Some (Signal_authorization_error { message })
    else if signals_indicate_provider_unavailable signals
    then Some (Signal_provider_unavailable { message })
    else None
  in
  let classify_by_fields () =
    if signals_indicate_account_quota signals
    then Some (Signal_hard_quota { message; retry_after; resets_at })
    else if signals_indicate_context_overflow signals
    then Some (Signal_context_overflow { message; limit = signals.n_ctx })
    else classify_non_quota_overflow_fields ()
  in
  match refusal_http_status_opt http_status with
  | Some 402 -> Some (Signal_hard_quota { message; retry_after; resets_at })
  | Some 401 -> Some (Signal_auth_error { message })
  | Some 403 ->
    if signals_indicate_account_quota signals
    then Some (Signal_hard_quota { message; retry_after; resets_at })
    else Some (Signal_authorization_error { message })
  | Some 429 ->
    if signals_indicate_account_quota signals
    then Some (Signal_hard_quota { message; retry_after; resets_at })
    else Some (Signal_rate_limited { message; retry_after })
  | Some 413 -> Some (Signal_request_body_too_large { message })
  | Some (400 | 422 as status) ->
    (match structured_refusal_of_signals ~retry_after ~status ~message signals with
     | Some (Structured_context_overflow { message; limit }) ->
       Some (Signal_context_overflow { message; limit })
     | Some (Structured_account_quota { message; retry_after }) ->
       Some (Signal_hard_quota { message; retry_after; resets_at })
     | None -> classify_non_quota_overflow_fields ())
  | Some status ->
    (match server_status_class_of_code status with
     | Some (Overloaded_status | Server_error_status) ->
       Some (Signal_provider_unavailable { message })
     | None -> classify_by_fields ())
  | None -> classify_by_fields ()
;;

let classify_structured_json
      ?http_status
      ?retry_after
      ?fallback_message
      (json : Yojson.Safe.t)
  : signal_refusal option
  =
  (* An ACP data array can split the status, provider refusal, and retry
     evidence into separate objects. Classify the covered fields together. *)
  let objects =
    match json with
    | `List items -> List.take 8 items
    | (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) as other ->
      [ other ]
  in
  let signals =
    List.fold_left
      (fun acc obj -> merge_signals acc (signals_of_json obj))
      empty_signals
      objects
  in
  let effective_status =
    match refusal_http_status_opt http_status with
    | Some _ as status -> status
    | None -> List.find_map http_status_of_json objects
  in
  let effective_retry =
    match List.find_map retry_after_of_json objects with
    | Some _ as retry -> retry
    | None -> Option.bind retry_after usable_retry_after
  in
  classify_structured_signals
    ?http_status:effective_status
    ?retry_after:effective_retry
    ?fallback_message
    signals
;;

let classify_embedded_json ?http_status ?retry_after (text : string)
  : signal_refusal option
  =
  Provider_wire_boundary.classify_embedded_json_with
    ~classify:(fun ~fallback_message json ->
      classify_structured_json ?http_status ?retry_after ~fallback_message json)
    text
;;

let http_status_of_machine_tokens = Provider_wire_boundary.http_status_of_machine_tokens

let classify_machine_tokens ?http_status ?retry_after (text : string)
  : signal_refusal option
  =
  let trimmed = String.trim text in
  let tokens = Provider_wire_boundary.extract_ascii_tokens trimmed in
  let effective_status =
    match refusal_http_status_opt http_status with
    | Some _ as s -> s
    | None ->
      Provider_wire_boundary.explicit_http_refusal_status_in_tokens trimmed tokens
  in
  let signals = Provider_wire_boundary.signals_of_machine_tokens trimmed tokens in
  classify_structured_signals
    ?http_status:effective_status
    ?retry_after
    ~fallback_message:trimmed
    signals
;;

let signal_retry_after_opt = function
  | Signal_hard_quota { retry_after; _ } | Signal_rate_limited { retry_after; _ } ->
    retry_after
  | Signal_context_overflow _
  | Signal_request_body_too_large _
  | Signal_auth_error _
  | Signal_authorization_error _
  | Signal_provider_unavailable _ -> None
;;

let signal_resets_at_opt = function
  | Signal_hard_quota { resets_at; _ } -> resets_at
  | Signal_rate_limited _
  | Signal_context_overflow _
  | Signal_request_body_too_large _
  | Signal_auth_error _
  | Signal_authorization_error _
  | Signal_provider_unavailable _ -> None
;;

let signal_message_of = function
  | Signal_context_overflow { message; _ }
  | Signal_request_body_too_large { message }
  | Signal_hard_quota { message; _ }
  | Signal_rate_limited { message; _ }
  | Signal_auth_error { message }
  | Signal_authorization_error { message }
  | Signal_provider_unavailable { message } -> message
;;

let signal_is_hard_quota = function
  | Some (Signal_hard_quota _) -> true
  | Some
      ( Signal_context_overflow _
      | Signal_request_body_too_large _
      | Signal_rate_limited _
      | Signal_auth_error _
      | Signal_authorization_error _
      | Signal_provider_unavailable _ )
  | None -> false
;;

let first_some_opt items = List.find_map Fun.id items

let classify_text ?http_status ?retry_after (text : string) : signal_refusal option =
  let trimmed = String.trim text in
  if trimmed = ""
  then None
  else (
    let tokens = Provider_wire_boundary.extract_ascii_tokens trimmed in
    let caller_status = refusal_http_status_opt http_status in
    let token_status =
      Provider_wire_boundary.explicit_http_refusal_status_in_tokens trimmed tokens
    in
    let effective_status = first_some_opt [ caller_status; token_status ] in
    let caller_retry = Option.bind retry_after usable_retry_after in
    (* Extract pure embedded JSON and pure machine-token signals without forcing
       caller/token HTTP status yet so an unrelated leading JSON object (e.g.
       {"requestId":"x"}) cannot prematurely short-circuit a later quota signal. *)
    let json_signal = classify_embedded_json ?retry_after:caller_retry trimmed in
    let token_signals = Provider_wire_boundary.signals_of_machine_tokens trimmed tokens in
    let token_signal =
      classify_structured_signals
        ?retry_after:caller_retry
        ~fallback_message:trimmed
        token_signals
    in
    let best_retry =
      first_some_opt
        [ Option.bind json_signal signal_retry_after_opt
        ; caller_retry
        ; Option.bind token_signal signal_retry_after_opt
        ]
    in
    (* Machine tokens in a text date nothing; only its JSON can. *)
    let resets_at = Option.bind json_signal signal_resets_at_opt in
    let best_message =
      match json_signal with
      | Some s ->
        let m = signal_message_of s in
        if String.trim m <> "" then m else trimmed
      | None -> trimmed
    in
    let has_hard_quota =
      signal_is_hard_quota json_signal || signal_is_hard_quota token_signal
    in
    let merge_statusless () =
      match json_signal with
      | Some (Signal_hard_quota { message; _ }) ->
        Some (Signal_hard_quota { message; retry_after = best_retry; resets_at })
      | Some
          ( Signal_context_overflow _
          | Signal_request_body_too_large _
          | Signal_rate_limited _
          | Signal_auth_error _
          | Signal_authorization_error _
          | Signal_provider_unavailable _ ) ->
        if signal_is_hard_quota token_signal
        then Some (Signal_hard_quota { message = best_message; retry_after = best_retry; resets_at })
        else json_signal
      | None ->
        (match token_signal with
         | Some (Signal_hard_quota { message; _ }) ->
           Some (Signal_hard_quota { message; retry_after = best_retry; resets_at })
         | Some (Signal_rate_limited { message; _ }) ->
           Some (Signal_rate_limited { message; retry_after = best_retry })
         | Some
             ( Signal_context_overflow _
             | Signal_request_body_too_large _
             | Signal_auth_error _
             | Signal_authorization_error _
             | Signal_provider_unavailable _ ) as s -> s
         | None -> None)
    in
    match effective_status with
    | Some 402 ->
      Some (Signal_hard_quota { message = best_message; retry_after = best_retry; resets_at })
    | Some 401 -> Some (Signal_auth_error { message = best_message })
    | Some 403 ->
      if has_hard_quota
      then Some (Signal_hard_quota { message = best_message; retry_after = best_retry; resets_at })
      else Some (Signal_authorization_error { message = best_message })
    | Some 429 ->
      if has_hard_quota
      then Some (Signal_hard_quota { message = best_message; retry_after = best_retry; resets_at })
      else Some (Signal_rate_limited { message = best_message; retry_after = best_retry })
    | Some 413 -> Some (Signal_request_body_too_large { message = best_message })
    | Some (400 | 422 as status) ->
      (match classify_embedded_json ~http_status:status ?retry_after:best_retry trimmed with
       | Some _ as s -> s
       | None ->
         classify_structured_signals
           ~http_status:status
           ?retry_after:best_retry
           ~fallback_message:trimmed
           token_signals)
    | Some status ->
      (match server_status_class_of_code status with
       | Some (Overloaded_status | Server_error_status) ->
         Some (Signal_provider_unavailable { message = best_message })
       | None -> merge_statusless ())
    | None -> merge_statusless ())
;;

(* [body] is read only for its JSON fields; [message] is what the record
   shows. *)
let classify_status ~retry_after_header ~status ~body ~message : api_error =
  match status with
  | 401 -> AuthError { message }
  | 402 ->
    let retry_after = resolve_retry_after ~body ~header:retry_after_header in
    PaymentRequired { status; retry_after; message }
  | 403 ->
    (match classify_structured_refusal ~retry_after_header ~status ~body with
     | Some (Structured_account_quota { message; retry_after }) ->
       PaymentRequired { status; retry_after; message }
     | Some (Structured_context_overflow _) | None -> AuthorizationError { message })
  | 400 | 422 ->
    (match classify_structured_refusal ~retry_after_header ~status ~body with
     | Some (Structured_context_overflow { message; limit }) ->
       ContextOverflow { message; limit }
     | Some (Structured_account_quota { message; retry_after }) ->
       PaymentRequired { status; retry_after; message }
     | None -> InvalidRequest { message; reason = Unknown_invalid_request })
  | 413 ->
    (* HTTP 413 states the refusal cause in the status line: the payload was too
       large. Leaving it in the catch-all below would report a status without
       that cause, which a consumer cannot read as a size it can reduce. The response carries a status,
       not a bound, and none is fabricated. This repository already reads 413 as its own case when attributing
       a failure (provider_failure_attribution.ml, 400 | 413 | 422 -> Attempt_local);
       classification was the asymmetric half. *)
    InvalidRequest { message; reason = Request_body_refused_by_provider { status } }
  | 429 ->
    let retry_after = resolve_retry_after ~body ~header:retry_after_header in
    RateLimited { retry_after; message }
  | 404 -> NotFound { message }
  | status ->
    (match server_status_class_of_code status with
     | Some Overloaded_status -> Overloaded { message }
     | Some Server_error_status -> ServerError { status; message }
     | None ->
       (* A status no arm above names (3xx, 405, 408, 409, ...) is not a 400
          or 422 refusal of the request, and filing it as one let a consumer
          read it as a defect in what it sent. It keeps its own reason and the
          status it came with. *)
       InvalidRequest { message; reason = Unclassified_status { status } })
;;

(** Classify HTTP status + body into structured api_error *)
let classify_error ~retry_after_header ~status ~body : api_error =
  classify_status ~retry_after_header ~status ~body ~message:(extract_error_message body)
;;

(* The refusal a transport reports, classified. A body that arrived is
   classified from what it says; a body the caller's own window closed on
   before it arrived is classified from the status alone, as a refusal whose
   cause is unread -- reading an absent body as an empty one would file it
   as a cause the provider named. A body that arrived as a media type other
   than JSON was not kept: it is classified from the status alone, as any
   body with no JSON fields is, and the record names its media type and
   length instead of its text. *)
let classify_refusal ~retry_after_header ~status ~(body : Http_client.refusal_body) : api_error =
  match body with
  | Http_client.Received body -> classify_error ~retry_after_header ~status ~body
  | Http_client.Received_not_json _ ->
    classify_status
      ~retry_after_header
      ~status
      ~body:""
      ~message:(Printf.sprintf "HTTP %d: %s" status (Http_client.refusal_body_text body))
  | Http_client.Not_received_in_window ->
    InvalidRequest
      { message =
          Printf.sprintf
            "HTTP %d; the refusal body did not arrive before the caller's window closed"
            status
      ; reason = Refusal_body_not_received
      }
;;

[@@@coverage off]

let%test "extract_error_message: nested error.message (Openai shape)" =
  extract_error_message {|{"error":{"message":"invalid tool schema","code":400}}|}
  = "invalid tool schema"
;;

let%test "extract_error_message: flat error string (Ollama/llama.cpp shape)" =
  extract_error_message
    {|{"error":"Value looks like object, but can't find closing '}' symbol"}|}
  = "Value looks like object, but can't find closing '}' symbol"
;;

let%test "extract_error_message: ZAI Glm quota shape with string code" =
  extract_error_message
    {|{"error":{"code":"1113","message":"Insufficient balance or no resource package. Please recharge."}}|}
  = "Insufficient balance or no resource package. Please recharge."
;;

let%test "extract_error_message: a blank message falls back to the body" =
  extract_error_message {|{"error":""}|} = {|{"error":""}|}
  && extract_error_message {|{"error":{"message":"  "}}|} = {|{"error":{"message":"  "}}|}
;;

let%test "extract_error_message: malformed body falls back to prefix" =
  let result = extract_error_message "not json at all" in
  result = "not json at all"
;;

let%test "is_retryable: flat Ollama provider prose is not retryable" =
  (* Before the extract_error_message fix, Ollama's flat-string error
     body was returned verbatim as the full JSON blob. The extracted message
     is still provider prose, so raw HTTP classification must not infer a typed
     parser-boundary reason from it. *)
  let body = {|{"error":"Value looks like object, but can't find closing '}' symbol"}|} in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } as err ->
    not (is_retryable err)
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      } -> false
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "HTTP 400 prose does not synthesize ContextOverflow" =
  let body =
    {|{"error":{"message":"request exceeds the available context size (8192)"}}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | ContextOverflow _
  | InputCapacity _
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "HTTP 400 prompt-too-long report without ref stays Unknown InvalidRequest" =
  let body =
    {|{"error":"prompt too long; exceeded max context length by 62887 tokens"}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | ContextOverflow _
  | InputCapacity _
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "HTTP 400 prompt-too-long report with UUID ref stays unknown" =
  let body =
    {|{"error":"prompt too long; exceeded max context length by 62887 tokens (ref: 1630a4a4-998f-400a-9d54-2d87537e0c03)"}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "measured Ollama HTTP 400 prose stays unknown" =
  let body =
    {|{"error":"The prompt is too long: 1400014, model maximum context length: 1048576 (ref: 8519ccf3-5d45-4686-9ac1-64d159f75ec1)"}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "nested HTTP 400 prompt-too-long prose stays Unknown InvalidRequest" =
  let body =
    {|{"error":{"message":"prompt too long; exceeded max context length by 62887 tokens (ref: 1630a4a4-998f-400a-9d54-2d87537e0c03)"}}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | ContextOverflow _
  | InputCapacity _
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "HTTP 400 prompt-too-long report requires an ASCII token count" =
  let body =
    {|{"error":"prompt too long; exceeded max context length by many tokens (ref: 1630a4a4-998f-400a-9d54-2d87537e0c03)"}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | ContextOverflow _
  | InputCapacity _
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "HTTP 400 prompt-too-long report rejects unrelated suffixes" =
  let body =
    {|{"error":"prompt too long; exceeded max context length by 62887 tokens; retry"}|}
  in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | ContextOverflow _
  | InputCapacity _
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "HTTP 422 prompt-too-long report stays Unknown InvalidRequest" =
  let body =
    {|{"error":"prompt too long; exceeded max context length by 62887 tokens (ref: 1630a4a4-998f-400a-9d54-2d87537e0c03)"}|}
  in
  match classify_error ~retry_after_header:None ~status:422 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      }
  | ContextOverflow _
  | InputCapacity _
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "classify_error returns Unknown InvalidRequest for non-overflow 400" =
  let body = {|{"error":{"message":"bad tool schema"}}|} in
  match classify_error ~retry_after_header:None ~status:400 ~body with
  | InvalidRequest { reason = Unknown_invalid_request; _ } -> true
  | InvalidRequest
      { reason =
          Json_parse_error | Attempt_rejected
          | Request_body_refused_by_provider _ | Refusal_body_not_received
          | Unclassified_status _
      ; _
      } -> false
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "ContextOverflow is not retryable" =
  not (is_retryable (ContextOverflow { message = "overflow"; limit = Some 8192 }))
;;

let%test "InvalidRequest with malformed JSON is retryable (closing)" =
  is_retryable
    (InvalidRequest
       { message = "Value looks like object, but can't find closing '}' symbol"
       ; reason = Json_parse_error
       })
;;

let%test "InvalidRequest with malformed JSON is retryable (can't find)" =
  is_retryable
    (InvalidRequest { message = "Can't find end of string"; reason = Json_parse_error })
;;

let%test "InvalidRequest with malformed JSON is retryable (unexpected)" =
  is_retryable
    (InvalidRequest
       { message = "Unexpected character in JSON"; reason = Json_parse_error })
;;

let%test "InvalidRequest with parse error is retryable" =
  is_retryable
    (InvalidRequest { message = "Parse error at position 42"; reason = Json_parse_error })
;;

let%test "InvalidRequest with generic message is NOT retryable" =
  not
    (is_retryable
       (InvalidRequest { message = "bad tool schema"; reason = Unknown_invalid_request }))
;;

let%test "InvalidRequest with unknown field is NOT retryable" =
  not
    (is_retryable
       (InvalidRequest
          { message = "Unknown field 'foo'"; reason = Unknown_invalid_request }))
;;

let%test "InvalidRequest with uppercase PARSE ERROR is retryable" =
  is_retryable
    (InvalidRequest { message = "PARSE ERROR at position 42"; reason = Json_parse_error })
;;

let%test "InvalidRequest with MixedCase is retryable" =
  is_retryable
    (InvalidRequest
       { message = "Unexpected Character In JSON"; reason = Json_parse_error })
;;

let%test "InvalidRequest with unterminated string is retryable" =
  is_retryable
    (InvalidRequest { message = "Unterminated string literal"; reason = Json_parse_error })
;;

let%test "InvalidRequest with invalid json is retryable" =
  is_retryable
    (InvalidRequest
       { message = "invalid json in tool call arguments"; reason = Json_parse_error })
;;

let%test "InvalidRequest with query parse error is NOT retryable" =
  not
    (is_retryable
       (InvalidRequest
          { message = "parse error in query parameters"
          ; reason = Unknown_invalid_request
          }))
;;

let%test "InvalidRequest can't-find tool is NOT retryable" =
  not
    (is_retryable
       (InvalidRequest
          { message = "Can't find the specified tool"; reason = Unknown_invalid_request }))
;;

let%test "InvalidRequest with empty message is NOT retryable" =
  not (is_retryable (InvalidRequest { message = ""; reason = Unknown_invalid_request }))
;;

let%test "RateLimited retryability does not inspect provider prose" =
  is_retryable
    (RateLimited
       { retry_after = None
       ; message = "Insufficient balance or no resource package. Please recharge."
       })
;;

let%test "classify_error 429 preserves structured retry_after regardless of prose" =
  let body =
    {|{"error":{"retry_after":5.0,"message":"Insufficient balance or no resource package"}}|}
  in
  match classify_error ~retry_after_header:None ~status:429 ~body with
  | RateLimited { retry_after = Some value; _ } -> Float.equal value 5.0
  | RateLimited { retry_after = None; _ }
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "classify_error 429 transient preserves retry_after" =
  let body =
    {|{"error":{"retry_after":3.0,"message":"Too many requests, please slow down"}}|}
  in
  match classify_error ~retry_after_header:None ~status:429 ~body with
  | RateLimited { retry_after = Some ra; _ } -> Float.equal ra 3.0
  | RateLimited { retry_after = None; _ }
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

(* agent_core 429 typed completion (2026-07): incident context — ollama.com
   returned HTTP 429 with a flat-string body (no [error.retry_after]
   field) while carrying a standard [Retry-After] response header. The
   classifier must fall back to the header when the body has nothing, and
   must prefer the body when both are present (provider prose is more
   precise than a generic transport header). *)

let%test "classify_error 429: body retry_after wins over header" =
  let body = {|{"error":{"retry_after":5.0,"message":"slow down"}}|} in
  match classify_error ~status:429 ~body ~retry_after_header:(Some 30.0) with
  | RateLimited { retry_after = Some ra; message } ->
    Float.equal ra 5.0 && String.equal message "slow down"
  | RateLimited { retry_after = None; _ }
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "classify_error 429: header-only (flat provider body) works" =
  let body = {|{"error":"too many concurrent requests"}|} in
  match classify_error ~status:429 ~body ~retry_after_header:(Some 12.0) with
  | RateLimited { retry_after = Some ra; message } ->
    Float.equal ra 12.0 && String.equal message "too many concurrent requests"
  | RateLimited { retry_after = None; _ }
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "classify_error 429: neither body nor header yields None, message preserved" =
  let body = {|{"error":"too many concurrent requests"}|} in
  match classify_error ~retry_after_header:None ~status:429 ~body with
  | RateLimited { retry_after = None; message } ->
    String.equal message "too many concurrent requests"
  | RateLimited { retry_after = Some _; _ }
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | PaymentRequired _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

(* HTTP 402 Payment Required — first-class classification, not the
   Unknown_invalid_request catch-all (see PaymentRequired variant doc). *)
let%test "classify_error 402 maps to PaymentRequired" =
  let body = {|{"error":{"message":"Insufficient Balance"}}|} in
  match classify_error ~retry_after_header:None ~status:402 ~body with
  | PaymentRequired { status; retry_after; message } ->
    status = 402 && Option.is_none retry_after && String.equal message "Insufficient Balance"
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;

let%test "classify_error 402 is not retryable" =
  let body =
    {|{"error":{"message":"Insufficient Balance","type":"insufficient_balance_error"}}|}
  in
  match classify_error ~retry_after_header:None ~status:402 ~body with
  | PaymentRequired _ as err -> not (is_retryable err)
  | RateLimited _
  | Overloaded _
  | ServerError _
  | AuthError _
  | AuthorizationError _
  | InvalidRequest _
  | NotFound _
  | ContextOverflow _
  | InputCapacity _
  | NetworkError _
  | Connect_failed _
  | Timeout _ -> false
;;
