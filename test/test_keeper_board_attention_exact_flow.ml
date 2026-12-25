let () =
  Alcotest.run
    "Keeper Board-attention exact flow"
    (List.concat
       [ Test_keeper_board_attention_exact_flow_lane.suites
       ; Test_keeper_board_attention_exact_flow_cli.suites
       ; Test_keeper_board_attention_exact_flow_events.suites
       ])
