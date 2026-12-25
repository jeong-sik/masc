let () =
  Alcotest.run
    "provider streams"
    (List.concat
       [ Test_openai_stream.suites
       ; Test_ollama_stream.suites
       ; Test_stream_terminals.suites
       ; Test_complete_stream.suites
       ; Test_complete_stream_error.suites
       ; Test_complete_stream_state.suites
       ; Test_http_stream_reader.suites
       ; Test_inline_reasoning_split_rules.suites
       ; Test_wire_observer_rules.suites
       ])
;;
