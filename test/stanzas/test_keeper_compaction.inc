(test
 (name test_keeper_compaction)
 (modules test_keeper_compaction)
 (libraries
  masc
  masc_server
  alcotest
  masc.agent_core
  masc.agent_core.digest
  masc.agent_core.llm_provider
  fs_compat
  masc_types
  masc_core
  masc_string_util
  masc.masc_tool_blob_store
  masc.runtime
  masc.keeper_runtime
  eio
  eio_main
  sqlite3
  unix
  yojson))
