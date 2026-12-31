(test
 (name test_trpg_table_worker)
 (modules test_trpg_table_worker)
 (deps ../addons/trpg-table/lane.toml (glob_files ../addons/trpg-table/schemas/*.json))
 (libraries alcotest base64 eio eio_main masc masc.fs_compat masc.lane_worker_reply masc.trpg_table
  masc.trpg_table_worker mcp_protocol str unix yojson))
