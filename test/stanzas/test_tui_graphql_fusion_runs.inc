(test
 (name test_tui_graphql_fusion_runs)
 (modules test_tui_graphql_fusion_runs)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/fusion_runs_graphql/fusion_runs_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/fusion_run_detail_graphql/fusion_run_detail_graphql.atd)
 (libraries
  alcotest
  masc.fusion_core
  masc_test_deps
  masc_tui_protocol
  uri
  yojson))
