; Stage 3a of RFC the-registry-knows-who-reads-each-field (§3.4): coordinates
; and normalized text against fixtures that Hive's own code wrote
; (scripts/graphql-hive-usage-reference/generate.mjs).

(test
 (name test_graphql_hive_usage)
 (modules test_graphql_hive_usage)
 (deps
  (glob_files fixtures/graphql_hive_usage/*.json))
 (libraries alcotest yojson graphql_parser masc masc.graphql_hive_usage))
