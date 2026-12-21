(test
 (name test_graphql_hive_status)
 (modules test_graphql_hive_status)
 (libraries alcotest yojson eio_main masc_test_deps masc.graphql_hive_settings
  masc.graphql_hive_publish masc.graphql_hive_report masc.http_client))
