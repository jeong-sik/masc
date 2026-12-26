(test
 (name test_keeper_process_server_work)
 (modules test_keeper_process_server_work)
 (deps ../bin/main_eio.exe)
 (action (run %{test} %{dep:../bin/main_eio.exe}))
 (libraries masc masc.server keeper_process_fixture masc_test_deps yojson
  astring fmt alcotest eio_main unix))

