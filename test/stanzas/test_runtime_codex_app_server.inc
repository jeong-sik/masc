; The account HTTP suite also exercises the protocol from a personal
; account through to the last check before turn/start.
(library
 (name test_runtime_codex_app_server_fixture)
 (modules test_runtime_codex_app_server_fixture)
 (libraries closed_turns_fixture native_tool_outcome_fixture masc masc_test_deps masc.skill_snapshot))

(test
 (name test_runtime_codex_app_server)
 (modules
   test_runtime_codex_app_server
   test_runtime_codex_app_server_accounts
   test_runtime_codex_app_server_delivery
   test_runtime_codex_app_server_items
   test_runtime_codex_app_server_keeper
   test_runtime_codex_app_server_production
   test_runtime_codex_app_server_threads
   test_runtime_codex_app_server_tools
   test_runtime_codex_app_server_turns)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries test_runtime_codex_app_server_fixture closed_turns_fixture native_tool_outcome_fixture masc masc_test_deps masc.skill_snapshot))

(rule
 (alias runtest-test_runtime_codex_app_server_response_delivery)
 (action (run %{exe:test_runtime_codex_app_server.exe} test "response delivery")))

(rule
 (alias runtest-test_runtime_codex_app_server_last_projection)
 (action (run %{exe:test_runtime_codex_app_server.exe} test "last projection")))

(rule
 (alias runtest-test_keeper_codex_current_instructions)
 (action (run %{exe:test_runtime_codex_app_server.exe} test "standing instructions")))
