(test
 (name test_keeper_lending)
 (modules test_keeper_lending)
 (libraries masc_test_deps masc.server masc.keeper_process masc.runtime masc.agent_core.llm_provider
  alcotest eio eio_main yojson))
