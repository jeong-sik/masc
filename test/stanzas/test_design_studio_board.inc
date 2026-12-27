(library
 (name design_studio_board_shapes)
 (modules design_studio_board_shapes)
 (libraries masc.argument_shape masc.design_studio_worker yojson))

(library
 (name design_studio_operated)
 (modules design_studio_operated)
 (libraries alcotest design_studio_called design_studio_played eio masc.argument_shape masc.design_studio_worker
  masc.lane_addon_call_context mcp_protocol yojson))

(test
 (name test_design_studio_board)
 (modules test_design_studio_board)
 (deps ../dashboard/src/api/fixtures/design-studio-answers.json)
 (libraries alcotest base64 design_studio_board_shapes design_studio_called design_studio_operated
  design_studio_played eio masc.argument_shape masc.design_studio_worker masc.fs_compat masc.lane_addon_call_context
  mcp_protocol yojson))
