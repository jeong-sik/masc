(test
 (name test_design_studio_since)
 (modules test_design_studio_since)
 (deps ../dashboard/src/api/fixtures/design-studio-answers.json)
 (libraries alcotest design_studio_board_shapes design_studio_called design_studio_operated design_studio_played eio
  masc.argument_shape masc.design_studio_worker masc.lane_addon_call_context yojson))
