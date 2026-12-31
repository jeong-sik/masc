; The commands as masc setup runs them: the real executable.
(rule
 (alias runtest-test_models_cli)
 (deps test_models_cli.py setup_cli_fixtures.py fixtures/official_client.py
       ../scripts/harness/lib/coding_eval_inputs.py
       ../bin/main_eio.exe hold_workspace_announcement.exe
       ../bin/keeper_capability_probe_cli.exe ../bin/masc_lane_cli_probe.exe)
 (action (run python3 %{dep:test_models_cli.py} %{dep:../bin/main_eio.exe}
   %{dep:hold_workspace_announcement.exe} %{dep:../bin/keeper_capability_probe_cli.exe}
   %{dep:../bin/masc_lane_cli_probe.exe})))

(alias
 (name runtest)
 (deps (alias runtest-test_models_cli)))
