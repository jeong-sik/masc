let () =
  Alcotest.run "keeper_chat_store"
    (List.concat
       [ Test_keeper_chat_store_row_contract.suites
       ; Test_keeper_chat_store_redaction.suites
       ; Test_keeper_chat_store_window.suites
       ; Test_keeper_chat_store_exchange.suites
       ; Test_keeper_chat_store_passive.suites
       ; Test_keeper_chat_store_failures.suites
       ; Test_keeper_chat_store_delivery.suites
       ; Test_keeper_chat_store_approvals.suites
       ; Test_keeper_chat_store_history_json.suites
       ])
