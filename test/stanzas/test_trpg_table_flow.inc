(test
 (name test_trpg_table_flow)
 (modules test_trpg_table_flow)
 (flags (:standard -w -4-9-42))
 (libraries alcotest masc.trpg_table masc.trpg_scene_laws masc.addon_records yojson)
 (deps
  fixtures/trpg_table/flow.jsonl
  (glob_files ../addons/trpg-table/prompts/*.md)))
