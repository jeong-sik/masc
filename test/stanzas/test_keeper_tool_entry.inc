(test
 (name test_keeper_tool_entry)
 (modules test_keeper_tool_entry)
 (libraries
  masc_test_deps
  masc.auth
  masc.keeper_chat_delivery_identity
  masc.keeper_runtime
  masc.outside_text_laws
  masc.runtime
  alcotest
  eio_main
  unix
  yojson))
