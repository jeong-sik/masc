let () =
  Alcotest.run
    "provider http"
    (List.concat
       [ Test_api_common.suites
       ; Test_http_client_rules.suites
       ; Test_http_client_cache_owner.suites
       ; Test_http_client_diagnostics.suites
       ; Test_http_error.suites
       ; Test_http_response_headers.suites
       ; Test_http_retry_after.suites
       ; Test_final_response_bytes.suites
       ; Test_tracked_connection.suites
       ; Test_openai_error_envelope.suites
       ; Test_provider_wire_boundary.suites
       ; Test_retry_rules.suites
       ; Test_secret.suites
       ; Test_secret_redactor_rules.suites
       ; Test_provider_admission_state.suites
       ; Test_slot_scheduler.suites
       ])
;;
