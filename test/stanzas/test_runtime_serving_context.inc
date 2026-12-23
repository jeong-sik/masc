(rule
 (alias runtest-test_runtime_serving_context)
 (deps test_runtime_serving_context.py ../bin/main_eio.exe)
 (action (run python3 %{dep:test_runtime_serving_context.py} --binary %{dep:../bin/main_eio.exe})))

(alias
 (name runtest)
 (deps (alias runtest-test_runtime_serving_context)))
