(test
 (name test_backend)
 (modules test_backend backend_store_fixture backend_publication_cases)
 (libraries
  alcotest
  eio
  eio.unix
  eio_main
  fd_read_exact
  masc.masc_backend
  masc.masc_workspace
  masc.masc_process
  masc.storage_locking
  masc.config_dir_resolver
  masc.fs_compat
  threads
  unix))
