(** Synchronous HTTP completion implementation.

    Extracted from {!Complete} to keep the entry-point module
    focused on orchestration and retry logic.

    @since 0.205.9 *)

include Complete_common
include Complete_sampling

(* An HTTP error body is cut for the log line. The cut keeps a multi-byte
   character whole so a Korean error message is not logged with a broken last
   character. *)
let error_body_log_max_bytes = 200

let non_streaming_body_timeout timeout_s =
  Http_error.TimeoutError
    { message =
        Printf.sprintf
          "body_timeout_s deadline exceeded after %.1fs (Complete.complete non-streaming \
           path; total HTTP round-trip cap)"
          timeout_s
    ; phase = Http_error.Non_streaming_body
    }
;;

type 'a body_deadline_outcome =
  | Body_completed of 'a
  | Body_deadline_exceeded of float

let run_with_body_deadline body_deadline f =
  match body_deadline with
  | Http_client.Unbounded -> Body_completed (f ())
  | Http_client.Bounded (clock, timeout_s) ->
    (match Under_deadline.run clock timeout_s f with
     | Ok result -> Body_completed result
     | Error `Timeout -> Body_deadline_exceeded timeout_s)
;;

let run_with_body_window body_window f =
  match body_window with
  | Deadline_window.Unbounded -> Body_completed (f ())
  | Deadline_window.Bounded { clock; timeout_s; _ } ->
    (match Deadline_window.remaining body_window with
     | `Unbounded -> Body_completed (f ())
     | `Spent orig_timeout_s -> Body_deadline_exceeded orig_timeout_s
     | `Remaining remaining_s ->
       (match Under_deadline.run clock remaining_s f with
        | Ok result -> Body_completed result
        | Error `Timeout -> Body_deadline_exceeded timeout_s))
;;

let%test "run_with_body_deadline does not relabel a nested timeout exception" =
  Eio_main.run
  @@ fun env ->
  (* Any positive budget: [f] raises before the deadline is ever read. *)
  match
    Http_client.resolve_explicit_deadline
      ~operation:"run_with_body_deadline"
      ~parameter:"body_timeout_s"
      ~clock:(Some (Eio.Stdenv.clock env))
      ~timeout_s:(Some 1.0)
  with
  | Ok deadline ->
    (match run_with_body_deadline deadline (fun () -> raise Eio.Time.Timeout) with
     | exception Eio.Time.Timeout -> true
     | (exception _) | Body_completed _ | Body_deadline_exceeded _ -> false)
  (* A refused budget is the resolver's failure, not a relabeling one: say so
     rather than report it under this test's name with no reason. *)
  | Error (Http_error.AcceptRejected { reason }) -> failwith reason
  | Error (Http_error.HttpError _) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
  | Error (Http_error.TimeoutError _) | Error (Http_error.ProviderTerminal _)
  | Error (Http_error.ProviderFailure _) -> failwith "run_with_body_deadline: the test deadline was refused"
;;

let provider_parse_failure ?parser message =
  Error
    (Http_error.ProviderFailure
       { kind = Http_error.Provider_parse_error { parser }; message })
;;

(** Parse one successful HTTP response using only the frozen wire codec and
    provider kind. This function performs no request serialization, provider
    lookup, pricing lookup, dispatch, or retry.

    [content_inline_reasoning] is the caller-resolved catalog contract for
    reasoning embedded in the content channel; it reaches the
    OpenAI-compatible and GLM chat codecs, whose sync parser can split it. *)
let parse_sync_response_projected ~project ?generation_dispatch ?(http_status = 200)
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      ~http_codec
      ~provider_kind
      body
  =
  let project json response =
    let module Usage = Provider_http_codec.Token_usage in
    let observed = Usage.observe http_codec Usage.empty json in
    project json (Usage.attach http_codec observed response)
  in
  let without_observation = function
    | Ok response -> Ok (response, None)
    | Error error -> Error (error, None)
  in
  try
    match http_codec with
    | Provider_http_codec.Anthropic_messages ->
      let json = Json_util.from_string_bounded_exn body in
      Backend_anthropic.observe_input_transformations json;
      without_observation (Ok (project json (Backend_anthropic.parse_response json)))
    | Provider_http_codec.Ollama_chat ->
      without_observation
        (match Backend_ollama.parse_ollama_response_with_json ~content_inline_reasoning body with
         | Ok (json, response) ->
           Generation_dispatch.terminal generation_dispatch ~evidence:body;
           Ok (project json response)
         | Error (Backend_ollama.Provider_error { detail; error_type }) ->
           Error
             (Http_error.ProviderFailure
                { kind = Http_error.Provider_reported_error { error_type }; message = detail })
         | Error ((Unfinished_response | Malformed_response _) as error) ->
           provider_parse_failure ~parser:"ollama" (Backend_ollama.response_error_message error))
    | Provider_http_codec.Openai_responses ->
      let on_terminal =
        if http_status = 200 then
          Option.map (fun grant () -> Generation_dispatch.terminal (Some grant) ~evidence:body)
            generation_dispatch
        else None
      in
      (match Backend_openai_responses.parse_response_with_json ?on_terminal body with
       | Ok (json, { response; lifecycle }) -> Ok (project json response, Some lifecycle)
       | Error { detail = message; lifecycle } ->
         Error
           ( Http_error.HttpError
               { code = 400; body = Http_error.Received message; retry_after_header = None }
           , Some lifecycle ))
    | Provider_http_codec.Openai_chat ->
      let parsed =
        match Json_util.from_string_bounded body with
        | Error detail -> Error (Backend_openai_parse.Unreadable_response detail)
        | Ok json ->
          Backend_openai_parse.parse_openai_response_result_json ~content_inline_reasoning json
          |> Result.map (project json)
      in
      without_observation (match parsed with
       | Ok value -> Ok value
       (* The same reading as the streaming path
          ([Complete_stream_error.http_error_of_stream_error]): a 429 or 5xx
          the error object declared inside the 200 is the refusal that status
          line would have been, classified from the error object alone; any
          other provider-reported error is provider-owned diagnostic data. *)
       | Error
           (Backend_openai_parse.Provider_error
             { provider_status = Some { Types.status; error_body }
             ; message = _
             ; error_type = _
             ; report = _
             }) ->
         Error
           (Http_error.HttpError
              { code = status
              ; body = Http_error.Received error_body
              ; retry_after_header = None
              })
       | Error
           (Backend_openai_parse.Provider_error
             { provider_status = None
             ; message
             ; error_type
             ; report = Types.Provider_stated
             }) ->
         Error
           (Http_error.ProviderFailure
              { kind = Http_error.Provider_reported_error { error_type }; message })
       (* The choice said the generation failed and the response carried no
          error object: there is no envelope to read a type or a status from,
          and the answer stopped part-way for a reason the provider kept to
          itself. *)
       | Error
           (Backend_openai_parse.Provider_error
             { provider_status = None
             ; message
             ; error_type = _
             ; report = Types.Unstated_errored_choice
             }) ->
         Error
           (Http_error.ProviderFailure { kind = Http_error.Provider_interrupted; message })
       | Error (Backend_openai_parse.Unreadable_response message) ->
         provider_parse_failure
           ~parser:(Provider_config.string_of_provider_kind provider_kind)
           message
       | Error (Backend_openai_parse.Empty_completion empty) ->
         Error (Http_error.empty_completion_error ~stop_reason:empty.stop_reason))
    | Provider_http_codec.Gemini_generate_content ->
      let json = Json_util.from_string_bounded_exn body in
      without_observation (Ok (project json (Backend_gemini.parse_response json)))
    | Provider_http_codec.Glm_chat ->
      without_observation (match Backend_glm.parse_response_with_json ~content_inline_reasoning body with
       | Ok (json, response) -> Ok (project json response)
       | Error (Backend_openai_parse.Empty_completion empty) ->
         Error (Http_error.empty_completion_error ~stop_reason:empty.stop_reason)
       (* glm reports its own errors through [check_glm_error_json] (raised as
          [Glm_api_error] below); an error the OpenAI-compatible reader finds
          after that stays a glm parse failure, as it always has. *)
       | Error
           (Backend_openai_parse.Provider_error
             { message; error_type = _; provider_status = _; report = _ })
       | Error (Backend_openai_parse.Unreadable_response message) ->
         provider_parse_failure ~parser:"glm" message)
  with
  | Yojson.Json_error message
  | Yojson.Safe.Util.Type_error (message, _)
  | Yojson.Safe.Util.Undefined (message, _)
  | Invalid_argument message ->
    without_observation (provider_parse_failure
      ~parser:(Provider_config.string_of_provider_kind provider_kind)
      message)
  | Backend_gemini.Gemini_api_error message ->
    without_observation (Error
      (Http_error.HttpError
         { code = 400
         ; body = Http_error.Received ("Gemini API error: " ^ message)
         ; retry_after_header = None
         }))
  | Backend_glm.Glm_api_error error ->
    without_observation (match error.origin with
     | Backend_glm.Response_parse -> provider_parse_failure ~parser:"glm" error.message
     | Backend_glm.Provider_response ->
       (* agent-core boundary: an overflow or a quota exhaustion stays typed
          (Backend_glm.provider_failure_of_glm_error, shared with the stream
          seam); every other class keeps the HTTP path. A 200 brings no
          refusal header here, so only the body can state a wait. *)
       (match
          Backend_glm.provider_failure_of_glm_error
            ~retry_after:(Retry.resolve_retry_after ~body ~header:None)
            error
        with
        | Some failure -> Error failure
        | None ->
          let body =
            match error.code with
            | Some code -> Printf.sprintf "Glm error %s: %s" code error.message
            | None -> Printf.sprintf "Glm error without code: %s" error.message
          in
          (match error.error_class with
           | Some error_class ->
             let semantic_code =
               Backend_glm.http_code_of_glm_error_class error_class
             in
             Error
               (Http_error.HttpError
                  { code = semantic_code
                  ; body = Http_error.Received body
                  ; retry_after_header = None
                  })
           | None ->
             (* Undocumented or absent GLM code inside an HTTP 200 envelope:
                do not fabricate a 400 InvalidRequest. Surface as a
                provider-reported diagnostic error like Openai_chat. *)
             Error
               (Http_error.ProviderFailure
                  { kind = Http_error.Provider_reported_error { error_type = error.code }
                  ; message = body
                  }))))
  | exn ->
    Reserved_exn.reraise_if_reserved exn;
    let message = Printexc.to_string exn in
    without_observation (Error
      (Http_error.HttpError
         { code = 500
         ; body = Http_error.Received ("Unexpected parsing exception: " ^ message)
         ; retry_after_header = None
         }))
;;

let foreground_response ~http_codec ~http_status ~shared json response =
  match http_codec with
  | Provider_http_codec.Openai_responses ->
    (match Responses_lifecycle.response json with
     | Ok ({ status = Completed | Incomplete; _ } as observed)
       when http_status <> 202 && http_status <> 206
            && (not shared || (http_status = 200 && Responses_lifecycle.terminal observed)) ->
       Ok response
     | Ok { status = Completed | Incomplete | Queued | In_progress | Failed | Cancelled | Other _; _ }
     | Error _ ->
       Error (Http_error.ProviderFailure
         { kind = Http_error.Provider_interrupted
         ; message = "Responses API did not return a completed foreground response" }))
  | Anthropic_messages | Openai_chat | Ollama_chat | Gemini_generate_content | Glm_chat -> Ok response
;;

let parse_sync_response_observed ?generation_dispatch ?(http_status = 200) ?content_inline_reasoning
    ~http_codec ~provider_kind body =
  let project = foreground_response ~http_codec ~http_status ~shared:(Option.is_some generation_dispatch) in
  match parse_sync_response_projected ~project
          ?generation_dispatch ~http_status ?content_inline_reasoning ~http_codec ~provider_kind body with
  | Ok (Ok response, observation) -> Ok (response, observation)
  | Ok (Error error, observation) | Error (error, observation) -> Error (error, observation)
;;

let parse_sync_response ?generation_dispatch ?http_status ?content_inline_reasoning ~http_codec ~provider_kind body =
  match parse_sync_response_observed ?generation_dispatch ?http_status ?content_inline_reasoning ~http_codec ~provider_kind body with
  | Ok (response, _) -> Ok response
  | Error (error, _) -> Error error
;;

let%test "sync: Ollama distinguishes an unfinished or malformed response from a provider error" =
  let parse = parse_sync_response ~http_codec:Provider_http_codec.ollama_chat
      ~provider_kind:Provider_config.Ollama in
  let failure kind message = Error (Http_error.ProviderFailure { kind; message }) in
  let malformed = failure (Http_error.Provider_parse_error { parser = Some "ollama" }) in
  parse {|{"done":false,"done_reason":"stop","message":{"content":"partial"}}|}
  = malformed (Backend_ollama.response_error_message Backend_ollama.Unfinished_response)
  && parse {|{"done":"true","done_reason":"stop","message":{"content":"partial"}}|}
     = malformed "malformed_ollama_response:done_not_boolean"
  && parse {|{"error":"model unavailable"}|}
     = failure (Http_error.Provider_reported_error { error_type = None }) "model unavailable"
  && parse {|{"error":{"type":"busy","message":"try later"}}|}
     = failure (Http_error.Provider_reported_error { error_type = Some "busy" })
         {|{"type":"busy","message":"try later"}|}
;;

let%test "sync: an error finish without a provider condition is provider-reported" =
  let parse body =
    parse_sync_response
      ~http_codec:
        (Provider_http_codec.of_config
           (Provider_config.make ~kind:Provider_config.OpenAI_compat ~model_id:"m" ~base_url:"u" ()))
      ~provider_kind:Provider_config.OpenAI_compat
      body
  in
  (match
     parse
       {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"message":"Provider disconnected","metadata":{"error_type":"provider_unavailable"}}}]}|}
   with
   | Error
       (Http_error.ProviderFailure
         { kind =
             Http_error.Provider_reported_error { error_type = Some "provider_unavailable" }
         ; message = "Provider disconnected"
         }) -> true
   | Ok _ | Error (Http_error.HttpError _) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
   | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
   | Error (Http_error.ProviderTerminal _) | Error
        (Http_error.ProviderFailure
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
           }) -> false)
  && (match
        parse
          {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"code":400,"message":"bad"}}]}|}
      with
      | Error
          (Http_error.ProviderFailure
            { kind = Http_error.Provider_reported_error { error_type = None }
            ; message = "bad"
            }) -> true
      | Ok _ | Error (Http_error.HttpError _) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
      | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
      | Error (Http_error.ProviderTerminal _) | Error
        (Http_error.ProviderFailure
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
           }) -> false)
  &&
  match parse {|{"error":{"message":"Invalid API key","type":"invalid_request_error"}}|} with
  | Error
      (Http_error.ProviderFailure
        { kind =
            Http_error.Provider_reported_error { error_type = Some "invalid_request_error" }
        ; message = "Invalid API key"
        }) -> true
  | Ok _ | Error (Http_error.HttpError _) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
  | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
  | Error (Http_error.ProviderTerminal _) | Error
        (Http_error.ProviderFailure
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
           }) -> false
;;

let%test "sync: glm unknown or absent error code surfaces provider-reported error while known codes map" =
  let cfg =
    Provider_config.make ~kind:Provider_config.Glm ~model_id:"glm-5" ~base_url:"u" ()
  in
  let parse body =
    parse_sync_response
      ~http_codec:(Provider_http_codec.of_config cfg)
      ~provider_kind:Provider_config.Glm
      body
  in
  let expect_provider_reported expected_type body =
    match parse body with
    | Error
        (Http_error.ProviderFailure
          { kind = Http_error.Provider_reported_error { error_type }; _ }) ->
      error_type = expected_type
    | Ok _ | Error (Http_error.HttpError _) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
    | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
    | Error (Http_error.ProviderTerminal _) | Error
        (Http_error.ProviderFailure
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
           }) -> false
  in
  let expect_http_code expected_code body =
    match parse body with
    | Error (Http_error.HttpError { code; _ }) -> code = expected_code
    | Ok _ | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
    | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
    | Error (Http_error.ProviderTerminal _) | Error (Http_error.ProviderFailure _) -> false
  in
  expect_provider_reported (Some "9999") {|{"error":{"code":"9999","message":"new error"}}|}
  && expect_provider_reported None {|{"error":{"message":"opaque"}}|}
  && expect_http_code 400 {|{"error":{"code":"1210","message":"bad param"}}|}
  && expect_http_code 500 {|{"error":{"code":"1234","message":"server err"}}|}
;;

let%test "sync: a top-level 502 is that refusal with the error object as its body" =
  match
    parse_sync_response
      ~http_codec:
        (Provider_http_codec.of_config
           (Provider_config.make ~kind:Provider_config.OpenAI_compat ~model_id:"m" ~base_url:"u" ()))
      ~provider_kind:Provider_config.OpenAI_compat
      {|{"id":"c","model":"m","error":{"code":502,"message":"Provider disconnected"},"choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"}}]}|}
  with
  | Error
      (Http_error.HttpError
        { code = 502; body = Http_error.Received body; retry_after_header = None }) ->
    String.equal body {|{"error":{"code":502,"message":"Provider disconnected"}}|}
  | Ok _ | Error
    (Http_error.HttpError
       { code = _
       ; body =
           ( Http_error.Received _ | Http_error.Received_not_json _
           | Http_error.Not_received_in_window )
       ; retry_after_header = _
       }) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
  | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
  | Error (Http_error.ProviderTerminal _) | Error (Http_error.ProviderFailure _) -> false
;;

let%test "sync: an unreadable response is a provider parse failure" =
  match
    parse_sync_response
      ~http_codec:
        (Provider_http_codec.of_config
           (Provider_config.make ~kind:Provider_config.OpenAI_compat ~model_id:"m" ~base_url:"u" ()))
      ~provider_kind:Provider_config.OpenAI_compat
      {|{"id":"c","model":"m","choices":[{"message":{"content":"ok"}}]}|}
  with
  | Error
      (Http_error.ProviderFailure
        { kind = Http_error.Provider_parse_error { parser = Some parser }
        ; message = "malformed_openai_response:missing_finish_reason"
        }) ->
    String.equal
      parser
      (Provider_config.string_of_provider_kind Provider_config.OpenAI_compat)
  | Ok _ | Error (Http_error.HttpError _) | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
  | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
  | Error (Http_error.ProviderTerminal _) | Error
        (Http_error.ProviderFailure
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
           }) -> false
;;

(* Arrears, an exhausted package or an expired plan arrive as the typed
   hard-quota failure. A GLM rate limit (1305) stays an HTTP 429. *)
let%test "glm quota exhaustion is a typed hard quota" =
  let glm_sync_error body =
    parse_sync_response
      ~http_codec:(Provider_http_codec.of_config
         (Provider_config.make ~kind:Provider_config.Glm ~model_id:"m" ~base_url:"u" ()))
      ~provider_kind:Provider_config.Glm
      body
  in
  List.for_all
    (fun code ->
      match
        glm_sync_error
          (Printf.sprintf {|{"error":{"code":"%s","message":"quota exhausted"}}|} code)
      with
      | Error
          (Http_error.ProviderFailure
             { kind = Http_error.Hard_quota { retry_after = None }; _ }) -> true
      | Error (Http_error.HttpError _) | Ok _ | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
      | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
      | Error (Http_error.ProviderTerminal _) | Error
        (Http_error.ProviderFailure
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
           }) -> false)
    [ "1113"; "1308"; "1309"; "1310"; "1311"; "1313" ]
;;

let%test "glm rate limit stays an http 429" =
  match
    parse_sync_response
      ~http_codec:(Provider_http_codec.of_config
         (Provider_config.make ~kind:Provider_config.Glm ~model_id:"m" ~base_url:"u" ()))
      ~provider_kind:Provider_config.Glm
      {|{"error":{"code":"1305","message":"too many requests"}}|}
  with
  | Error (Http_error.HttpError { code = 429; _ }) -> true
  | Error (Http_error.HttpError _) | Ok _ | Error (Http_error.NetworkError _ | Http_error.Connect_failed _)
  | Error (Http_error.TimeoutError _) | Error (Http_error.AcceptRejected _)
  | Error (Http_error.ProviderTerminal _) | Error (Http_error.ProviderFailure _) -> false
;;

type resolved_sync_transport =
  | Sync_response of Http_client.raw_sync_response
  | Sync_failure_before_response of Http_error.http_error
  | Sync_failure_after_response of
      { status : int
      ; error : Http_error.http_error
      }

let resolve_sync_transport = function
  | Ok (receipt : Http_client.sync_transport_receipt) -> Sync_response receipt.response
  | Error (Http_client.Before_dispatch_error error)
  | Error (Http_client.Dispatch_started_error error) ->
    Sync_failure_before_response error
  | Error (Http_client.Response_received_error { status; error }) ->
    Sync_failure_after_response { status; error }
;;

let%test "response-received transport failures retain their observed status" =
  let error =
    Http_error.ProviderFailure
      { kind = Http_error.Response_body_too_large { limit_bytes = 16 }
      ; message = "too large"
      }
  in
  match
    resolve_sync_transport
      (Error (Http_client.Response_received_error { status = 200; error }))
  with
  | Sync_failure_after_response
      { status = 200; error = Http_error.ProviderFailure _ } -> true
  | Sync_response _
  | Sync_failure_before_response _
  | Sync_failure_after_response
      { status = _
      ; error =
          ( Http_error.HttpError _
          | Http_error.NetworkError _ | Http_error.Connect_failed _
          | Http_error.TimeoutError _
          | Http_error.AcceptRejected _
          | Http_error.ProviderTerminal _
          | Http_error.ProviderFailure _ )
      } -> false
;;

(* One call to the provider: what every attempt it makes is given. *)
type 'clock call =
  { net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; clock : 'clock option
  ; connection_cache : Http_connection.cache option
  ; config : Provider_config.t
  ; messages : Types.message list
  ; provider : string
  ; credential : Completion_attempt.credential
  ; body_window : 'clock Deadline_window.t
    (** One window for the whole call. Creating the cached prefix spends from
        it, and so does every attempt. *)
  ; capture_id : string option
  ; request_wire_observer : Request_wire_observer.try_observe option
  ; on_status : int -> unit
  }

(* Tells apart two keys of one provider in a log line without showing either:
   a short key cannot be safely sampled, so only its length is written. *)
let key_tag key =
  let shortest_sampled_key = 8 in
  let length = Secret.length key in
  if Secret.is_empty key
  then "-"
  else if length < shortest_sampled_key
  then Printf.sprintf "len:%d" length
  else Printf.sprintf "fp:%s(len:%d)" (Secret.fingerprint key) length
;;

let log_refusal call ~code ~request_bytes body =
  Diag.warn
    "complete"
    "HTTP %d from %s (model=%s base_url=%s request_path=%s key=%s): req_body=%d bytes \
     resp_body=%s"
    code
    call.provider
    call.config.model_id
    (sanitize_url_for_log call.config.base_url)
    (sanitize_url_for_log call.config.request_path)
    (key_tag call.config.api_key)
    request_bytes
    (if String.length body <= error_body_log_max_bytes
     then body
     else
       Agent_core_strings.utf8_prefix ~max_bytes:error_body_log_max_bytes body ^ "...")
;;

(* The codec read the refusal from the body as it was sent. Only a refusal that
   is still an [HttpError] carries a body, and that one is redacted. *)
let shown_refusal call ~url (refusal : Http_error.http_error) =
  match refusal with
  | HttpError { code; body = Received body; retry_after_header } ->
    let shown =
      http_error_diagnostic_body
        ~provider_name:call.provider
        ~config:call.config
        ~url
        ~code
        ~body
    in
    Http_error.HttpError { code; body = Received shown; retry_after_header }
  | HttpError { body = Received_not_json _ | Not_received_in_window; _ }
  | NetworkError _
  | Connect_failed _
  | TimeoutError _
  | AcceptRejected _
  | ProviderTerminal _
  | ProviderFailure _ -> refusal
;;

(* One attempt, and the one after it when a 401 is answered with a new
   credential. Only the attempt that decides the call observes the request
   bytes and the HTTP status. *)
let rec send call attempt (request : serialized_http_request) =
  let { config; provider; messages; _ } = call in
  let url = request_url ~config ~stream:false in
  let request_bytes = String.length request.body in
  let headers =
    let headers = Completion_attempt.request_headers call.credential ~body:request.body in
    ("content-length", string_of_int request_bytes)
    ::
    (match call.connection_cache with
     | Some _ -> headers
     | None -> ("connection", "close") :: headers)
  in
  match Http_client.prepare_sync_request ~url ~headers ~body:request.body with
  | Error error -> Error error, None
  | Ok prepared ->
    let observe_wire =
      Completion_attempt.wire_observation
        ~stream:false
        ~capture_id:call.capture_id
        ~request_wire_observer:call.request_wire_observer
        ~config
        ~messages
        request
    in
    if Completion_attempt.is_last attempt then observe_wire ();
    Diag.debug
      "complete"
      "%s %s → %s (%d bytes)"
      provider
      config.model_id
      (sanitize_url_for_log url)
      request_bytes;
    let latency = start_latency_counter ?clock:call.clock () in
    let decided status =
      observe_wire ();
      call.on_status status
    in
    let generation =
      Generation_dispatch.prepare
        config.generation_authority
        ~url
        ~headers
        ~body_sha256:request.body_sha256
    in
    (* The provider's connect budget bounds the wait for the response headers
       here as on the streaming path: connection, request and status line under
       one window. Without it a server that took the request and never answered
       held the call for as long as the socket stayed open. *)
    let exchange () =
      with_request_metadata ~body:request.body (fun () ->
        Http_client.dispatch_sync_request
          ?before_send:(generation_before_send generation)
          ?cache:call.connection_cache
          ?clock:call.clock
          ?connect_timeout_s:config.connect_timeout_s
          ~max_response_bytes:(Completion_attempt.max_response_bytes config)
          ~net:call.net
          prepared
          ())
    in
    let done_ result = result, latency_ms_int latency in
    (* On expiry the error names the body deadline as its phase, so retry layers
       treat it as retryable and an operator sees which budget ran out. *)
    (match run_with_body_window call.body_window exchange with
     | exception (Eio.Cancel.Cancelled _ as exn) ->
       let backtrace = Printexc.get_raw_backtrace () in
       observe_wire ();
       Printexc.raise_with_backtrace exn backtrace
     | Body_deadline_exceeded timeout_s ->
       observe_wire ();
       done_ (Error (non_streaming_body_timeout timeout_s))
     | Body_completed transported ->
       (match resolve_sync_transport transported with
        | Sync_failure_before_response error ->
          observe_wire ();
          done_ (Error error)
        | Sync_failure_after_response { status; error } ->
          decided status;
          done_ (Error error)
        | Sync_response { status; body; _ } when Http_client.is_success_status status ->
          let answer =
            parse_sync_response
              ?generation_dispatch:generation
              ~http_status:status
              ~content_inline_reasoning:(Completion_attempt.content_inline_reasoning config)
              ~http_codec:request.http_codec
              ~provider_kind:config.kind
              body
          in
          decided status;
          done_ answer
        | Sync_response { status; body; content_type; retry_after_header; _ } ->
          (match Completion_attempt.after_unauthorized attempt call.credential ~status with
           | Some (Ok next) -> send call next request
           | Some (Error error) ->
             decided status;
             done_ (Error error)
           | None ->
             (* The codec reads the refusal while the provider identity is still
                known, as the streaming path does: GLM sends a spent usage
                window as a 429 that the status alone reads as a rate limit. *)
             let refusal =
               provider_refusal
                 ~http_codec:request.http_codec
                 (Http_error.HttpError
                    { code = status
                    ; body =
                        Http_error.refusal_body_of_response
                          ~content_type
                          (Http_error.Received body)
                    ; retry_after_header
                    })
             in
             (* A refused cached prefix is followed by the plain request, whose
                status is the one of the call. *)
             if not
                  (attempt.cached_prefix
                   && Gemini_context_cache.is_cached_content_error refusal)
             then (
               decided status;
               log_refusal call ~code:status ~request_bytes body);
             done_ (Error (shown_refusal call ~url refusal)))))
;;

let complete_http
      ~sw:_
      ~net
      ?clock
      ?on_http_status
      ?body_timeout_s
      ?connection_cache
      ?capture_id
      ?request_wire_observer
      ?admitted_body
      ~(config : Provider_config.t)
      ~messages
      ~tools
      ()
  =
  let ready =
    let open Result.Syntax in
    let* deadline =
      Http_client.resolve_explicit_deadline
        ~operation:"complete_http"
        ~parameter:"body_timeout_s"
        ~clock
        ~timeout_s:body_timeout_s
    in
    let+ request =
      Completion_attempt.final_request
        ~stream:false
        ~admitted_body
        ~config
        ~messages
        ~tools
    in
    deadline, request
  in
  match ready with
  | Error error -> Completion_attempt.not_sent ~admitted_body (Error error, None)
  | Ok (deadline, request) ->
    (match Completion_attempt.credential config with
     | Error error -> Completion_outcome.after_serialization ~request (Error error, None)
     | Ok credential ->
       let provider = Provider_registry.provider_name_of_config config in
       let call =
         { net
         ; clock
         ; connection_cache
         ; config
         ; messages
         ; provider
         ; credential
         ; body_window = Deadline_window.open_ deadline
         ; capture_id
         ; request_wire_observer
         ; on_status =
             (fun status ->
               Option.iter
                 (fun report -> report ~provider ~model_id:config.model_id ~status)
                 on_http_status)
         }
       in
       Completion_attempt.in_order
         ~net
         ?clock
         ?connection_cache
         ~stream:false
         ~remaining:(fun () ->
           match Deadline_window.remaining call.body_window with
           | `Unbounded -> Ok None
           | `Remaining seconds -> Ok (Some seconds)
           | `Spent _ -> Error `Spent)
         ~error_of:(function
           | Ok _, _ -> None
           | Error error, _ -> Some error)
         ~refused:(fun error -> Error error, None)
         ~messages
         ~tools
         credential
         request
         (send call))
;;
