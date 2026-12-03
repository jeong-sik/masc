(rule
 (alias runtest-test_workspace_connection)
 (action
  (run python3 %{dep:test_workspace_connection.py}
   --binary %{dep:../bin/main_eio.exe}
   --shipped-config %{dep:../config/connection.toml})))
(alias (name runtest) (deps (alias runtest-test_workspace_connection)))
