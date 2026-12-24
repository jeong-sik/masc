(test
 (name test_keeper_identity_tools)
 (modules test_keeper_identity_tools keeper_catalog_watch_cases)
 (libraries alcotest str unix yojson eio eio_main eio.mock agent_core masc masc.http_client
   masc.keeper_identity masc.masc_eio_context masc.mcp_client
   masc.outside_text_laws
   masc.mcp_transport_protocol masc.tool_types masc.masc_core))
