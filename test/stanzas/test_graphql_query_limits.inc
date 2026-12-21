(test
 (name test_graphql_query_limits)
 (modules test_graphql_query_limits)
 (deps
  (glob_files ../dashboard/src/__generated__/*.graphql.ts))
 (libraries alcotest masc_test_deps graphql_parser yojson))
