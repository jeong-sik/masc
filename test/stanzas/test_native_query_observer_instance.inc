(test
 (name test_native_query_observer_instance)
 (modules test_native_query_observer_instance server_connector_change_cases)
 (libraries masc masc_test_deps masc.server masc.tool_metrics_store masc.fs_compat masc.sse_wire
   masc.mcp_client masc.mcp_transport_protocol masc.keeper_identity yojson
   alcotest bigstringaf eio eio_main httpun unix))
