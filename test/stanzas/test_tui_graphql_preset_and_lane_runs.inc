(test
 (name test_tui_graphql_preset_and_lane_runs)
 (modules test_tui_graphql_preset_and_lane_runs)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/preset_detail_graphql/preset_detail_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/lane_run_detail_graphql/lane_run_detail_graphql.atd)
 (libraries
  alcotest
  masc.runtime
  masc_test_deps
  masc_tui_core
  masc_tui_protocol
  yojson))
