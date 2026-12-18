; keeper_identity_probe: what a provider's MCP server answers a request with
; no credential, before any Keeper attaches

(test
 (name test_keeper_identity_probe)
 (modules test_keeper_identity_probe)
 (libraries alcotest yojson masc masc.keeper_identity masc.mcp_client masc.http_client
  masc.mcp_transport_protocol))
