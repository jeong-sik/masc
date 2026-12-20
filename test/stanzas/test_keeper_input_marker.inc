(test
 (name test_keeper_input_marker)
 (modules test_keeper_input_marker)
 (libraries
  masc_test_deps
  masc.keeper_chat_operations
  masc.keeper_runtime
  alcotest
  eio
  eio.unix
  eio_main
  unix))
