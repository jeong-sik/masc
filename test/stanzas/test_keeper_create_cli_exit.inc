(rule
 (alias runtest-test_keeper_create_cli_exit)
 (deps test_keeper_create_cli_exit.py ../bin/main_eio.exe)
 (action (run python3 %{dep:test_keeper_create_cli_exit.py} %{dep:../bin/main_eio.exe})))
(alias (name runtest) (deps (alias runtest-test_keeper_create_cli_exit)))
