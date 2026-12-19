(test
 (name test_webhook_worker)
 (modules test_webhook_worker)
 (libraries alcotest eio eio.unix eio_main masc.addon_worker masc.lane_action_wire
  masc.webhook_worker mcp_protocol mcp_protocol.eio yojson))
