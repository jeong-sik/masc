(test
 (name test_keeper_resume_boundaries)
 (modules test_keeper_resume_boundaries)
 (libraries masc_test_deps exact_output_fixture masc.agent_core
  masc.keeper_chat_operations masc.keeper_registry eio_main fs_compat unix))
