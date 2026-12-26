; mcp_client_offer: resources read from somebody else's MCP server

(test
 (name test_mcp_client_offer)
 (modules test_mcp_client_offer)
 (libraries alcotest yojson masc.mcp_client masc.http_client masc.mcp_transport_protocol))
