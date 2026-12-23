(test
 (name test_trpg_table_log)
 (modules test_trpg_table_log)
 (deps (source_tree fixtures/trpg_table))
 (libraries alcotest masc.addon_records masc.trpg_table yojson))
