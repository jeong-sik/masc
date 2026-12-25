open Agent_core_test_deps
open Llm_provider
open Openai_error_envelope

let rules =
  [ holds "OpenRouter's documented mid-stream error keeps its object as the body" (fun () ->
      of_error_value
        (Yojson.Safe.from_string
           {|{"code":502,"message":"Provider disconnected","metadata":{"error_type":"provider_unavailable"}}|})
      = Some
          { message = "Provider disconnected"
          ; error_type = Some "provider_unavailable"
          ; provider_status =
              Some
                { Types.status = 502
                ; error_body =
                    {|{"error":{"code":502,"message":"Provider disconnected","metadata":{"error_type":"provider_unavailable"}}}|}
                }
          ; report = Types.Provider_stated
          })
  ; holds "only 429 and the 5xx class state the provider's condition" (fun () ->
      let status json =
        Option.map
          (fun envelope ->
             Option.map (fun (s : Types.provider_status) -> s.status) envelope.provider_status)
          (of_error_value (Yojson.Safe.from_string json))
      in
      let numeric code = status (Printf.sprintf {|{"code":%d,"message":"m"}|} code) in
      List.for_all (fun code -> numeric code = Some (Some code)) [ 429; 500; 502; 599 ]
      && List.for_all
           (fun code -> numeric code = Some None)
           [ 200; 400; 401; 402; 403; 413; 428; 430; 499; 600; 1261 ]
      && status {|{"code":"server_error","message":"m"}|} = Some None
      && status {|{"code":"1261","message":"Prompt exceeds max length"}|} = Some None
      && status {|{"code":"429","message":"m"}|} = Some None)
  ; holds "the object's type wins over OpenRouter's metadata error_type" (fun () ->
      let error_type json =
        Option.map
          (fun envelope -> envelope.error_type)
          (of_error_value (Yojson.Safe.from_string json))
      in
      error_type
        {|{"type":"rate_limit_exceeded","code":"rate_limit_exceeded","metadata":{"error_type":"server"}}|}
      = Some (Some "rate_limit_exceeded")
      && error_type {|{"code":429,"metadata":{"error_type":"rate_limit_exceeded"}}|}
         = Some (Some "rate_limit_exceeded")
      && error_type {|{"code":429,"metadata":{"error_type":7}}|} = Some None)
  ; holds "OpenAI's own error object falls back for a missing message" (fun () ->
      of_error_value
        (Yojson.Safe.from_string {|{"type":"rate_limit_exceeded","code":"rate_limit_exceeded"}|})
      = Some
          { message = missing_message
          ; error_type = Some "rate_limit_exceeded"
          ; provider_status = None
          ; report = Types.Provider_stated
          })
  ; holds "a bare string error declares no status" (fun () ->
      of_error_value (`String "model failed")
      = Some
          { message = "model failed"
          ; error_type = None
          ; provider_status = None
          ; report = Types.Provider_stated
          }
      && of_error_value (`Int 502) = None)
  ; holds "an errored choice says whether the provider named the error" (fun () ->
      let read text = of_errored_choice (Yojson.Safe.from_string text) in
      (read {|{"index":0,"delta":{"content":""},"finish_reason":"error"}|}).report
      = Types.Unstated_errored_choice
      && read
           {|{"index":0,"delta":{"content":"partial answer"},"finish_reason":"error","error":{"code":429,"message":"slow down","retry_after":7.0}}|}
         = { message = "slow down"
           ; error_type = None
           ; provider_status =
               Some
                 { Types.status = 429
                 ; error_body = {|{"error":{"code":429,"message":"slow down","retry_after":7.0}}|}
                 }
           ; report = Types.Provider_stated
           })
  ]
;;

let suites = [ "openai_error_envelope", rules ]
