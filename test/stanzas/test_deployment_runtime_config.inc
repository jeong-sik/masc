(test
 (name test_deployment_runtime_config)
 (modules test_deployment_runtime_config)
 (libraries masc_test_deps masc.toml_line_editor)
 (deps ../bin/deployment_preflight_helper.exe ../config/runtime.toml
  fixtures/runtime-v0.89.0.toml)
 (action
  (setenv MASC_TEST_DEPLOYMENT_PREFLIGHT_EXE %{dep:../bin/deployment_preflight_helper.exe}
   (setenv MASC_TEST_RUNTIME_SEED %{dep:../config/runtime.toml}
    (setenv MASC_TEST_RUNTIME_SEED_0_89 %{dep:fixtures/runtime-v0.89.0.toml}
     (run %{test}))))))
