(test
 (name test_keeper_codex_tool_outbox_wake)
 (modules test_keeper_codex_tool_outbox_wake)
 (libraries masc_test_deps masc masc.masc_log alcotest eio eio_main unix))

(test
 (name test_keeper_tool_result_batch)
 (modules test_keeper_tool_result_batch)
 (libraries alcotest masc.keeper_runtime masc.keeper_registry))
