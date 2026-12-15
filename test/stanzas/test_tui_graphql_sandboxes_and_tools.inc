(test
 (name test_tui_graphql_sandboxes_and_tools)
 (modules test_tui_graphql_sandboxes_and_tools)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/sandboxes_graphql/sandboxes_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/keeper_sandbox_graphql/keeper_sandbox_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/dashboard_tools_graphql/dashboard_tools_graphql.atd)
 (libraries
  alcotest
  masc.runtime
  masc_test_deps
  masc_tui_core
  masc_tui_protocol
  yojson))
