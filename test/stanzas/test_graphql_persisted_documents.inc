(test
 (name test_graphql_persisted_documents)
 (modules test_graphql_persisted_documents)
 (deps ../dashboard/src/__generated__/persisted-documents.json)
 (libraries alcotest yojson eio_main bigstringaf digestif masc_test_deps
  masc.graphql_persisted_documents masc.graphql_hive_usage))
