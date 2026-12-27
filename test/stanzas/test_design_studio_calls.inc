(library
 (name design_studio_called)
 (modules design_studio_called)
 (libraries alcotest base64 design_studio_played eio eio.mock masc.argument_shape masc.design_studio_worker
  masc.lane_addon_call_context masc.string_util mcp_protocol yojson))

(test
 (name test_design_studio_calls)
 (modules test_design_studio_calls)
 (libraries alcotest design_studio_called design_studio_played eio masc.design_studio_worker masc.fs_compat
  masc.lane_addon_call_context masc.string_util mcp_protocol yojson))
