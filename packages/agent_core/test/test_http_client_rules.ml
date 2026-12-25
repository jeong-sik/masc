open Agent_core_test_deps
open Llm_provider
open Result.Syntax
open Http_client

let rules =
  [ holds "explicit deadline: clock alone remains unbounded" (fun () ->
      match
        resolve_explicit_deadline
          ~operation:"test"
          ~parameter:"timeout_s"
          ~clock:(Some ())
          ~timeout_s:None
      with
      | Ok Unbounded -> true
      | Ok (Bounded _) | Error _ -> false)
  ; holds "explicit deadline: timeout without clock is rejected" (fun () ->
      match
        resolve_explicit_deadline
          ~operation:"test"
          ~parameter:"timeout_s"
          ~clock:None
          ~timeout_s:(Some 1.0)
      with
      | Error (Http_error.AcceptRejected _) -> true
      | Ok _
      | Error
          ( Http_error.HttpError _
          | Http_error.NetworkError _
          | Http_error.Connect_failed _
          | Http_error.TimeoutError _
          | Http_error.ProviderTerminal _
          | Http_error.ProviderFailure _ ) -> false)
  ; holds "prepare_sync_request rejects missing host before dispatch" (fun () ->
      match prepare_sync_request ~url:"http:///v1/messages" ~headers:[] ~body:"{}" with
      | Error (Http_error.NetworkError { kind = Http_error.Unknown; _ }) -> true
      | Ok _
      | Error
          ( Http_error.HttpError _
          | Http_error.NetworkError
              { message = _
              ; kind =
                  ( Http_error.Connection_refused
                  | Http_error.Dns_failure
                  | Http_error.Unreachable
                  | Http_error.Tls_error
                  | Http_error.Timeout
                  | Http_error.Local_resource_exhaustion
                  | Http_error.Connection_reset
                  | Http_error.End_of_file )
              }
          | Http_error.Connect_failed _
          | Http_error.TimeoutError _
          | Http_error.AcceptRejected _
          | Http_error.ProviderTerminal _
          | Http_error.ProviderFailure _ ) -> false)
  ; holds "prepare_sync_request rejects unsupported schemes before dispatch" (fun () ->
      match prepare_sync_request ~url:"ftp://example.com/v1" ~headers:[] ~body:"{}" with
      | Error (Http_error.NetworkError { kind = Http_error.Unknown; _ }) -> true
      | Ok _
      | Error
          ( Http_error.HttpError _
          | Http_error.NetworkError
              { message = _
              ; kind =
                  ( Http_error.Connection_refused
                  | Http_error.Dns_failure
                  | Http_error.Unreachable
                  | Http_error.Tls_error
                  | Http_error.Timeout
                  | Http_error.Local_resource_exhaustion
                  | Http_error.Connection_reset
                  | Http_error.End_of_file )
              }
          | Http_error.Connect_failed _
          | Http_error.TimeoutError _
          | Http_error.AcceptRejected _
          | Http_error.ProviderTerminal _
          | Http_error.ProviderFailure _ ) -> false)
  ; holds "Retry-After is captured once with explicit duplicate ambiguity" (fun () ->
      let capture headers =
        headers |> Http.Header.of_list |> Http_response_headers.capture_response_header_evidence |> snd
      in
      let retry_after_header = capture [ "Retry-After", "7" ] in
      let response =
        { status = 429
        ; body = "rate limited"
        ; retry_after_header
        ; content_type = None
        ; rate_limit_headers = None
        }
      in
      let duplicate = capture [ "Retry-After", "7"; "retry-after", "8" ] in
      response.retry_after_header = Some 7.0
      && response.retry_after_header = retry_after_header
      && duplicate = None)
  ; holds "dispatch failure: a connect failure ends before dispatch" (fun () ->
      let error =
        Http_error.Connect_failed
          { message = "refused"; kind = Http_error.Connection_refused }
      in
      let refused phase status =
        match dispatch_failure ~phase ~status error with
        | exception Invalid_argument _ -> true
        | Before_dispatch_error _ | Dispatch_started_error _ | Response_received_error _ ->
          false
      in
      dispatch_failure ~phase:Before_dispatch ~status:None error
      = Before_dispatch_error error
      && refused Dispatch_started None
      && refused Response_received (Some 200))
  ; holds "dispatch failure: a lost connection keeps how far the request got" (fun () ->
      let error =
        Http_error.NetworkError
          { message = "reset"; kind = Http_error.Connection_reset }
      in
      dispatch_failure ~phase:Dispatch_started ~status:None error
      = Dispatch_started_error error
      && dispatch_failure ~phase:Response_received ~status:(Some 200) error
         = Response_received_error { status = 200; error })
  ]
;;

let suites = [ "http_client", rules ]
