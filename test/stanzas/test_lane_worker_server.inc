(test
 (name test_lane_worker_server)
 (modules test_lane_worker_server)
 (libraries alcotest eio eio_main masc.lane_addon_call_context masc.lane_worker_server mcp_protocol mcp_protocol.eio
  yojson))
