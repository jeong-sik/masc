(test
 (name test_keeper_decision_actor_log)
 (modules test_keeper_decision_actor_log)
 (libraries alcotest astring bigstringaf eio eio_main masc masc.keeper_runtime masc.keeper_identity masc.sse_event mcp_protocol
   yojson unix masc_test_deps))
