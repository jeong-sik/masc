(test
 (name test_posix_spawn_process_mgr)
 (modules test_posix_spawn_process_mgr)
 (foreign_stubs
  (language c)
  (names test_posix_spawn_sigchld_thread_stubs))
 (libraries masc.masc_core masc.masc_process masc_string_util eio eio.unix eio_main alcotest unix yojson))
