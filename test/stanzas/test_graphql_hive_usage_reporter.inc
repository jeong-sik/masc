(test
 (name test_graphql_hive_usage_reporter)
 (modules test_graphql_hive_usage_reporter)
 (libraries alcotest yojson str graphql_parser masc.http_client
  masc.graphql_hive_settings masc.graphql_hive_publish masc.graphql_hive_usage
  masc.graphql_hive_report))
