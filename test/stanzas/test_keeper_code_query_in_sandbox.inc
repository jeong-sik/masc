(test
 (name test_keeper_code_query_in_sandbox)
 (modules test_keeper_code_query_in_sandbox)
 (enabled_if (= %{system} linux))
 (libraries masc_test_deps masc.keeper_approval exec_ssh_protocol)
 (deps ../bin/masc_exec_shim.exe)
 (action (run %{test} %{dep:../bin/masc_exec_shim.exe})))
