(test
 (name test_graphql_turn_diagnostics)
 (modules test_graphql_turn_diagnostics)
 (deps %{workspace_root}/schema.graphql)
 (libraries alcotest masc_test_deps))
