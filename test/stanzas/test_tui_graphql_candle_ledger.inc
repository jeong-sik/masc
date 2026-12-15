(test
 (name test_tui_graphql_candle_ledger)
 (modules test_tui_graphql_candle_ledger)
 (deps
  %{workspace_root}/lib/masc_tui/protocol/candle_ledger_graphql/candle_ledger_graphql.atd)
 (libraries
  alcotest
  goal_measure_fixture
  masc.keeper_portrait
  masc.runtime
  masc_candle
  masc_candle_config
  masc_candle_store
  masc_test_deps
  masc_tui_core
  masc_tui_protocol
  yojson))
