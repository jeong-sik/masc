module Http_error = Llm_provider.Http_error

let check_message label expected error =
  Alcotest.(check string) label expected (Masc.Provider_http_error.to_message error)
;;

let test_transport_errors () =
  check_message "no connection" "connection failed: refused"
    (Connect_failed { message = "refused"; kind = Connection_refused });
  check_message "open connection" "network error: reset by peer"
    (NetworkError { message = "reset\n by  peer"; kind = Unknown });
  check_message "timeout names its phase" "timeout (first_token): 30s passed"
    (TimeoutError { message = "30s passed"; phase = First_token });
  check_message "our own bad request" "request rejected: no transport injected"
    (AcceptRejected { reason = "no transport injected" })
;;

let test_http_body () =
  let http body = Http_error.HttpError { code = 400; body; retry_after_header = None } in
  let long = String.make 900 'x' in
  check_message "a long body is whole" ("HTTP 400: " ^ long) (http (Received long));
  check_message "an empty body" "HTTP 400" (http (Received ""));
  check_message "a body that never came" "HTTP 400 (response body not received)"
    (http Not_received_in_window)
;;

let test_provider_failure_keeps_its_reason () =
  check_message "the raw exception stays"
    "unknown_provider_failure:No_default_generator: unclassified transport exception"
    (ProviderFailure
       { kind = Unknown_provider_failure { reason = Some "No_default_generator" }
       ; message = "unclassified transport exception"
       })
;;

let () =
  Alcotest.run "provider_http_error"
    [ ( "to_message"
      , [ Alcotest.test_case "transport errors" `Quick test_transport_errors
        ; Alcotest.test_case "HTTP body" `Quick test_http_body
        ; Alcotest.test_case "provider failure" `Quick test_provider_failure_keeps_its_reason
        ] )
    ]
