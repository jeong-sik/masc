(test
 (name test_mcp_client)
 (modules test_mcp_client mcp_client_input_cases mcp_client_listen_cases)
 (libraries alcotest yojson mcp_protocol eio eio_main masc.mcp_client masc.masc_core masc.http_client
   masc.mcp_transport_protocol masc.monotonic_deadline))
