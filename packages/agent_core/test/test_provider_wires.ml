let () =
  Alcotest.run
    "provider wires"
    (List.concat
       [ Test_backend_openai.suites
       ; Test_backend_openai_parse.suites
       ; Test_backend_openai_serialize.suites
       ; Test_backend_glm.suites
       ; Test_backend_ollama.suites
       ; Test_ollama_wire.suites
       ; Test_request_wire_ids.suites
       ; Test_request_wire_observer.suites
       ; Test_responses_stop_reason.suites
       ; Test_stop_reason_wire.suites
       ; Test_reasoning_dialect.suites
       ; Test_reasoning_history_projection.suites
       ; Test_tool_call_id_wire.suites
       ; Test_tool_call_input.suites
       ; Test_tool_result_projection.suites
       ; Test_cli_common_json.suites
       ; Test_utf8_sanitize.suites
       ])
;;
