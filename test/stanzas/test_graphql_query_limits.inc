(test
 (name test_graphql_query_limits)
 (modules test_graphql_query_limits)
 (deps
  ../dashboard/src/__generated__/persisted-documents.json)
 (libraries alcotest masc_test_deps graphql_parser yojson))
