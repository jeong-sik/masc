; The sign-in, key and PAT commands as a person runs them: the real executable.
(rule
 (alias runtest-test_login_cli)
 (deps test_login_cli.py ../bin/main_eio.exe hold_workspace_announcement.exe)
 (action (run python3 %{dep:test_login_cli.py} %{dep:../bin/main_eio.exe}
   %{dep:hold_workspace_announcement.exe})))

(alias
 (name runtest)
 (deps (alias runtest-test_login_cli)))
