let () =
  Alcotest.run "keeper_chat_slack"
    (List.concat
       [ Test_keeper_chat_slack_blocks.suites
       ; Test_keeper_chat_slack_settlement.suites
       ; Test_keeper_chat_slack_stream.suites
       ; Test_keeper_chat_slack_stream_ends.suites
       ; Test_keeper_chat_slack_sessions.suites
       ; Test_keeper_chat_slack_threads.suites
       ])
