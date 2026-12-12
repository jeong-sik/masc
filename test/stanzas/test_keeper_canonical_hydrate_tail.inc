(test
 (name test_keeper_canonical_hydrate_tail)
 (modules test_keeper_canonical_hydrate_tail)
 (libraries
  masc
  masc_server
  alcotest
  masc.agent_core
  masc.agent_core.llm_provider
  fs_compat
  masc_types
  masc_core
  masc_string_util
  masc.masc_tool_blob_store
  masc.runtime
  eio
  eio_main
  sqlite3
  unix
  yojson))
