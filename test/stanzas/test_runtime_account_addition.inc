(test
 (name test_runtime_account_addition)
 (modules test_runtime_account_addition)
 (libraries alcotest masc.runtime)
 (action
  (setenv MASC_TEST_RUNTIME_SEED %{dep:../config/runtime.toml}
   (run %{test}))))
