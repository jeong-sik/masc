; A real ssh and sshd and the real shim. EIO_BACKEND=posix: the masc server runs
; on macOS, where Eio picks its posix backend.
(test
 (name test_keeper_ssh_connection)
 (modules test_keeper_ssh_connection)
 (enabled_if (= %{system} linux))
 (libraries masc_test_deps exec_ssh_protocol eio_main unix)
 (deps ../bin/masc_exec_shim.exe)
 (action
  (setenv EIO_BACKEND posix (run %{test} %{dep:../bin/masc_exec_shim.exe}))))
