(test
 (name test_keeper_input_marker)
 (modules test_keeper_input_marker)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  masc_test_deps
  masc.keeper_chat_operations
  masc.keeper_runtime
  alcotest
  eio
  eio.unix
  eio_main
  unix))
