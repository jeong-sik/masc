(test
 (name test_trpg_table_calls)
 (modules test_trpg_table_calls)
 (flags (:standard -w -4-9-32-42))
 (libraries alcotest eio_main masc.trpg_table masc.trpg_table_worker masc.trpg_turn_laws masc.addon_records mcp_protocol yojson)
 (deps
  fixtures/trpg_table/worker.jsonl
  fixtures/trpg_table/tools.json
  fixtures/trpg_table/layout-python.json))
