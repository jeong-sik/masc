(test
 (name test_keeper_process_lending)
 (modules test_keeper_process_lending)
 (deps ../bin/main_eio.exe)
 (action (run %{test} %{dep:../bin/main_eio.exe}))
 (libraries masc_test_deps masc.server masc.keeper_process masc.runtime masc.agent_core.llm_provider
  process_test_workspace alcotest astring cohttp cohttp-eio eio_main unix uri yojson))
