(test
 (name test_graphql_global_search)
 (modules test_graphql_global_search)
 (deps %{workspace_root}/schema.graphql)
 (libraries alcotest masc_test_deps masc.goal_measure))
