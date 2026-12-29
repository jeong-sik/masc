(test
 (name test_server_discord_turn_context)
 (modules test_server_discord_turn_context)
 (libraries
  alcotest
  astring
  eio
  eio_main
  fs_compat
  masc
  masc.attachment_store
  masc.auth
  masc.config
  masc.gate
  masc.keeper_chat_delivery_identity
  masc.keeper_chat_operations
  masc.keeper_runtime
  masc.masc_core
  masc.masc_tool_blob_store
  masc.outside_text_laws
  masc.server
  masc_test_deps
  sqlite3
  unix
  yojson
  masc.agent_core.digest))
