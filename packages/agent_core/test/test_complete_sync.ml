open Agent_core_test_deps
open Llm_provider
open Complete_sync

let rules =
  [ holds "run_with_body_deadline does not relabel a nested timeout exception" (fun () ->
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
      | Error (Http_error.ProviderFailure _) -> failwith "run_with_body_deadline: the test deadline was refused")
  ; holds "sync: Ollama distinguishes an unfinished or malformed response from a provider error" (fun () ->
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
             {|{"type":"busy","message":"try later"}|})
  ; holds "sync: a Gemini part that is not read fails the response" (fun () ->
      let answer part =
        parse_sync_response
          ~http_codec:Provider_http_codec.gemini_generate_content
          ~provider_kind:Provider_config.Gemini
          (Printf.sprintf
             {|{"candidates":[{"content":{"parts":[{"text":"before"},%s]},"finishReason":"STOP"}]}|}
             part)
      in
      let failure = function
        | Error (Http_error.ProviderFailure { kind; message = _ }) -> Some kind
        | Ok _
        | Error
            ( Http_error.HttpError _
            | Http_error.NetworkError _
            | Http_error.Connect_failed _
            | Http_error.TimeoutError _
            | Http_error.AcceptRejected _
            | Http_error.ProviderTerminal _ ) -> None
      in
      let unsupported = {|{"executableCode":{"language":"PYTHON","code":"print(1)"}}|} in
      Result.is_ok (answer {|{"text":"after"}|})
      && failure (answer {|{"unknownPart":{}}|})
         = Some (Http_error.Provider_parse_error { parser = Some "gemini" })
      && failure (answer unsupported)
         = Some
             (Http_error.Capability_mismatch
                { capability = Some "gemini.part.executableCode" }))
  ; holds "sync: an error finish without a provider condition is provider-reported" (fun () ->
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
               }) -> false)
  ; holds "sync: glm unknown or absent error code surfaces provider-reported error while known codes map" (fun () ->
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
      && expect_http_code 500 {|{"error":{"code":"1234","message":"server err"}}|})
  ; holds "sync: a top-level 502 is that refusal with the error object as its body" (fun () ->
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
      | Error (Http_error.ProviderTerminal _) | Error (Http_error.ProviderFailure _) -> false)
  ; holds "sync: an unreadable response is a provider parse failure" (fun () ->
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
               }) -> false)
  (* Arrears, an exhausted package or an expired plan arrive as the typed
     hard-quota failure. A GLM rate limit (1305) stays an HTTP 429. *)
  ; holds "glm quota exhaustion is a typed hard quota" (fun () ->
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
        [ "1113"; "1308"; "1309"; "1310"; "1311"; "1313" ])
  ; holds "glm rate limit stays an http 429" (fun () ->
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
      | Error (Http_error.ProviderTerminal _) | Error (Http_error.ProviderFailure _) -> false)
  ; holds "response-received transport failures retain their observed status" (fun () ->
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
          } -> false)
  ]
;;

let suites = [ "complete_sync", rules ]
