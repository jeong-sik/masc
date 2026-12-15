(test
 (name test_tui_graphql_keepers_gate_artifacts)
 (modules test_tui_graphql_keepers_gate_artifacts)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/keeper_turns_graphql/keeper_turns_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/dashboard_gate_graphql/dashboard_gate_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/published_artifacts_graphql/published_artifacts_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/published_artifact_graphql/published_artifact_graphql.atd)
 (libraries
  alcotest
  masc.keeper_approval
  masc_test_deps
  masc_tui_core
  masc_tui_protocol
  yojson))
