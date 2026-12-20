(test
 (name test_runtime_gc_scope_and_purge)
 (modules test_runtime_gc_scope_and_purge)
 (libraries
  alcotest
  eio
  eio_main
  masc
  masc.attachment_store
  masc.board_handlers
  masc.config
  masc.config_dir_resolver
  masc.fs_compat
  masc.keeper_fork
  masc.masc_core
  masc.masc_process
  masc.masc_tool_blob_store
  masc.server
  masc.web_push
  masc_test_deps
  unix
  yojson))
