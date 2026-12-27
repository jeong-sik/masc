(test
 (name test_design_studio_mix)
 (modules test_design_studio_mix)
 (libraries alcotest design_studio_called design_studio_played eio eio.mock
  masc.design_studio_worker masc.lane_addon_call_context mcp_protocol yojson))
