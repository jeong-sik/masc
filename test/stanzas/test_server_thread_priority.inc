; The server's threads and domains get one fixed priority, and the processes
; it starts keep the ordinary one.
(test
 (name test_server_thread_priority)
 (modules test_server_thread_priority)
 (foreign_stubs
  (language c)
  (names test_server_thread_priority_stubs))
 (libraries
  alcotest
  eio
  eio.unix
  eio_main
  masc.masc_process
  masc.server_thread_priority
  threads.posix
  unix))
