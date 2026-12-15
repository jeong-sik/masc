(test
 (name test_keeper_mcp_content)
 (modules test_keeper_mcp_content keeper_mcp_form_cases keeper_mcp_pending_cases)
 (deps fixtures/connector-input-formats.json)
 (libraries masc_test_deps masc.keeper_identity mcp_protocol))
