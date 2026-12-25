open Agent_core_test_deps
open Llm_provider
open Types
open Result.Syntax
open Backend_openai_parse

let rules =
  [ holds "missing finish reason is not synthesized as stop" (fun () ->
      match
        parse_openai_response_result
          {|{"id":"chat-1","model":"m","choices":[{"message":{"content":"ok"}}]}|}
      with
      | Error (Unreadable_response "malformed_openai_response:missing_finish_reason") -> true
      | Error (Provider_error _) | Ok _ | Error (Unreadable_response _) | Error (Empty_completion _) -> false)
  ; holds "a top-level error that is neither an object nor a string is unreadable" (fun () ->
      match parse_openai_response_result {|{"error":502}|} with
      | Error (Unreadable_response "malformed_openai_response:error_not_object_or_string") ->
        true
      | Error (Provider_error _) | Ok _ | Error (Unreadable_response _) | Error (Empty_completion _) -> false)
  ; holds "an error finish with no object says the generation was interrupted" (fun () ->
      match
        parse_openai_response_result
          {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"}}]}|}
      with
      | Error (Provider_error { report = Types.Unstated_errored_choice; provider_status = None; _ })
        -> true
      | Error
          (Provider_error { report = Types.Provider_stated | Types.Unstated_errored_choice; _ })
      | Ok _
      | Error (Unreadable_response _)
      | Error (Empty_completion _) -> false)
  ; holds "an error finish carries the envelope's type and provider condition" (fun () ->
      match
        parse_openai_response_result
          {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"code":503,"message":"overloaded","metadata":{"error_type":"provider_overloaded"}}}]}|}
      with
      | Error
          (Provider_error
            { message = "overloaded"
            ; error_type = Some "provider_overloaded"
            ; provider_status =
                Some
                  { Types.status = 503
                  ; error_body =
                      {|{"error":{"code":503,"message":"overloaded","metadata":{"error_type":"provider_overloaded"}}}|}
                  }
            ; report = Types.Provider_stated
            }) -> true
      | Error
          (Provider_error { report = Types.Provider_stated | Types.Unstated_errored_choice; _ })
      | Ok _
      | Error (Unreadable_response _)
      | Error (Empty_completion _) -> false)
  ; holds "usage_of_openai_json supports mlx_vlm input/output token fields" (fun () ->
      let json =
        `Assoc
          [ ( "usage"
            , `Assoc
                [ "input_tokens", `Int 11; "output_tokens", `Int 5; "total_tokens", `Int 16 ]
            )
          ]
      in
      match usage_of_openai_json json with
      | Some u -> u.input_tokens = 11 && u.output_tokens = 5
      | None -> false)
  ]
;;

let suites = [ "backend_openai_parse", rules ]
