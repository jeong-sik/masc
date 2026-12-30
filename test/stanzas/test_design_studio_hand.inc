(test
 (name test_design_studio_hand)
 (modules test_design_studio_hand)
 (deps ../dashboard/src/api/fixtures/design-studio-answers.json)
 (libraries alcotest design_studio_board_shapes design_studio_called design_studio_played eio
  masc.design_studio_worker masc.lane_addon_call_context yojson))
