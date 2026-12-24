(test
 (name test_trpg_table_screen)
 (modules test_trpg_table_screen)
 (deps fixtures/trpg_table/layout.json)
 (libraries alcotest masc.trpg_table uucp yojson))
