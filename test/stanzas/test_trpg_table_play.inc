(test
 (name test_trpg_table_play)
 (modules test_trpg_table_play)
 (deps (glob_files ../addons/trpg-table/prompts/*.md))
 (libraries alcotest masc.addon_records masc.fs_compat masc.trpg_campaigns_laws masc.trpg_table yojson))
