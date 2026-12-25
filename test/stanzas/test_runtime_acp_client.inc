(test
 (name test_runtime_acp_client)
 (modules
   test_runtime_acp_client
   test_runtime_acp_client_fixture
   test_runtime_acp_client_permissions
   test_runtime_acp_client_pool
   test_runtime_acp_client_profiles
   test_runtime_acp_client_protocol
   test_runtime_acp_client_protocol_layers
   test_runtime_acp_client_refusals
   test_runtime_acp_client_sessions)
 (deps fixtures/muse/muse-acp-1.4.25-two-runs.jsonl (source_tree %{workspace_root}/config/prompts))
 (libraries alcotest eio eio_main masc masc.agent_core masc.agent_core.digest masc.agent_core.llm_provider
  masc.config_dir_resolver masc.fs_compat masc.keeper_chat_operations masc.keeper_execution_scope
  masc.keeper_registry masc.keeper_runtime masc.masc_core masc.masc_log masc.masc_tool_blob_store masc.masc_types
  masc.prompt_registry masc.runtime masc.server masc.string_util masc_test_deps unix
  uri yojson))
