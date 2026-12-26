(test
 (name test_keeper_process)
 (modules test_keeper_process)
 (deps ../bin/main_eio.exe)
 (action (run %{test} %{dep:../bin/main_eio.exe}))
 (libraries masc_test_deps masc_schedule masc.server masc.keeper_process exact_output_fixture
  process_test_workspace astring eio_main unix))
