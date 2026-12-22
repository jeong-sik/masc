; Step 2 of masc setup, against a stand-in.
(rule
 (alias runtest-test_setup_models)
 (deps test_setup_models.py fixtures/stand_in_masc.py ../scripts/install-runtime-setup.py)
 (action (run python3 %{dep:test_setup_models.py})))

(alias
 (name runtest)
 (deps (alias runtest-test_setup_models)))
