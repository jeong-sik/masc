(test
 (name test_trpg_table_worker)
 (modules test_trpg_table_worker)
 (deps fixtures/trpg_table/campaigns.jsonl)
 (libraries alcotest base64 eio eio_main masc.fs_compat masc.lane_addon_tool_result masc.lane_worker_reply masc.tool_types
  masc.trpg_table masc.trpg_table_worker mcp_protocol str unix yojson))
