(** Typed stream-error projection at the HTTP boundary. *)

(* An offending payload echoed into a parse-failure message goes through
   [Secret_redactor.redacted_excerpt] first. Tool arguments can carry
   credentials (Bearer tokens, API keys, URL userinfo), and the excerpt redacts
   before it bounds. *)

type refused_frame = Complete_stream_diagnostic.refused_frame =
  { wire_format : Http_error.provider_wire_format
  ; reason : string
  ; raw : string
  }

type projection =
  { error : Http_error.http_error
  ; diagnostic : refused_frame option
  }

let event_of_failure : Types.stream_error -> Types.sse_event = function
  | Stream_provider_error { message; error_type; provider_status; report; raw } ->
    SSEError { message; error_type; provider_status; report; raw }
  | Stream_parse_failed { reason; raw } -> SSEParseFailed { reason; raw }
  | Stream_ndjson_parse_failed { reason; raw } -> NDJSONParseFailed { reason; raw }
  | Stream_incomplete { reason } -> StreamIncomplete { reason }
  | Stream_unknown_event { event_type; raw } -> SSEUnknownEventType { event_type; raw }
  | Stream_unsupported_part { provider_kind; part; raw } ->
    SSEUnsupportedPart { provider_kind; part; raw }
  | Stream_unsupported_response { provider_kind; response; raw } ->
    SSEUnsupportedResponse { provider_kind; response; raw }
;;

let without_diagnostic error = { error; diagnostic = None }

let malformed_projection ~wire_format ~reason ~raw =
  let wire_label =
    Http_error.provider_wire_format_to_string wire_format |> String.uppercase_ascii
  in
  { error =
      Http_error.ProviderFailure
        { kind =
            Http_error.Provider_wire_error
              { format = wire_format; kind = Http_error.Malformed_payload }
        ; message =
            (match raw with
             | "" -> Printf.sprintf "%s parse failed: %s" wire_label reason
             | raw ->
               Printf.sprintf "%s parse failed: %s raw=%S"
                 wire_label reason (Secret_redactor.redacted_excerpt raw))
        }
  ; diagnostic = Some { wire_format; reason; raw }
  }
;;

(* Terminal telemetry labels for stream failures. They live beside the typed
   projection above so a published [Streaming_summary] can never disagree with
   the error it accompanies: both are derived from the same two functions. *)
let provider_reported_terminal_label = "provider_stream_error"
let capability_mismatch_terminal_label = "capability_mismatch"

let wire_error_terminal_label wire_format =
  Http_error.provider_wire_format_to_string wire_format ^ "_wire_error"
;;

(* The label for a failure that is named by the [http_error] the stream returns
   for it. A provider condition declared inside the stream is returned
   as [HttpError] ([http_error_of_stream_error] below), so its summary takes
   this label from that returned error rather than
   [provider_reported_terminal_label], which names a returned
   [Provider_reported_error]. *)
let returned_error_terminal_label wire_format (err : Http_error.http_error) =
  Printf.sprintf
    "%s_stream_error: %s"
    (Http_error.provider_wire_format_to_string wire_format)
    (match err with
     | Http_error.NetworkError { message; _ }
     | Http_error.Connect_failed { message; _ }
     | Http_error.TimeoutError { message; _ } -> message
     | Http_error.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
     | Http_error.AcceptRejected { reason } -> reason
     | Http_error.ProviderTerminal { message; _ } -> message
     | Http_error.ProviderFailure { message; _ } -> message)
;;

(* A payload unit larger than the reader's limit is neither malformed syntax
   nor a truncated stream: the bytes are well-formed and there are too many of
   them. It gets its own [provider_wire_error_kind] so the classification stays
   a closed type — encoding the size condition into a [reason] string would
   push the distinction back into text a consumer has to parse. Kept in this
   module so every wire error has exactly one construction site. *)
let http_error_of_oversized_payload ~wire_format ~actual_bytes ~limit_bytes
  : Http_error.http_error
  =
  let wire_label =
    Http_error.provider_wire_format_to_string wire_format |> String.uppercase_ascii
  in
  Http_error.ProviderFailure
    { kind =
        Http_error.Provider_wire_error
          { format = wire_format; kind = Http_error.Oversized_payload }
    ; message =
        (match actual_bytes with
         | Some actual_bytes ->
           Printf.sprintf
             "%s payload of %d bytes exceeded the %d byte limit"
             wire_label
             actual_bytes
             limit_bytes
         (* The buffered reader aborts AT the limit, so the payload's true size
            is not observable on that path. Report the bound rather than
            inventing a number. *)
         | None ->
           Printf.sprintf "%s payload exceeded the %d byte limit" wire_label limit_bytes)
    }
;;

let terminal_label ~wire_format (failure : Types.stream_error) returned =
  match failure with
  | Stream_provider_error { provider_status = None; _ } -> provider_reported_terminal_label
  | Stream_provider_error { provider_status = Some _; _ } ->
    returned_error_terminal_label wire_format returned
  | Stream_parse_failed _
  | Stream_ndjson_parse_failed _
  | Stream_unknown_event _
  | Stream_incomplete _ -> wire_error_terminal_label wire_format
  | Stream_unsupported_part _ | Stream_unsupported_response _ ->
    capability_mismatch_terminal_label
;;

(* Preserve the distinction between a provider-owned error envelope and a
   response that violates the declared wire contract. Retry policy is
   intentionally not inferred here.

   An envelope that declares a provider condition is the one exception to
   reading it as [Provider_reported_error]: the provider failed after the
   stream's own [200] went out, so it put the status inside the error object
   instead (OpenRouter mid-stream errors). [Openai_error_envelope] carries only
   429 and 5xx, the statuses that describe the provider and mean the same
   before the stream and after; a 4xx reported after the request was accepted
   does not say the request is invalid, so it never arrives here. Such a
   status is the refusal a status line would have been, and it becomes that
   [HttpError], with only the error object as its body, so the classification
   the status gets before the stream ([Retry.classify_refusal]) is the one it
   gets here. [raw] stays out of the body: it is the whole chunk, content
   included. Without a declared condition the envelope stays provider-owned
   diagnostic data. *)
let project_stream_error
      ?(wire_format = Http_error.Sse)
      (serr : Types.stream_error)
  : projection
  =
  let wire_label =
    Http_error.provider_wire_format_to_string wire_format |> String.uppercase_ascii
  in
  match serr with
  | Types.Stream_provider_error
      { provider_status = Some { Types.status; error_body }
      ; message = _
      ; error_type = _
      ; report = _
      ; raw = _
      } ->
    without_diagnostic
      (Http_error.HttpError
         { code = status; body = Http_error.Received error_body; retry_after_header = None })
  | Types.Stream_provider_error
      { message
      ; error_type
      ; provider_status = None
      ; report = Types.Provider_stated
      ; raw
      } ->
    without_diagnostic (Http_error.ProviderFailure
      { kind = Http_error.Provider_reported_error { error_type }
      ; message =
          Printf.sprintf
            "%s stream error: %s raw=%S"
            wire_label
            message
            (Secret_redactor.redacted_excerpt raw)
      })
  (* The choice said the generation failed and no error object arrived with
     it: nothing declares a type or a status, and the answer stopped part-way
     for a reason the provider kept to itself. *)
  | Types.Stream_provider_error
      { message
      ; error_type = _
      ; provider_status = None
      ; report = Types.Unstated_errored_choice
      ; raw
      } ->
    without_diagnostic (Http_error.ProviderFailure
      { kind = Http_error.Provider_interrupted
      ; message =
          Printf.sprintf
            "%s stream error: %s raw=%S"
            wire_label
            message
            (Secret_redactor.redacted_excerpt raw)
      })
  | Types.Stream_parse_failed { reason; raw } ->
    malformed_projection ~wire_format ~reason ~raw
  | Types.Stream_ndjson_parse_failed { reason; raw } ->
    malformed_projection ~wire_format:Http_error.Ndjson ~reason ~raw
  | Types.Stream_incomplete { reason } ->
    without_diagnostic (Http_error.ProviderFailure
      { kind =
          Http_error.Provider_wire_error
            { format = wire_format; kind = Http_error.Incomplete_stream }
      ; message = Printf.sprintf "%s stream incomplete: %s" wire_label reason
      })
  | Types.Stream_unknown_event { event_type; _ } ->
    without_diagnostic (Http_error.ProviderFailure
      { kind =
          Http_error.Provider_wire_error
            { format = Http_error.Sse; kind = Http_error.Unknown_event }
      ; message = Printf.sprintf "SSE unknown event type: %s" event_type
      })
  | Types.Stream_unsupported_part { provider_kind; part; raw } ->
    let capability =
      Printf.sprintf "%s.part.%s" (Provider_kind.to_string provider_kind) part
    in
    let message =
      match raw with
      | "" -> Printf.sprintf "provider emitted an unsupported content part: %s" capability
      | raw ->
        Printf.sprintf
          "provider emitted an unsupported content part: %s raw=%S"
          capability
          (Secret_redactor.redacted_excerpt raw)
    in
    without_diagnostic (Http_error.ProviderFailure
      { kind = Http_error.Capability_mismatch { capability = Some capability }; message })
  | Types.Stream_unsupported_response { provider_kind; response; raw } ->
    let capability =
      Printf.sprintf "%s.response.%s" (Provider_kind.to_string provider_kind) response
    in
    let message =
      match raw with
      | "" -> Printf.sprintf "provider emitted an unsupported response: %s" capability
      | raw ->
        Printf.sprintf
          "provider emitted an unsupported response: %s raw=%S"
          capability
          (Secret_redactor.redacted_excerpt raw)
    in
    without_diagnostic (Http_error.ProviderFailure
      { kind = Http_error.Capability_mismatch { capability = Some capability }; message })
;;

let http_error_of_stream_error ?wire_format serr =
  (project_stream_error ?wire_format serr).error
;;
