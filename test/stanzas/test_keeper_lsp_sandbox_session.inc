(test
 (name test_keeper_lsp_sandbox_session)
 (modules test_keeper_lsp_sandbox_session)
 (enabled_if (= %{system} linux))
 (libraries masc_test_deps exec_ssh_protocol)
 (deps ../bin/masc_exec_shim.exe)
 (action (run %{test} %{dep:../bin/masc_exec_shim.exe})))
