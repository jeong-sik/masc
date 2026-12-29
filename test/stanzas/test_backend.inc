(library
 (name backend_store_fixture)
 (modules backend_store_fixture)
 (libraries alcotest eio eio_main masc.masc_backend masc.masc_workspace))

(test
 (name test_backend)
 (modules test_backend backend_publication_cases)
 (libraries
  backend_store_fixture
  alcotest
  eio
  eio.unix
  eio_main
  fd_read_exact
  masc.masc_backend
  masc.masc_workspace
  masc.monotonic_deadline
  masc.masc_process
  masc.storage_locking
  masc.config_dir_resolver
  masc.fs_compat
  threads
  unix))

(test
 (name test_dashboard_reads)
 (modules test_dashboard_reads)
 (libraries
  alcotest
  backend_store_fixture
  eio
  masc.dashboard
  masc.fs_compat
  masc.masc_backend
  masc.masc_workspace
  masc.storage_locking
  unix))
