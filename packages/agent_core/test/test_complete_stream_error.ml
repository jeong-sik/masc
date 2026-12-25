open Agent_core_test_deps
open Llm_provider
open Complete_stream_error

let maps_to_sse_wire_failure ~expected_kind stream_error =
  match http_error_of_stream_error stream_error with
  | Http_error.ProviderFailure
      { kind = Http_error.Provider_wire_error { format = Http_error.Sse; kind }; _ } ->
    kind = expected_kind
  | Http_error.HttpError _
  | Http_error.NetworkError _ | Http_error.Connect_failed _
  | Http_error.TimeoutError _
  | Http_error.AcceptRejected _
  | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure
      { kind =
          ( Http_error.Capacity_exhausted _
          | Http_error.Hard_quota _
          | Http_error.Capability_mismatch _
          | Http_error.Cli_policy_invalid _
          | Http_error.Cli_startup_failed _
          | Http_error.Provider_parse_error _
          | Http_error.Provider_reported_error _
          | Http_error.Provider_interrupted
          | Http_error.Response_body_too_large _
          | Http_error.Empty_completion _
          | Http_error.Context_overflow _
          | Http_error.Unknown_provider_failure _ )
      ; _
      }
  | Http_error.ProviderFailure
      { kind =
          Http_error.Provider_wire_error
            { format = Http_error.Ndjson
            ; kind =
                ( Http_error.Malformed_payload
                | Http_error.Unknown_event
                | Http_error.Incomplete_stream
                | Http_error.Oversized_payload )
            }
      ; _
      } -> false
;;

let rules =
  [ holds "terminal labels name the wire format the failure carries" (fun () ->
      String.equal (wire_error_terminal_label Http_error.Ndjson) "ndjson_wire_error"
      && String.equal (wire_error_terminal_label Http_error.Sse) "sse_wire_error")
  ; holds "oversized payload remains a typed wire fact" (fun () ->
      match
        http_error_of_oversized_payload
          ~wire_format:Http_error.Ndjson
          ~actual_bytes:(Some 11)
          ~limit_bytes:10
      with
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Ndjson; kind = Http_error.Oversized_payload }
          ; message = "NDJSON payload of 11 bytes exceeded the 10 byte limit"
          } -> true
      | Http_error.HttpError _
      | Http_error.NetworkError _ | Http_error.Connect_failed _
      | Http_error.TimeoutError _
      | Http_error.AcceptRejected _
      | Http_error.ProviderTerminal _
      | Http_error.ProviderFailure
          { kind =
              ( Http_error.Capacity_exhausted _
              | Http_error.Hard_quota _
              | Http_error.Capability_mismatch _
              | Http_error.Cli_policy_invalid _
              | Http_error.Cli_startup_failed _
              | Http_error.Provider_parse_error _
              | Http_error.Provider_reported_error _
              | Http_error.Provider_interrupted
              | Http_error.Response_body_too_large _
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; _
          }
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Sse | Http_error.Ndjson
                ; kind =
                    ( Http_error.Malformed_payload
                    | Http_error.Unknown_event
                    | Http_error.Incomplete_stream
                    | Http_error.Oversized_payload )
                }
          ; _
          } -> false)
  (* A choice that finished with [error] and carried no error object: nothing
     declares a type or a status, so the failure says the generation was
     interrupted rather than reporting an envelope that never arrived. *)
  ; holds "an errored choice with no object reads as an interrupted generation" (fun () ->
      match
        Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
          {|{"id":"c","choices":[{"index":0,"delta":{"content":"partial"},"finish_reason":"error"}]}|}
      with
      | Openai_wire.Openai_provider_error { message; error_type; provider_status; report; raw } ->
        report = Types.Unstated_errored_choice
        &&
        (match
           http_error_of_stream_error
             (Types.Stream_provider_error
                { message; error_type; provider_status; report; raw })
         with
         (* The kind is the fact under test. The message is display text built by
            the same printf as its siblings, and the wire-format test below covers
            that shape. *)
         | Http_error.ProviderFailure { kind = Http_error.Provider_interrupted; message = _ } ->
           true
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
                 | Http_error.Response_body_too_large _
                 | Http_error.Empty_completion _
                 | Http_error.Context_overflow _
                 | Http_error.Unknown_provider_failure _ )
             ; _
             }
         | Http_error.HttpError _
         | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
         | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
      | Openai_wire.Openai_chunk _
      | Openai_wire.Openai_done
      | Openai_wire.Openai_empty
      | Openai_wire.Openai_parse_failed _
      | Openai_wire.Openai_undeclared_reasoning_member _ -> false)
  ; holds "generic stream provider type stays diagnostic" (fun () ->
      match
        http_error_of_stream_error
          (Types.Stream_provider_error
             { message = "provider refused"
             ; error_type = Some "provider_owned_type"
             ; provider_status = None
             ; report = Types.Provider_stated
             ; raw = "{}"
             })
      with
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_reported_error { error_type = Some "provider_owned_type" }
          ; _
          } -> true
      | Http_error.HttpError _
      | Http_error.NetworkError _ | Http_error.Connect_failed _
      | Http_error.TimeoutError _
      | Http_error.AcceptRejected _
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
              | Http_error.Provider_interrupted
              | Http_error.Response_body_too_large _
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; _
          }
      | Http_error.ProviderFailure { kind = Http_error.Provider_reported_error _; _ } -> false)
  (* End to end from the chunk text: a choice-level error that declares 429
     classifies from its own object -- [message] and [retry_after] -- and nothing
     else the chunk carried reaches the refusal body. *)
  ; holds "a choice-level 429 is a rate limit classified from its error object alone" (fun () ->
      let chunk =
        {|{"id":"c","model":"m","choices":[{"index":0,"delta":{"content":"partial answer","tool_calls":[{"index":0,"function":{"arguments":"{\"token\":\"t\"}"}}]},"finish_reason":"error","error":{"code":429,"message":"slow down","retry_after":7.0}}],"usage":{"prompt_tokens":3}}|}
      in
      match
        Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
          chunk
      with
      | Openai_wire.Openai_provider_error { message; error_type; provider_status; report; raw } ->
        (match
           http_error_of_stream_error
             (Types.Stream_provider_error
                { message; error_type; provider_status; report; raw })
         with
         | Http_error.HttpError
             { code = 429; body = Http_error.Received body; retry_after_header = None } ->
           String.equal body {|{"error":{"code":429,"message":"slow down","retry_after":7.0}}|}
           &&
           (match
              Retry.classify_refusal
                ~retry_after_header:None
                ~status:429
                ~body:(Http_error.Received body)
            with
            | Retry.RateLimited { retry_after = Some retry_after; message } ->
              Float.equal retry_after 7.0 && String.equal message "slow down"
            | Retry.RateLimited { retry_after = None; message = _ } | Retry.Overloaded _
            | Retry.ServerError _ | Retry.AuthError _ | Retry.AuthorizationError _
            | Retry.PaymentRequired _ | Retry.InvalidRequest _ | Retry.NotFound _
            | Retry.ContextOverflow _ | Retry.InputCapacity _ | Retry.NetworkError _ | Retry.Connect_failed _ | Retry.Timeout _ -> false)
         | Http_error.HttpError
             { body =
                 ( Http_error.Received _ | Http_error.Received_not_json _
                 | Http_error.Not_received_in_window )
             ; _
             }
         | Http_error.NetworkError _ | Http_error.Connect_failed _
         | Http_error.TimeoutError _
         | Http_error.AcceptRejected _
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
                 | Http_error.Empty_completion _
                 | Http_error.Context_overflow _
                 | Http_error.Unknown_provider_failure _ )
             ; _
             } -> false)
      | Openai_wire.Openai_chunk _
      | Openai_wire.Openai_done
      | Openai_wire.Openai_empty
      | Openai_wire.Openai_parse_failed _
      | Openai_wire.Openai_undeclared_reasoning_member _ -> false)
  ; holds "a top-level 502 is a server error and a 4xx code stays provider-owned" (fun () ->
      let parse code =
        Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning
          (Printf.sprintf
             {|{"id":"c","model":"m","error":{"code":%d,"message":"Provider disconnected","metadata":{"error_type":"provider_unavailable"}},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}|}
             code)
      in
      let http_error = function
        | Openai_wire.Openai_provider_error { message; error_type; provider_status; report; raw } ->
          Some
            (http_error_of_stream_error
               (Types.Stream_provider_error
                  { message; error_type; provider_status; report; raw }))
        | Openai_wire.Openai_chunk _
        | Openai_wire.Openai_done
        | Openai_wire.Openai_empty
        | Openai_wire.Openai_parse_failed _
        | Openai_wire.Openai_undeclared_reasoning_member _ -> None
      in
      (match http_error (parse 502) with
       | Some (Http_error.HttpError { code = 502; body; retry_after_header = None }) ->
         (match Retry.classify_refusal ~retry_after_header:None ~status:502 ~body with
          | Retry.ServerError { status = 502; message } ->
            String.equal message "Provider disconnected"
          | Retry.ServerError _
          | Retry.RateLimited _
          | Retry.Overloaded _
          | Retry.AuthError _
          | Retry.AuthorizationError _
          | Retry.PaymentRequired _
          | Retry.InvalidRequest _
          | Retry.NotFound _
          | Retry.ContextOverflow _
          | Retry.InputCapacity _
          | Retry.NetworkError _ | Retry.Connect_failed _
          | Retry.Timeout _ -> false)
       | None
       | Some
           ( Http_error.HttpError
               { body =
                   ( Http_error.Received _ | Http_error.Received_not_json _
                   | Http_error.Not_received_in_window )
               ; _
               }
           | Http_error.NetworkError _ | Http_error.Connect_failed _
           | Http_error.TimeoutError _
           | Http_error.AcceptRejected _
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
                   | Http_error.Empty_completion _
                   | Http_error.Context_overflow _
                   | Http_error.Unknown_provider_failure _ )
               ; _
               } ) -> false)
      &&
      match http_error (parse 403) with
      | Some
          (Http_error.ProviderFailure
             { kind =
                 Http_error.Provider_reported_error { error_type = Some "provider_unavailable" }
             ; _
             }) -> true
      | None
      | Some
          ( Http_error.HttpError _
          | Http_error.NetworkError _ | Http_error.Connect_failed _
          | Http_error.TimeoutError _
          | Http_error.AcceptRejected _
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
                  | Http_error.Empty_completion _
                  | Http_error.Context_overflow _
                  | Http_error.Unknown_provider_failure _ )
              ; _
              } ) -> false)
  ; holds "provider error diagnostic uses the active wire format" (fun () ->
      match
        http_error_of_stream_error
          ~wire_format:Http_error.Ndjson
          (Types.Stream_provider_error
             { message = "provider refused"
             ; error_type = None
             ; provider_status = None
             ; report = Types.Provider_stated
             ; raw = "{}"
             })
      with
      | Http_error.ProviderFailure { message; _ } ->
        message = "NDJSON stream error: provider refused raw=\"{}\""
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "stream parse failure is malformed wire evidence" (fun () ->
      maps_to_sse_wire_failure
        ~expected_kind:Http_error.Malformed_payload
        (Types.Stream_parse_failed { reason = "bad json"; raw = "x" }))
  ; holds "semantic parse failure uses the active NDJSON wire format" (fun () ->
      match
        http_error_of_stream_error
          ~wire_format:Http_error.Ndjson
          (Types.Stream_parse_failed { reason = "bad shape"; raw = "{}" })
      with
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Ndjson; kind = Http_error.Malformed_payload }
          ; message
          } -> message = "NDJSON parse failed: bad shape raw=\"{}\""
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Ndjson
                ; kind =
                    ( Http_error.Unknown_event
                    | Http_error.Incomplete_stream
                    | Http_error.Oversized_payload )
                }
          ; message = _
          }
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Sse
                ; kind =
                    ( Http_error.Malformed_payload
                    | Http_error.Unknown_event
                    | Http_error.Incomplete_stream
                    | Http_error.Oversized_payload )
                }
          ; message = _
          }
      | Http_error.ProviderFailure
          { kind =
              ( Http_error.Provider_interrupted
              | Http_error.Capacity_exhausted _
              | Http_error.Hard_quota _
              | Http_error.Capability_mismatch _
              | Http_error.Cli_policy_invalid _
              | Http_error.Cli_startup_failed _
              | Http_error.Provider_parse_error _
              | Http_error.Provider_reported_error _
              | Http_error.Response_body_too_large _
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; message = _
          }
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "stream incompleteness remains distinct from malformed payload" (fun () ->
      match
        http_error_of_stream_error
          (Types.Stream_incomplete { reason = "terminal marker missing" })
      with
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Sse; kind = Http_error.Incomplete_stream }
          ; message
          } -> message = "SSE stream incomplete: terminal marker missing"
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Sse
                ; kind =
                    ( Http_error.Malformed_payload
                    | Http_error.Unknown_event
                    | Http_error.Oversized_payload )
                }
          ; message = _
          }
      | Http_error.ProviderFailure
          { kind =
              Http_error.Provider_wire_error
                { format = Http_error.Ndjson
                ; kind =
                    ( Http_error.Malformed_payload
                    | Http_error.Unknown_event
                    | Http_error.Incomplete_stream
                    | Http_error.Oversized_payload )
                }
          ; message = _
          }
      | Http_error.ProviderFailure
          { kind =
              ( Http_error.Provider_interrupted
              | Http_error.Capacity_exhausted _
              | Http_error.Hard_quota _
              | Http_error.Capability_mismatch _
              | Http_error.Cli_policy_invalid _
              | Http_error.Cli_startup_failed _
              | Http_error.Provider_parse_error _
              | Http_error.Provider_reported_error _
              | Http_error.Response_body_too_large _
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; message = _
          }
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "parse failure echoes the offending raw buffer for diagnosis" (fun () ->
      let reason = "malformed_tool_use:index:1:missing_id" in
      let raw = {|{"location":"Tokyo"}{}|} in
      match http_error_of_stream_error (Types.Stream_parse_failed { reason; raw }) with
      | Http_error.ProviderFailure { message; _ } ->
        message = Printf.sprintf "SSE parse failed: %s raw=%S" reason raw
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "parse failure raw excerpt is bounded" (fun () ->
      let reason = "malformed_tool_use:index:0:missing_id" in
      let raw = String.make 1000 'x' in
      match http_error_of_stream_error (Types.Stream_parse_failed { reason; raw }) with
      | Http_error.ProviderFailure { message; _ } ->
        String.length message < String.length raw
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "parse failure redacts authorization values in the echoed raw buffer" (fun () ->
      let reason = "malformed_tool_use:index:0:missing_id" in
      let raw = {|{"auth":"Bearer opaque-token"}{}|} in
      match http_error_of_stream_error (Types.Stream_parse_failed { reason; raw }) with
      | Http_error.ProviderFailure { message; _ } ->
        message
        = Printf.sprintf
            "SSE parse failed: %s raw=%S"
            reason
            {|{"auth":"Bearer [REDACTED]"}{}|}
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "stream unknown event is wire evidence" (fun () ->
      maps_to_sse_wire_failure
        ~expected_kind:Http_error.Unknown_event
        (Types.Stream_unknown_event { event_type = "surprise"; raw = "event: surprise" }))
  ; holds "unsupported content part is a capability mismatch" (fun () ->
      match
        http_error_of_stream_error
          (Types.Stream_unsupported_part
             { provider_kind = Provider_kind.Gemini; part = "executableCode"; raw = "{}" })
      with
      | Http_error.ProviderFailure
          { kind = Http_error.Capability_mismatch { capability = Some capability }; message }
        ->
        capability = "gemini.part.executableCode"
        && message
           = "provider emitted an unsupported content part: gemini.part.executableCode \
          raw=\"{}\""
      | Http_error.ProviderFailure { kind = Http_error.Capability_mismatch { capability = None }; message = _ }
      | Http_error.ProviderFailure
          { kind =
              ( Http_error.Provider_interrupted
              | Http_error.Capacity_exhausted _
              | Http_error.Hard_quota _
              | Http_error.Cli_policy_invalid _
              | Http_error.Cli_startup_failed _
              | Http_error.Provider_parse_error _
              | Http_error.Provider_wire_error _
              | Http_error.Provider_reported_error _
              | Http_error.Response_body_too_large _
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; message = _
          }
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ; holds "unsupported response is a capability mismatch" (fun () ->
      match
        http_error_of_stream_error
          (Types.Stream_unsupported_response
             { provider_kind = Provider_kind.Gemini; response = "candidates"; raw = "{}" })
      with
      | Http_error.ProviderFailure
          { kind = Http_error.Capability_mismatch { capability = Some capability }; message }
        ->
        capability = "gemini.response.candidates"
        && message
           = "provider emitted an unsupported response: gemini.response.candidates raw=\"{}\""
      | Http_error.ProviderFailure { kind = Http_error.Capability_mismatch { capability = None }; message = _ }
      | Http_error.ProviderFailure
          { kind =
              ( Http_error.Provider_interrupted
              | Http_error.Capacity_exhausted _
              | Http_error.Hard_quota _
              | Http_error.Cli_policy_invalid _
              | Http_error.Cli_startup_failed _
              | Http_error.Provider_parse_error _
              | Http_error.Provider_wire_error _
              | Http_error.Provider_reported_error _
              | Http_error.Response_body_too_large _
              | Http_error.Empty_completion _
              | Http_error.Context_overflow _
              | Http_error.Unknown_provider_failure _ )
          ; message = _
          }
      | Http_error.HttpError _ | Http_error.NetworkError _ | Http_error.Connect_failed _ | Http_error.TimeoutError _
      | Http_error.AcceptRejected _ | Http_error.ProviderTerminal _ -> false)
  ]
;;

let suites = [ "complete_stream_error", rules ]
