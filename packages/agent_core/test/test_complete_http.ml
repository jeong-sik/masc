(** HTTP-level tests for Complete module using mock cohttp-eio server.
    Tests one-shot complete and complete_stream.
    No real LLM calls — all responses are canned JSON. *)

let () =
  Alcotest.run
    "complete_http"
    (List.concat
       [ Test_complete_http_evidence.suites
       ; Test_complete_http_requests.suites
       ; Test_complete_http_refusals.suites
       ; Test_complete_http_deadlines.suites
       ; Test_complete_http_cache.suites
       ; Test_complete_http_metrics.suites
       ; Test_complete_http_streams.suites
       ; Test_complete_http_usage.suites
       ; Test_complete_http_gemini.suites
       ])
