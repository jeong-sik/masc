let () =
  Alcotest.run "runtime codex app-server"
    (List.concat
       [ Test_runtime_codex_app_server_items.suites
       ; Test_runtime_codex_app_server_accounts.suites
       ; Test_runtime_codex_app_server_turns.suites
       ; Test_runtime_codex_app_server_tools.suites
       ; Test_runtime_codex_app_server_threads.suites
       ; Test_runtime_codex_app_server_keeper.suites
       ; Test_runtime_codex_app_server_production.suites
       ; Test_runtime_codex_app_server_delivery.suites
       ])
