let () =
  Alcotest.run
    "provider_agnostic_reasoning_replay"
    (List.concat
       [ Test_provider_agnostic_reasoning_replay_context.suites
       ; Test_provider_agnostic_reasoning_replay_policy.suites
       ; Test_provider_agnostic_reasoning_replay_codecs.suites
       ; Test_provider_agnostic_reasoning_replay_prefix.suites
       ; Test_provider_agnostic_reasoning_replay_admitted.suites
       ])
