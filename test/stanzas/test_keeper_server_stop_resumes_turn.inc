(test
 (name test_keeper_server_stop_resumes_turn)
 (modules test_keeper_server_stop_resumes_turn)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc.server masc_test_deps exact_output_fixture masc.agent_core
  masc.keeper_chat_operations masc.keeper_registry sqlite3 eio_main fs_compat unix))
