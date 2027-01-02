(test
 (name test_design_studio_projects)
 (modules test_design_studio_projects)
 (deps ../addons/design-studio/guide.md ../dashboard/src/api/fixtures/design-studio-answers.json)
 (libraries alcotest design_studio_board_shapes design_studio_called design_studio_played eio masc.argument_shape
  masc.design_studio_worker masc.lane_addon_call_context masc.string_util yojson))
