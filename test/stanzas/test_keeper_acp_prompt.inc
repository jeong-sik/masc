(test
 (name test_keeper_acp_prompt)
 (modules test_keeper_acp_prompt)
 (deps %{workspace_root}/config/prompts/keeper.md)
 (libraries alcotest eio eio_main masc masc.agent_core masc.agent_core.digest
  masc.fs_compat masc.keeper_runtime masc.masc_tool_blob_store masc.runtime masc.string_util))
