let () =
  Alcotest.run
    "keeper_board_attention_worker"
    (List.concat
       [ Test_keeper_board_attention_worker_claims.suites
       ; Test_keeper_board_attention_worker_failures.suites
       ; Test_keeper_board_attention_worker_recovery.suites
       ; Test_keeper_board_attention_worker_settlement.suites
       ])
