; What the operator is answered is read as the board reads it, whose words stand in this file.

(test
 (name test_design_studio_import)
 (modules test_design_studio_import)
 (deps ../dashboard/src/api/fixtures/design-studio-answers.json)
 (libraries alcotest design_studio_board_shapes design_studio_called design_studio_played eio masc.argument_shape
  masc.design_studio_worker masc.lane_addon_call_context yojson))
