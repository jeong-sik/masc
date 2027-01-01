open Agent_core_test_deps
open Llm_provider
open Complete_common

let rules =
  [ holds "latency counter yields non-negative elapsed duration when available" (fun () ->
      match start_latency_counter () with
      | Unknown_latency -> true
      | (Monotonic_latency _ | Eio_clock_latency _) as counter ->
        (match latency_ms_float counter with
         | Some elapsed_ms -> elapsed_ms >= 0.0
         | None -> false))
  ; holds "unknown latency counter stays unknown" (fun () ->
      latency_ms_float Unknown_latency = None && latency_ms_int Unknown_latency = None)
  ; holds "the final request carries the digest of the bytes it sends" (fun () ->
      List.for_all
        (fun stream ->
           let config =
             Provider_config.make
               ~kind:Provider_config.OpenAI_compat
               ~model_id:"model"
               ~base_url:"https://example.invalid"
               ()
           in
           match
             serialize_http_request
               ~stream
               ~config
               ~messages:[ Types.user_msg "hello" ]
               ~tools:[]
           with
           | Error _ -> false
           | Ok serialized ->
             let streams =
               match Yojson.Safe.from_string serialized.body with
               | `Assoc fields -> List.mem_assoc "stream_options" fields
               | _ -> false
             in
             Bool.equal streams stream
             && Agent_core_sha256.equal
                  serialized.body_sha256
                  (Agent_core_sha256.digest_string serialized.body)
             && (let expected =
                   Request_wire_observer.observation
                     ~capture_id:None
                     ~provider:(Provider_config.string_of_provider_kind config.kind)
                     ~model:config.model_id
                     ~http_codec:(Provider_http_codec.fingerprint_tag serialized.http_codec)
                     ~stream
                     ~body:serialized.body
                 in
                 let layout =
                   Request_wire_observer.Chat
                     { history_length = 1; system_prefix = false; source_by_row = [ 0 ] }
                 in
                 serialization_observation ~capture_id:None ~config ~stream serialized
                 = { expected with message_rows = Some layout }))
        [ false; true ])
  ; (* [==] holds for the digest that the request carries. It does not hold for an
       equal one, taken by hashing the body again (#51560). *)
    holds "the provenance carries the digest of the serialized request" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"model"
          ~base_url:"https://example.invalid"
          ()
      in
      match
        serialize_http_request
          ~stream:false
          ~config
          ~messages:[ Types.user_msg "hello" ]
          ~tools:[]
      with
      | Error _ -> false
      | Ok request ->
        (match
           (Completion_outcome.after_serialization ~request ()).request_provenance
         with
         | Completion_outcome.Serialized sealed ->
           sealed.body_sha256 == request.body_sha256
         | Completion_outcome.Not_serialized
         | Completion_outcome.External_unobserved
         | Completion_outcome.Interrupted_unobserved -> false))
  ; holds "sanitize_url_for_log passthrough plain https" (fun () ->
      sanitize_url_for_log "https://api.z.ai/api/coding/paas/v4"
      = "https://api.z.ai/api/coding/paas/v4")
  ; holds "sanitize_url_for_log strips query string" (fun () ->
      sanitize_url_for_log "https://api.example.com/v1?token=abc"
      = "https://api.example.com/v1")
  ; holds "sanitize_url_for_log strips userinfo" (fun () ->
      sanitize_url_for_log "https://user:secret@api.example.com/v1"
      = "https://api.example.com/v1")
  ; holds "sanitize_url_for_log strips both userinfo and query" (fun () ->
      sanitize_url_for_log "https://user:token@api.example.com/v1?key=abc"
      = "https://api.example.com/v1")
  ; holds "sanitize_url_for_log preserves path with literal at-sign" (fun () ->
      sanitize_url_for_log "https://api.example.com/users/me@org/v1"
      = "https://api.example.com/users/me@org/v1")
  ; holds "sanitize_url_for_log handles missing path" (fun () ->
      sanitize_url_for_log "https://api.example.com" = "https://api.example.com")
  ; holds "http_error_diagnostic_body preserves non-empty provider body" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3-flash-preview"
          ~base_url:"https://generativelanguage.googleapis.com/v1beta/openai"
          ~api_key:"secret"
          ~headers:[]
          ~request_path:"/v1/chat/completions?api_key=secret"
          ()
      in
      http_error_diagnostic_body
        ~provider_name:"gemini"
        ~config
        ~url:
          "https://gen.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent?key=secret"
        ~code:404
        ~body:"model not found"
      = "model not found")
  ; holds "http_error_diagnostic_body enriches empty provider body" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.Gemini
          ~model_id:"gemini-3-flash-preview"
          ~base_url:"https://generativelanguage.googleapis.com/v1beta/openai"
          ~api_key:"secret"
          ~headers:[]
          ~request_path:"/v1/chat/completions?api_key=secret"
          ()
      in
      http_error_diagnostic_body
        ~provider_name:"gemini"
        ~config
        ~url:
          "https://gen.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent?key=secret"
        ~code:404
        ~body:""
      = "empty HTTP 404 response from provider=gemini model=gemini-3-flash-preview \
     base_url=https://generativelanguage.googleapis.com/v1beta/openai \
     request_path=/v1/chat/completions \
     url=https://gen.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent")
  ; holds "glm provider_refusal preserves HTTP status on unknown or 5xx/429 codes" (fun () ->
      let codec =
        Provider_http_codec.of_config
          (Provider_config.make ~kind:Provider_config.Glm ~model_id:"glm-5" ~base_url:"u" ())
      in
      let refusal_503 =
        Http_error.HttpError
          { code = 503
          ; body = Http_error.Received {|{"error":{"code":"9999","message":"upstream"}}|}
          ; retry_after_header = None
          }
      in
      let refusal_429 =
        Http_error.HttpError
          { code = 429
          ; body = Http_error.Received {|{"error":{"code":"9999","message":"rate?"}}|}
          ; retry_after_header = None
          }
      in
      let preserves expected_code expected_body actual =
        match actual with
        | Http_error.HttpError
            { code; body = Http_error.Received body; retry_after_header = None } ->
          code = expected_code && String.equal body expected_body
        | Http_error.HttpError
            { body = Http_error.Received_not_json _ | Http_error.Not_received_in_window; _ }
        | Http_error.HttpError { retry_after_header = Some _; body = Http_error.Received _; _ }
        | Http_error.NetworkError _
        | Http_error.Connect_failed _
        | Http_error.TimeoutError _
        | Http_error.AcceptRejected _
        | Http_error.ProviderTerminal _
        | Http_error.ProviderFailure _ -> false
      in
      preserves 503 {|{"error":{"code":"9999","message":"upstream"}}|}
        (provider_refusal ~http_codec:codec refusal_503)
      && preserves 429 {|{"error":{"code":"9999","message":"rate?"}}|}
           (provider_refusal ~http_codec:codec refusal_429))
  ]
;;

let suites = [ "complete_common", rules ]
