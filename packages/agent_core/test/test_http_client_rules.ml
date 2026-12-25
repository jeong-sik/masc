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
  ]
;;

let suites = [ "http_client", rules ]
