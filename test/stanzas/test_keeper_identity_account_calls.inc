(test
 (name test_keeper_identity_account_calls)
 (modules test_keeper_identity_account_calls)
 (libraries alcotest unix yojson agent_core masc masc.server masc.http_client
   masc.keeper_identity masc.keeper_contract masc.keeper_runtime masc.tool_types
   masc.mcp_client masc.mcp_transport_protocol masc_test_deps))
