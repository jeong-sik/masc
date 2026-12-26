(test
 (name test_keeper_process)
 (modules test_keeper_process)
 (deps ../bin/main_eio.exe)
 (action (run %{test} %{dep:../bin/main_eio.exe}))
 (libraries masc_schedule masc.server masc.keeper_process keeper_process_fixture
  masc_test_deps astring eio_main unix))
