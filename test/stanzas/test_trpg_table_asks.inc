(test
 (name test_trpg_table_asks)
 (modules test_trpg_table_asks)
 (deps fixtures/trpg_table/campaigns.jsonl)
 (libraries alcotest masc.addon_records masc.trpg_table yojson))
