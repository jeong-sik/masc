; keeper_identity_resource: the documents an attached work service publishes
; beside its tools, read by the Keeper that attached it

(test
 (name test_keeper_identity_resource)
 (modules test_keeper_identity_resource)
 (libraries alcotest base64 str unix yojson eio eio_main eio.mock agent_core masc masc.server
   masc.http_client masc.keeper_identity masc.keeper_contract masc.attachment_store
   masc.keeper_runtime masc.tool_types masc.masc_tool_dispatch masc.mcp_client
   masc.mcp_transport_protocol masc.masc_eio_context masc.masc_core masc_test_deps))
