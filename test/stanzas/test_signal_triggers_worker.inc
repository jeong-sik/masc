(test
 (name test_signal_triggers_worker)
 (modules test_signal_triggers_worker)
 (libraries alcotest eio eio.unix eio_main masc.addon_worker masc.lane_action_wire
  masc.signal_triggers_worker mcp_protocol mcp_protocol.eio yojson))
