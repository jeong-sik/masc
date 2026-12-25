open Agent_core_test_deps
open Llm_provider
open Retry

let rules =
  [ holds "verdict_of_empty_completion: ContextWindowExceeded is Empty_overflow" (fun () ->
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
      | Empty_unattributed _ -> false)
  (* An unmodeled stop_reason token must stay distinguishable from a recognized
     non-overflow one: folding it into [Empty_attributed] sends the caller to
     provider-unavailability handling, which retries the identical prompt. *)
  ; holds "verdict_of_empty_completion: unmodeled token is Empty_unattributed" (fun () ->
      match
        verdict_of_empty_completion
          ~stop_reason:(Types.Unknown "provider_specific_overflow")
          ~message:"X"
      with
      | Empty_unattributed { token = "provider_specific_overflow" } -> true
      | Empty_unattributed _ | Empty_overflow _ | Empty_attributed -> false)
  (* Guard against over-classification: a recognized non-overflow stop_reason must
     not be promoted into the unattributed (fail-loud) arm. *)
  ; holds "verdict_of_empty_completion: recognized non-overflow is Empty_attributed" (fun () ->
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
        ])
  ; holds "is_retryable: flat Ollama provider prose is not retryable" (fun () ->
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
      | Timeout _ -> false)
  ; holds "HTTP 400 prose does not synthesize ContextOverflow" (fun () ->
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
      | Timeout _ -> false)
  ; holds "HTTP 400 prompt-too-long report without ref stays Unknown InvalidRequest" (fun () ->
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
      | Timeout _ -> false)
  ; holds "HTTP 400 prompt-too-long report with UUID ref stays unknown" (fun () ->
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
      | Timeout _ -> false)
  ; holds "measured Ollama HTTP 400 prose stays unknown" (fun () ->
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
      | Timeout _ -> false)
  ; holds "nested HTTP 400 prompt-too-long prose stays Unknown InvalidRequest" (fun () ->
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
      | Timeout _ -> false)
  ; holds "HTTP 400 prompt-too-long report requires an ASCII token count" (fun () ->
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
      | Timeout _ -> false)
  ; holds "HTTP 400 prompt-too-long report rejects unrelated suffixes" (fun () ->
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
      | Timeout _ -> false)
  ; holds "HTTP 422 prompt-too-long report stays Unknown InvalidRequest" (fun () ->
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
      | Timeout _ -> false)
  ; holds "classify_error returns Unknown InvalidRequest for non-overflow 400" (fun () ->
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
      | Timeout _ -> false)
  ; holds "ContextOverflow is not retryable" (fun () ->
      not (is_retryable (ContextOverflow { message = "overflow"; limit = Some 8192 })))
  ; holds "InvalidRequest with malformed JSON is retryable (closing)" (fun () ->
      is_retryable
        (InvalidRequest
           { message = "Value looks like object, but can't find closing '}' symbol"
           ; reason = Json_parse_error
           }))
  ; holds "InvalidRequest with malformed JSON is retryable (can't find)" (fun () ->
      is_retryable
        (InvalidRequest { message = "Can't find end of string"; reason = Json_parse_error }))
  ; holds "InvalidRequest with malformed JSON is retryable (unexpected)" (fun () ->
      is_retryable
        (InvalidRequest
           { message = "Unexpected character in JSON"; reason = Json_parse_error }))
  ; holds "InvalidRequest with parse error is retryable" (fun () ->
      is_retryable
        (InvalidRequest { message = "Parse error at position 42"; reason = Json_parse_error }))
  ; holds "InvalidRequest with generic message is NOT retryable" (fun () ->
      not
        (is_retryable
           (InvalidRequest { message = "bad tool schema"; reason = Unknown_invalid_request })))
  ; holds "InvalidRequest with unknown field is NOT retryable" (fun () ->
      not
        (is_retryable
           (InvalidRequest
              { message = "Unknown field 'foo'"; reason = Unknown_invalid_request })))
  ; holds "InvalidRequest with uppercase PARSE ERROR is retryable" (fun () ->
      is_retryable
        (InvalidRequest { message = "PARSE ERROR at position 42"; reason = Json_parse_error }))
  ; holds "InvalidRequest with MixedCase is retryable" (fun () ->
      is_retryable
        (InvalidRequest
           { message = "Unexpected Character In JSON"; reason = Json_parse_error }))
  ; holds "InvalidRequest with unterminated string is retryable" (fun () ->
      is_retryable
        (InvalidRequest { message = "Unterminated string literal"; reason = Json_parse_error }))
  ; holds "InvalidRequest with invalid json is retryable" (fun () ->
      is_retryable
        (InvalidRequest
           { message = "invalid json in tool call arguments"; reason = Json_parse_error }))
  ; holds "InvalidRequest with query parse error is NOT retryable" (fun () ->
      not
        (is_retryable
           (InvalidRequest
              { message = "parse error in query parameters"
              ; reason = Unknown_invalid_request
              })))
  ; holds "InvalidRequest can't-find tool is NOT retryable" (fun () ->
      not
        (is_retryable
           (InvalidRequest
              { message = "Can't find the specified tool"; reason = Unknown_invalid_request })))
  ; holds "InvalidRequest with empty message is NOT retryable" (fun () ->
      not (is_retryable (InvalidRequest { message = ""; reason = Unknown_invalid_request })))
  ; holds "RateLimited retryability does not inspect provider prose" (fun () ->
      is_retryable
        (RateLimited
           { retry_after = None
           ; message = "Insufficient balance or no resource package. Please recharge."
           }))
  ; holds "classify_error 429 preserves structured retry_after regardless of prose" (fun () ->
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
      | Timeout _ -> false)
  ; holds "classify_error 429 transient preserves retry_after" (fun () ->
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
      | Timeout _ -> false)
  (* agent_core 429 typed completion (2026-07): incident context — ollama.com
     returned HTTP 429 with a flat-string body (no [error.retry_after]
     field) while carrying a standard [Retry-After] response header. The
     classifier must fall back to the header when the body has nothing, and
     must prefer the body when both are present (provider prose is more
     precise than a generic transport header). *)
  ; holds "classify_error 429: body retry_after wins over header" (fun () ->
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
      | Timeout _ -> false)
  ; holds "classify_error 429: header-only (flat provider body) works" (fun () ->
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
      | Timeout _ -> false)
  ; holds "classify_error 429: neither body nor header yields None, message preserved" (fun () ->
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
      | Timeout _ -> false)
  (* HTTP 402 Payment Required — first-class classification, not the
     Unknown_invalid_request catch-all (see PaymentRequired variant doc). *)
  ; holds "classify_error 402 maps to PaymentRequired" (fun () ->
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
      | Timeout _ -> false)
  ; holds "classify_error 402 is not retryable" (fun () ->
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
      | Timeout _ -> false)
  ]
;;

let suites = [ "retry", rules ]
