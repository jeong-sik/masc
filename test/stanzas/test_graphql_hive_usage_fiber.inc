(test
 (name test_graphql_hive_usage_fiber)
 (modules test_graphql_hive_usage_fiber)
 (libraries alcotest yojson cohttp-eio eio eio_main eio.mock graphql_parser
  masc.masc_eio_context masc.http_client masc.graphql_hive_publish
  masc.graphql_hive_usage masc.graphql_hive_report))
