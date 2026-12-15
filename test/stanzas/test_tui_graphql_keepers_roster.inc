(test
 (name test_tui_graphql_keepers_roster)
 (modules test_tui_graphql_keepers_roster)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/keepers_roster_graphql/keepers_roster_graphql.atd)
 (libraries
  alcotest
  masc.dated_jsonl
  masc.runtime
  masc.shared_types
  masc_test_deps
  masc_tui_core
  masc_tui_protocol
  yojson))
