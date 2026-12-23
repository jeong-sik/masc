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
  Http_client.TimeoutError
    { message =
        Printf.sprintf
          "body_timeout_s deadline exceeded after %.1fs (Complete.complete non-streaming \
           path; total HTTP round-trip cap)"
          timeout_s
    ; phase = Http_client.Non_streaming_body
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
  | Error (Http_client.AcceptRejected { reason }) -> failwith reason
  | Error (Http_client.HttpError _) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
  | Error (Http_client.TimeoutError _) | Error (Http_client.ProviderTerminal _)
  | Error (Http_client.ProviderFailure _) -> failwith "run_with_body_deadline: the test deadline was refused"
;;

let provider_parse_failure ?parser message =
  Error
    (Http_client.ProviderFailure
       { kind = Http_client.Provider_parse_error { parser }; message })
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
             (Http_client.ProviderFailure
                { kind = Http_client.Provider_reported_error { error_type }; message = detail })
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
           ( Http_client.HttpError
               { code = 400; body = Http_client.Received message; retry_after_header = None }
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
           (Http_client.HttpError
              { code = status
              ; body = Http_client.Received error_body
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
           (Http_client.ProviderFailure
              { kind = Http_client.Provider_reported_error { error_type }; message })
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
           (Http_client.ProviderFailure { kind = Http_client.Provider_interrupted; message })
       | Error (Backend_openai_parse.Unreadable_response message) ->
         provider_parse_failure
           ~parser:(Provider_config.string_of_provider_kind provider_kind)
           message
       | Error (Backend_openai_parse.Empty_completion empty) ->
         Error (Http_client.empty_completion_error ~stop_reason:empty.stop_reason))
    | Provider_http_codec.Gemini_generate_content ->
      let json = Json_util.from_string_bounded_exn body in
      without_observation (Ok (project json (Backend_gemini.parse_response json)))
    | Provider_http_codec.Glm_chat ->
      without_observation (match Backend_glm.parse_response_with_json ~content_inline_reasoning body with
       | Ok (json, response) -> Ok (project json response)
       | Error (Backend_openai_parse.Empty_completion empty) ->
         Error (Http_client.empty_completion_error ~stop_reason:empty.stop_reason)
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
      (Http_client.HttpError
         { code = 400
         ; body = Http_client.Received ("Gemini API error: " ^ message)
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
               (Http_client.HttpError
                  { code = semantic_code
                  ; body = Http_client.Received body
                  ; retry_after_header = None
                  })
           | None ->
             (* Undocumented or absent GLM code inside an HTTP 200 envelope:
                do not fabricate a 400 InvalidRequest. Surface as a
                provider-reported diagnostic error like Openai_chat. *)
             Error
               (Http_client.ProviderFailure
                  { kind = Http_client.Provider_reported_error { error_type = error.code }
                  ; message = body
                  }))))
  | exn ->
    Reserved_exn.reraise_if_reserved exn;
    let message = Printexc.to_string exn in
    without_observation (Error
      (Http_client.HttpError
         { code = 500
         ; body = Http_client.Received ("Unexpected parsing exception: " ^ message)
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
       Error (Http_client.ProviderFailure
         { kind = Http_client.Provider_interrupted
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
  let failure kind message = Error (Http_client.ProviderFailure { kind; message }) in
  let malformed = failure (Http_client.Provider_parse_error { parser = Some "ollama" }) in
  parse {|{"done":false,"done_reason":"stop","message":{"content":"partial"}}|}
  = malformed (Backend_ollama.response_error_message Backend_ollama.Unfinished_response)
  && parse {|{"done":"true","done_reason":"stop","message":{"content":"partial"}}|}
     = malformed "malformed_ollama_response:done_not_boolean"
  && parse {|{"error":"model unavailable"}|}
     = failure (Http_client.Provider_reported_error { error_type = None }) "model unavailable"
  && parse {|{"error":{"type":"busy","message":"try later"}}|}
     = failure (Http_client.Provider_reported_error { error_type = Some "busy" })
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
       (Http_client.ProviderFailure
         { kind =
             Http_client.Provider_reported_error { error_type = Some "provider_unavailable" }
         ; message = "Provider disconnected"
         }) -> true
   | Ok _ | Error (Http_client.HttpError _) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
   | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
   | Error (Http_client.ProviderTerminal _) | Error
        (Http_client.ProviderFailure
           { kind =
               ( Http_client.Capacity_exhausted _
               | Http_client.Hard_quota _
               | Http_client.Capability_mismatch _
               | Http_client.Cli_policy_invalid _
               | Http_client.Cli_startup_failed _
               | Http_client.Provider_parse_error _
               | Http_client.Provider_wire_error _
               | Http_client.Provider_reported_error _
               | Http_client.Provider_interrupted
               | Http_client.Response_body_too_large _
               | Http_client.Empty_completion _
               | Http_client.Context_overflow _
               | Http_client.Unknown_provider_failure _ )
           ; _
           }) -> false)
  && (match
        parse
          {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"code":400,"message":"bad"}}]}|}
      with
      | Error
          (Http_client.ProviderFailure
            { kind = Http_client.Provider_reported_error { error_type = None }
            ; message = "bad"
            }) -> true
      | Ok _ | Error (Http_client.HttpError _) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
      | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
      | Error (Http_client.ProviderTerminal _) | Error
        (Http_client.ProviderFailure
           { kind =
               ( Http_client.Capacity_exhausted _
               | Http_client.Hard_quota _
               | Http_client.Capability_mismatch _
               | Http_client.Cli_policy_invalid _
               | Http_client.Cli_startup_failed _
               | Http_client.Provider_parse_error _
               | Http_client.Provider_wire_error _
               | Http_client.Provider_reported_error _
               | Http_client.Provider_interrupted
               | Http_client.Response_body_too_large _
               | Http_client.Empty_completion _
               | Http_client.Context_overflow _
               | Http_client.Unknown_provider_failure _ )
           ; _
           }) -> false)
  &&
  match parse {|{"error":{"message":"Invalid API key","type":"invalid_request_error"}}|} with
  | Error
      (Http_client.ProviderFailure
        { kind =
            Http_client.Provider_reported_error { error_type = Some "invalid_request_error" }
        ; message = "Invalid API key"
        }) -> true
  | Ok _ | Error (Http_client.HttpError _) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
  | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
  | Error (Http_client.ProviderTerminal _) | Error
        (Http_client.ProviderFailure
           { kind =
               ( Http_client.Capacity_exhausted _
               | Http_client.Hard_quota _
               | Http_client.Capability_mismatch _
               | Http_client.Cli_policy_invalid _
               | Http_client.Cli_startup_failed _
               | Http_client.Provider_parse_error _
               | Http_client.Provider_wire_error _
               | Http_client.Provider_reported_error _
               | Http_client.Provider_interrupted
               | Http_client.Response_body_too_large _
               | Http_client.Empty_completion _
               | Http_client.Context_overflow _
               | Http_client.Unknown_provider_failure _ )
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
        (Http_client.ProviderFailure
          { kind = Http_client.Provider_reported_error { error_type }; _ }) ->
      error_type = expected_type
    | Ok _ | Error (Http_client.HttpError _) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
    | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
    | Error (Http_client.ProviderTerminal _) | Error
        (Http_client.ProviderFailure
           { kind =
               ( Http_client.Capacity_exhausted _
               | Http_client.Hard_quota _
               | Http_client.Capability_mismatch _
               | Http_client.Cli_policy_invalid _
               | Http_client.Cli_startup_failed _
               | Http_client.Provider_parse_error _
               | Http_client.Provider_wire_error _
               | Http_client.Provider_interrupted
               | Http_client.Response_body_too_large _
               | Http_client.Empty_completion _
               | Http_client.Context_overflow _
               | Http_client.Unknown_provider_failure _ )
           ; _
           }) -> false
  in
  let expect_http_code expected_code body =
    match parse body with
    | Error (Http_client.HttpError { code; _ }) -> code = expected_code
    | Ok _ | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
    | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
    | Error (Http_client.ProviderTerminal _) | Error (Http_client.ProviderFailure _) -> false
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
      (Http_client.HttpError
        { code = 502; body = Http_client.Received body; retry_after_header = None }) ->
    String.equal body {|{"error":{"code":502,"message":"Provider disconnected"}}|}
  | Ok _ | Error
    (Http_client.HttpError
       { code = _
       ; body =
           ( Http_client.Received _ | Http_client.Received_not_json _
           | Http_client.Not_received_in_window )
       ; retry_after_header = _
       }) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
  | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
  | Error (Http_client.ProviderTerminal _) | Error (Http_client.ProviderFailure _) -> false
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
      (Http_client.ProviderFailure
        { kind = Http_client.Provider_parse_error { parser = Some parser }
        ; message = "malformed_openai_response:missing_finish_reason"
        }) ->
    String.equal
      parser
      (Provider_config.string_of_provider_kind Provider_config.OpenAI_compat)
  | Ok _ | Error (Http_client.HttpError _) | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
  | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
  | Error (Http_client.ProviderTerminal _) | Error
        (Http_client.ProviderFailure
           { kind =
               ( Http_client.Capacity_exhausted _
               | Http_client.Hard_quota _
               | Http_client.Capability_mismatch _
               | Http_client.Cli_policy_invalid _
               | Http_client.Cli_startup_failed _
               | Http_client.Provider_parse_error _
               | Http_client.Provider_wire_error _
               | Http_client.Provider_reported_error _
               | Http_client.Provider_interrupted
               | Http_client.Response_body_too_large _
               | Http_client.Empty_completion _
               | Http_client.Context_overflow _
               | Http_client.Unknown_provider_failure _ )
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
          (Http_client.ProviderFailure
             { kind = Http_client.Hard_quota { retry_after = None }; _ }) -> true
      | Error (Http_client.HttpError _) | Ok _ | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
      | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
      | Error (Http_client.ProviderTerminal _) | Error
        (Http_client.ProviderFailure
           { kind =
               ( Http_client.Capacity_exhausted _
               | Http_client.Hard_quota _
               | Http_client.Capability_mismatch _
               | Http_client.Cli_policy_invalid _
               | Http_client.Cli_startup_failed _
               | Http_client.Provider_parse_error _
               | Http_client.Provider_wire_error _
               | Http_client.Provider_reported_error _
               | Http_client.Provider_interrupted
               | Http_client.Response_body_too_large _
               | Http_client.Empty_completion _
               | Http_client.Context_overflow _
               | Http_client.Unknown_provider_failure _ )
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
  | Error (Http_client.HttpError { code = 429; _ }) -> true
  | Error (Http_client.HttpError _) | Ok _ | Error (Http_client.NetworkError _ | Http_client.Connect_failed _)
  | Error (Http_client.TimeoutError _) | Error (Http_client.AcceptRejected _)
  | Error (Http_client.ProviderTerminal _) | Error (Http_client.ProviderFailure _) -> false
;;

type resolved_sync_transport =
  | Sync_response of Http_client.raw_sync_response
  | Sync_failure_before_response of Http_client.http_error
  | Sync_failure_after_response of
      { status : int
      ; error : Http_client.http_error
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
    Http_client.ProviderFailure
      { kind = Http_client.Response_body_too_large { limit_bytes = 16 }
      ; message = "too large"
      }
  in
  match
    resolve_sync_transport
      (Error (Http_client.Response_received_error { status = 200; error }))
  with
  | Sync_failure_after_response
      { status = 200; error = Http_client.ProviderFailure _ } -> true
  | Sync_response _
  | Sync_failure_before_response _
  | Sync_failure_after_response
      { status = _
      ; error =
          ( Http_client.HttpError _
          | Http_client.NetworkError _ | Http_client.Connect_failed _
          | Http_client.TimeoutError _
          | Http_client.AcceptRejected _
          | Http_client.ProviderTerminal _
          | Http_client.ProviderFailure _ )
      } -> false
;;

let complete_http
      ~sw
      ~net
      ?clock
      ?(on_http_status :
         (provider:string -> model_id:string -> status:int -> unit) option)
      ?body_timeout_s
      ?(connection_cache : Http_client.cache option)
      ?capture_id
      ?request_wire_observer
      ?admitted_body
      ~(config : Provider_config.t)
      ~(messages : Types.message list)
      ~tools
      ()
  =
  let validation =
    match admitted_body with
    | Some _ -> Ok ()
    | None -> validate_all config
  in
  let preflight =
    match validation with
    | Error err -> Error err
    | Ok () ->
      (match
         Http_client.resolve_explicit_deadline
           ~operation:"complete_http"
           ~parameter:"body_timeout_s"
           ~clock
           ~timeout_s:body_timeout_s
       with
       | Error _ as error -> error
       | Ok body_deadline ->
         Result.bind
           (match admitted_body with
            | None ->
              serialize_final_http_request_unadmitted
                ~stream:false
                ~config
                ~messages
                ~tools
            | Some admitted_body ->
              if Prepared_completion_request.admitted_body_stream admitted_body
              then
                Error
                  (Http_client.AcceptRejected
                     { reason =
                         "streaming admitted body cannot be dispatched through the sync \
                          path"
                     })
              else
                Ok (Prepared_completion_request.admitted_body_request admitted_body))
           (fun serialized -> Ok (body_deadline, serialized)))
  in
  match preflight with
  | Error err ->
    (match admitted_body with
     | Some body ->
       Completion_outcome.after_serialization
         ~request:(Prepared_completion_request.admitted_body_request body)
         (Error err, None)
     | None -> Completion_outcome.before_serialization (Error err, None))
  | Ok (body_deadline, serialized) ->
    ignore sw;
    if requires_non_http_transport config.kind
    then
      Completion_outcome.after_serialization
        ~request:serialized
        ( Error
            (Http_client.NetworkError
               { message =
                   Printf.sprintf
                     "%s provider requires a transport"
                     (Provider_config.string_of_provider_kind config.kind)
               ; kind = Unknown
               })
        , None )
    else (
      match Provider_config.resolve_auth_headers config with
      | Error reason ->
        Completion_outcome.after_serialization
          ~request:serialized
          (Error (Http_client.AcceptRejected { reason }), None)
      | Ok initial_auth_headers ->
        let body_window = Deadline_window.open_ body_deadline in
        let current_auth_headers = ref initial_auth_headers in
        let allow_initial_auth_retry = Provider_config.can_invalidate_credential config in
        let rec dispatch_serialized
              ~allow_cached_fallback
              ~allow_auth_retry
              (serialized : Complete_common.serialized_http_request)
          =
          let http_codec = serialized.Complete_common.http_codec in
          let body_str = serialized.body in
          let provider_name = Provider_config.string_of_provider_kind config.kind in
          let emit_status code =
            match on_http_status with
            | Some cb -> cb ~provider:provider_name ~model_id:config.model_id ~status:code
            | None -> ()
          in
          let url =
            match config.kind with
            | Provider_config.Gemini -> gemini_url ~config ~stream:false
            | Anthropic | Kimi | OpenAI_compat | Ollama | Glm ->
              config.base_url ^ config.request_path
          in
          (* Pre-flight body validation: detect truncated JSON before sending.
         Yojson.Safe.to_string should always produce balanced JSON, but if it
         doesn't, catching it here gives us the full body for diagnosis. *)
          let body_len = String.length body_str in
          let body_balanced =
            body_len >= 2 && body_str.[0] = '{' && body_str.[body_len - 1] = '}'
          in
          if (not body_balanced) && body_len > 0
          then (
            Diag.error
              "complete"
              "pre-flight: unbalanced JSON body (%d bytes, first=%C last=%C) for %s %s — \
               request blocked"
              body_len
              body_str.[0]
              body_str.[body_len - 1]
              provider_name
              config.model_id;
            (* Fail-closed: do not send a body the provider will reject.
           Previously this was WARN-and-continue, which let malformed
           payloads through to produce cryptic server-side errors
           (e.g. Ollama yyjson "can't find closing '}' symbol"). *)
            ( Error
                (Http_client.HttpError
                   { code = 0
                   ; body =
                       Http_client.Received
                         (Printf.sprintf
                            "pre-flight: unbalanced JSON body (%d bytes, first=%C last=%C)"
                            body_len
                            body_str.[0]
                            body_str.[body_len - 1])
                   ; retry_after_header = None
                   })
            , None ))
          else (
            let auth_headers = !current_auth_headers in
            let effective_headers = Provider_config.effective_request_headers config in
            let base_headers =
              match config.kind with
              | Provider_config.Anthropic ->
                Backend_anthropic.request_headers ~body:body_str effective_headers
                @ auth_headers
              | Kimi | OpenAI_compat | Ollama | Gemini | Glm ->
                effective_headers @ auth_headers
            in
            let request_headers =
              ("content-length", string_of_int body_len)
              :: (match connection_cache with
                  | Some _ -> base_headers
                  | None -> ("connection", "close") :: base_headers)
            in
            match
              Http_client.prepare_sync_request
                ~url
                ~headers:request_headers
                ~body:body_str
            with
            | Error error -> Error error, None
            | Ok request ->
              let provider_label = provider_name in
              let observed_wire = ref false in
              let observe_wire_once () =
                if not !observed_wire
                then (
                  observed_wire := true;
                  (* An admitted body and a body serialized here are observed the
                     same way: these bytes, under this request's capture_id. *)
                  observe_pre_dispatch_serialization
                    ?request_wire_observer
                    ~messages
                    (serialization_observation
                       ~capture_id
                       ~config
                       ~stream:false
                       serialized))
              in
              if (not allow_cached_fallback) && not allow_auth_retry
              then observe_wire_once ();
              Diag.debug
                "complete"
                "%s %s → %s (%d bytes)"
                provider_label
                config.model_id
                (sanitize_url_for_log url)
                body_len;
              let latency_counter = start_latency_counter ?clock () in
              (* The provider's connect budget bounds the wait for the response
                 headers here as it does on the streaming path: connection,
                 request and status line under one window. The sync path
                 dispatched without it, and without the clock, so a server that
                 accepted the request and never answered held a sync call for as
                 long as the socket stayed open unless the caller declared a body
                 deadline as well. *)
              let max_response_bytes =
                let caps, _ = Provider_config.resolve_request_capabilities config in
                if Option.is_some config.output_media
                   || Capabilities.supports_image_output caps
                then Api_common.max_image_response_body
                else Api_common.max_response_body
              in
              let dispatch = Generation_dispatch.prepare config.generation_authority
                ~url ~headers:request_headers ~body_sha256:serialized.body_sha256 in
              let post_sync_call () =
                with_request_metadata ~body:body_str @@ fun () ->
                Http_client.dispatch_sync_request
                  ?before_send:(generation_before_send dispatch)
                  ?cache:connection_cache
                  ?clock
                  ?connect_timeout_s:config.connect_timeout_s
                  ~max_response_bytes
                  ~net
                  request
                  ()
              in
              let defer_status_for code =
                (allow_cached_fallback && not (Http_client.is_success_status code))
                || (allow_auth_retry && code = 401)
              in
              (* Body-level deadline (since 0.195.0): wraps the entire validated
                 one-dispatch transport in [Under_deadline.run] using the
                 remaining [body_window] budget after explicit cache setup so
                 a slow non-streaming provider cannot exceed the total turn
                 deadline.

                 No silent failure: on expiry we return a structured
                 [TimeoutError { phase = Non_streaming_body }] whose message
                 identifies the body deadline, so retry layers treat it
                 as retryable with operator-visible attribution. *)
              let post_response =
                try
                  match run_with_body_window body_window post_sync_call with
                  | Body_deadline_exceeded timeout_s ->
                    observe_wire_once ();
                    Error (non_streaming_body_timeout timeout_s)
                  | Body_completed transport_result ->
                    (match resolve_sync_transport transport_result with
                     | Sync_response response ->
                       if not (Http_client.is_success_status response.status || defer_status_for response.status)
                       then (
                         observe_wire_once ();
                         emit_status response.status);
                       Ok response
                     | Sync_failure_before_response error ->
                       observe_wire_once ();
                       Error error
                     | Sync_failure_after_response { status; error } ->
                       observe_wire_once ();
                       emit_status status;
                       Error error)
                with
                | Eio.Cancel.Cancelled _ as exn ->
                  let bt = Printexc.get_raw_backtrace () in
                  observe_wire_once ();
                  Printexc.raise_with_backtrace exn bt
              in
              let outcome =
                match post_response with
                | Error _ as e -> `Done e
                | Ok response ->
                  let code = response.status in
                  let body = response.body in
                  if Http_client.is_success_status code
                  then (
                    (* Same resolution as the streaming path: whether this model
                       embeds reasoning in its content channel is catalog data,
                       resolved through the provider-qualified lookup so a capability
                       declared only on a provider row is visible here too. *)
                    let content_inline_reasoning =
                      match Provider_config.capabilities_for_config_model config with
                      | Some caps -> caps.Capabilities.content_inline_reasoning
                      | None -> Capabilities.No_content_inline_reasoning
                    in
                    let result = parse_sync_response ?generation_dispatch:dispatch ~http_status:code ~content_inline_reasoning
                      ~http_codec ~provider_kind:config.kind body in
                    observe_wire_once ();
                    emit_status code;
                    `Done result)
                  else if code = 401
                          && allow_auth_retry
                          && Provider_config.invalidate_credential config
                  then (
                    match Provider_config.resolve_auth_headers config with
                    | Ok fresh_auth_headers ->
                      current_auth_headers := fresh_auth_headers;
                      Diag.warn
                        "complete"
                        "HTTP 401 from %s (model=%s); invalidated cached refreshable \
                         credential and retrying once"
                        provider_name
                        config.model_id;
                      `Retry_auth
                    | Error reason ->
                      observe_wire_once ();
                      if defer_status_for code then emit_status code;
                      `Done (Error (Http_client.AcceptRejected { reason })))
                  else (
                    let refusal =
                      Complete_common.provider_refusal
                        ~http_codec
                        (Http_client.HttpError
                           { code
                           ; body =
                               Http_client.refusal_body_of_response
                                 ~content_type:response.content_type
                                 (Http_client.Received body)
                           ; retry_after_header = response.retry_after_header
                           })
                    in
                    let will_fallback_cache =
                      allow_cached_fallback
                      && Gemini_context_cache.is_cached_content_error refusal
                    in
                    if not will_fallback_cache
                    then (
                      observe_wire_once ();
                      if defer_status_for code then emit_status code);
                    (* Log request body diagnostics on error responses to help debug
                   Ollama "closing '}' symbol" and similar body-rejection errors. *)
                    if code >= 400 && not will_fallback_cache
                    then (
                      (* Strong validation: round-trip parse the body we sent.  The
                     cheap balanced=true check only inspects first/last char and
                     misses internal corruption.  When the body is well-formed
                     JSON locally yet the server rejects it as "can't find closing
                     '}' symbol", that points at server-side parser limits and we
                     want the *exact* body for offline reproduction. *)
                      let parse_ok =
                        Result.is_ok (Json_util.from_string_bounded body_str)
                      in
                      (* Mask api_key to a short fingerprint so log lines distinguish
                     same-provider calls that use different keys (e.g.
                     ZAI_API_KEY vs ZAI_CODING_API_KEY for glm vs glm-coding).
                     Empty key renders as "-"; short keys render as "<len:N>"
                     since they cannot be safely sampled. *)
                      let api_key_tag =
                        let k = config.api_key in
                        if Secret.is_empty k
                        then "-"
                        else (
                          let len = Secret.length k in
                          if len < 8
                          then Printf.sprintf "len:%d" len
                          else Printf.sprintf "fp:%s(len:%d)" (Secret.fingerprint k) len)
                      in
                      Diag.warn
                        "complete"
                        "HTTP %d from %s (model=%s base_url=%s request_path=%s key=%s): \
                         req_body=%d bytes balanced=%b parse_ok=%b resp_body=%s"
                        code
                        provider_name
                        config.model_id
                        (sanitize_url_for_log config.base_url)
                        (sanitize_url_for_log config.request_path)
                        api_key_tag
                        body_len
                        body_balanced
                        parse_ok
                        (if String.length body <= error_body_log_max_bytes
                         then body
                         else
                           Agent_core_strings.utf8_prefix
                             ~max_bytes:error_body_log_max_bytes
                             body
                           ^ "..."));
                    (* The codec reads the refusal while the provider identity is
                       still known, as the stream seam does: GLM sends a spent usage
                       window as a 429 that the status alone reads as a rate limit
                       (2026-11-06: code 1308 on this path rested GLM as a throttle).
                       It reads the body as sent; only a refusal that stays an
                       [HttpError] carries the redacted diagnostic body. *)
                    let final_err =
                      match refusal with
                      | Http_client.HttpError
                          { code
                          ; body = Http_client.Received body
                          ; retry_after_header
                          } ->
                        Error
                          (Http_client.HttpError
                             { code
                             ; body =
                                 Http_client.Received
                                   (http_error_diagnostic_body
                                      ~provider_name
                                      ~config
                                      ~url
                                      ~code
                                      ~body)
                             ; retry_after_header
                             })
                      | ( Http_client.HttpError
                            { body =
                                ( Http_client.Received_not_json _
                                | Http_client.Not_received_in_window )
                            ; _
                            }
                        | Http_client.NetworkError _ | Http_client.Connect_failed _
                        | Http_client.TimeoutError _
                        | Http_client.AcceptRejected _
                        | Http_client.ProviderTerminal _
                        | Http_client.ProviderFailure _ ) as typed -> Error typed
                    in
                    `Done final_err)
              in
              match outcome with
              | `Retry_auth ->
                dispatch_serialized ~allow_cached_fallback ~allow_auth_retry:false serialized
              | `Done result ->
                let latency_ms = latency_ms_int latency_counter in
                result, latency_ms)
        in
        let cache_auth_invalidated = ref false in
        let resolve_gemini_explicit_cache () =
          match
            serialized.Complete_common.http_codec,
            Gemini_context_cache.explicit_cache_ttl_if_enabled ~config
          with
          | Provider_http_codec.Gemini_generate_content, Some ttl_s ->
            (match
               Backend_gemini.extract_cacheable_prefix_result
                 ~config
                 ~messages
                 ~tools
                 ()
             with
             | Error reason ->
               Diag.warn
                 "gemini_context_cache"
                 "skipping explicit cachedContents for model=%s (%s); falling back to \
                  implicit caching"
                 config.model_id
                 reason;
               None
             | Ok prefix ->
               let remaining_opt =
                 match Deadline_window.remaining body_window with
                 | `Unbounded -> Ok None
                 | `Remaining rem -> Ok (Some rem)
                 | `Spent _ -> Error `Budget_spent
               in
               (match remaining_opt with
                | Error `Budget_spent -> None
                | Ok rem_opt ->
                  let timeout_s =
                    match clock, config.connect_timeout_s, rem_opt with
                    | Some _, Some ct, Some bt -> Some (Float.min ct bt)
                    | Some _, Some ct, None -> Some ct
                    | Some _, None, Some bt -> Some bt
                    | (Some _ | None), None, None
                    | None, (Some _ | None), (Some _ | None) -> None
                  in
                  Gemini_context_cache.resolve_or_create
                    ~net
                    ?clock
                    ?timeout_s
                    ?connection_cache
                    ~on_auth_invalidated:(fun () -> cache_auth_invalidated := true)
                    ~config
                    ~auth_headers:!current_auth_headers
                    ~ttl_s
                    ~prefix
                    ()))
          | ( Provider_http_codec.Gemini_generate_content
            | Provider_http_codec.Anthropic_messages
            | Provider_http_codec.Openai_chat
            | Provider_http_codec.Openai_responses
            | Provider_http_codec.Ollama_chat
            | Provider_http_codec.Glm_chat ),
            None
          | ( Provider_http_codec.Anthropic_messages
            | Provider_http_codec.Openai_chat
            | Provider_http_codec.Openai_responses
            | Provider_http_codec.Ollama_chat
            | Provider_http_codec.Glm_chat ),
            Some _ -> None
        in
        let final_serialized, result =
          match resolve_gemini_explicit_cache () with
          | None ->
            if !cache_auth_invalidated
            then (
              match Provider_config.resolve_auth_headers config with
              | Ok fresh_auth_headers ->
                current_auth_headers := fresh_auth_headers;
                ( serialized
                , dispatch_serialized
                    ~allow_cached_fallback:false
                    ~allow_auth_retry:false
                    serialized )
              | Error reason ->
                serialized, (Error (Http_client.AcceptRejected { reason }), None))
            else
              ( serialized
              , dispatch_serialized
                  ~allow_cached_fallback:false
                  ~allow_auth_retry:allow_initial_auth_retry
                  serialized )
          | Some handle ->
            (match
               serialize_gemini_cached_http_request
                 ~stream:false
                 ~cached_content:handle.resource_name
                 ~config
                 ~messages
                 ~tools
             with
             | Error _ ->
               ( serialized
               , dispatch_serialized
                   ~allow_cached_fallback:false
                   ~allow_auth_retry:allow_initial_auth_retry
                   serialized )
             | Ok cached_serialized ->
               (match
                  dispatch_serialized
                    ~allow_cached_fallback:true
                    ~allow_auth_retry:allow_initial_auth_retry
                    cached_serialized
                with
                | Error err, _ when Gemini_context_cache.is_cached_content_error err ->
                  Gemini_context_cache.invalidate ~key:handle.key;
                  Diag.warn
                    "gemini_context_cache"
                    "stale cachedContent %s rejected for model=%s; retrying with implicit \
                     caching"
                    handle.resource_name
                    config.model_id;
                  ( serialized
                  , dispatch_serialized
                      ~allow_cached_fallback:false
                      ~allow_auth_retry:false
                      serialized )
                | ((Ok _ | Error _), _) as outcome -> cached_serialized, outcome))
        in
        Completion_outcome.after_serialization ~request:final_serialized result)
;;

(* body_balanced else-branch *)

(* ── Sync completion ─────────────────────────────────── *)
