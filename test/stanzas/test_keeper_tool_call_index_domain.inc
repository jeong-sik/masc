(test
 (name test_keeper_tool_call_index_domain)
 (modules test_keeper_tool_call_index_domain)
 (libraries
  alcotest
  dated_jsonl
  eio
  eio_main
  masc
  masc.agent_core.digest
  masc.agent_observation
  masc.fs_compat
  masc.masc_core
  sqlite3
  unix
  yojson))
