; It publishes the access of its process itself, so it lists its libraries
; without masc_test_deps, which publishes one at start.
(test
 (name test_keeper_account_lending)
 (modules test_keeper_account_lending)
 (libraries alcotest eio eio.unix eio_main masc masc.agent_core.llm_provider masc.auth
  masc.fs_compat masc.keeper_process masc.keeper_runtime masc.runtime masc.server unix yojson))
