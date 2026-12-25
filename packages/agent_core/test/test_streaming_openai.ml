(** Unit tests for OpenAI-compatible SSE streaming parser. *)

let () =
  Alcotest.run
    "streaming_openai"
    (List.concat
       [ Test_streaming_openai_chunks.suites
       ; Test_streaming_openai_events.suites
       ; Test_streaming_openai_responses.suites
       ])
