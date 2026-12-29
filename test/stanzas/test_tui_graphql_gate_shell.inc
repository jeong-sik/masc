(test
 (name test_tui_graphql_gate_shell)
 (modules test_tui_graphql_gate_shell)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/dashboard_shell_graphql/dashboard_shell_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/keeper_asks_graphql/keeper_asks_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/scheduled_automation_page_graphql/scheduled_automation_page_graphql.atd
  %{workspace_root}/lib/masc_tui/protocol/scheduled_automation_detail_graphql/scheduled_automation_detail_graphql.atd)
 (libraries masc_test_deps masc.config_dir_resolver masc_schedule masc_tui_core masc_tui_protocol yojson))
