let () =
  Alcotest.run
    "backend_openai_codec"
    (List.concat
       [ Test_backend_openai_codec_messages.suites
       ; Test_backend_openai_codec_usage.suites
       ; Test_backend_openai_codec_answers.suites
       ; Test_backend_openai_codec_responses.suites
       ; Test_backend_openai_codec_caching.suites
       ])
