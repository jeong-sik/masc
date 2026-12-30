(test
 (name test_deployment_store_directories)
 (modules test_deployment_store_directories)
 (libraries masc_test_deps masc.browser_lane masc.keeper_client_tool_outbox_codec)
 (deps ../bin/deployment_preflight_helper.exe (source_tree %{workspace_root}/config/prompts))
 (action
  (setenv MASC_TEST_DEPLOYMENT_PREFLIGHT_EXE %{dep:../bin/deployment_preflight_helper.exe}
   (run %{test}))))
