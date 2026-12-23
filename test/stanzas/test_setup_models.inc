; Step 2 of masc setup, against a stand-in and then the real executable.
(rule
 (alias runtest-test_setup_models)
 (deps test_setup_models.py setup_cli_fixtures.py fixtures/official_client.py
       fixtures/stand_in_masc.py ../scripts/install-runtime-setup.py ../bin/main_eio.exe)
 (action (run python3 %{dep:test_setup_models.py} --binary %{dep:../bin/main_eio.exe})))

(alias
 (name runtest)
 (deps (alias runtest-test_setup_models)))
