(test
 (name test_keeper_fork)
 (modules test_keeper_fork)
 (libraries masc.keeper_fork masc.keeper_scheduling_laws alcotest eio eio_main sqlite3 unix yojson))

(test
 (name test_keeper_fork_intake)
 (modules test_keeper_fork_intake)
 (libraries alcotest masc.keeper_runtime masc.keeper_registry unix yojson masc.fs_compat))

(test
 (name test_keeper_fork_routing)
 (modules test_keeper_fork_routing)
 (libraries alcotest masc masc.keeper_fork masc.keeper_registry masc.keeper_runtime masc.keeper_scheduling_laws unix yojson))

(test
 (name test_keeper_fork_radio)
 (modules test_keeper_fork_radio)
 (libraries masc.keeper_fork alcotest eio eio_main unix yojson))

(test
 (name test_keeper_fork_pressure)
 (modules test_keeper_fork_pressure)
 (libraries masc.keeper_fork masc.keeper_scheduling_laws alcotest eio eio_main unix))

(library
 (name keeper_fork_workload)
 (modules keeper_fork_workload)
 (libraries masc masc.keeper_runtime masc.keeper_fork masc.keeper_scheduling_laws masc.fs_compat eio eio_main eio.unix unix mtime mtime.clock))

(executable
 (name bench_keeper_fork)
 (modules bench_keeper_fork)
 (libraries keeper_fork_workload eio eio_main))

(library
 (name keeper_fork_lab)
 (modules keeper_fork_lab)
 (libraries masc masc_test_deps masc.keeper_fork masc.keeper_runtime unix yojson))

(library
 (name keeper_fork_evidence_trial)
 (modules keeper_fork_evidence_trial)
 (libraries keeper_fork_workload masc.keeper_fork masc.json_field eio eio.unix unix yojson mtime mtime.clock))

(library
 (name keeper_fork_evidence_score)
 (modules keeper_fork_evidence_score)
 (libraries keeper_fork_workload keeper_fork_evidence_trial masc.json_field yojson))

(test
 (name test_keeper_fork_gateway)
 (modules test_keeper_fork_gateway)
 (libraries keeper_fork_lab masc masc_test_deps masc.keeper_fork masc.keeper_runtime
   masc.keeper_chat_operations masc.keeper_scheduling_laws masc.ag_ui))

(executable
 (name test_keeper_fork_loopback)
 (modules test_keeper_fork_loopback)
 (libraries keeper_fork_workload keeper_fork_evidence_trial keeper_fork_evidence_score keeper_fork_lab masc masc_test_deps masc.keeper_fork masc.keeper_scheduling_laws
  masc.masc_core masc.masc_random_id masc.runtime masc.keeper_runtime eio eio_main eio.unix yojson))

(test
 (name test_keeper_fork_report)
 (modules test_keeper_fork_report)
 (libraries masc.keeper_fork masc.keeper_scheduling_laws alcotest unix yojson sqlite3))

(test
 (name test_keeper_fork_timeline)
 (modules test_keeper_fork_timeline)
 (libraries masc masc.keeper_runtime masc.keeper_fork masc.keeper_scheduling_laws masc.fs_compat
  alcotest eio eio_main unix yojson sqlite3))

; The installer, station and Keeper exchange their own declarations and
; messages. Reuse the timeline executable with its private station peer.
(rule
 (alias runtest-test_keeper_fork_station)
 (deps ../addons/radio/recording-approval.sql
       ../addons/radio/receiver-inputs.toml
       ../addons/radio/playout-tail.sql
       ../addons/radio/queue-order.sql ../addons/radio/queue-songs.sql
       ../addons/tests/radio_fixture.py ../addons/tests/radio_script_desk_case.py
       ../addons/protocol.py (glob_files ../addons/radio/*.py)
       ../addons/radio/clock-material.toml ../addons/radio/patchbay.toml
       ../addons/radio/site-routes.toml ../addons/radio/weather-points.toml
       ../addons/radio/traffic-bulletin.toml ../addons/radio/weather-bulletin.toml
       ../addons/radio/news-sources.toml)
 (action
  (run python3 -E -S -B %{dep:../addons/tests/keeper_fork_station.py}
   %{exe:test_keeper_fork_timeline.exe} %{exe:../bin/masc_addon_worker.exe})))

(alias (name runtest) (deps (alias runtest-test_keeper_fork_station)))

(test
 (name test_keeper_fork_observation)
 (modules test_keeper_fork_observation)
 (libraries masc masc.masc_types masc.keeper_fork masc.keeper_scheduling_laws
  masc.fs_compat alcotest unix yojson))

(test
 (name test_keeper_fork_basis)
 (modules test_keeper_fork_basis)
 (libraries masc masc_test_deps masc.keeper_fork goal_measure_fixture masc.goal_measure))

(test
 (name test_keeper_fork_channel_once)
 (modules test_keeper_fork_channel_once)
 (libraries keeper_fork_lab masc masc_test_deps masc.server masc.gate masc.keeper_fork
   masc.keeper_runtime masc.keeper_chat_operations masc.keeper_scheduling_laws masc.ag_ui
   alcotest eio yojson))

(test
 (name test_keeper_fork_transcript)
 (modules test_keeper_fork_transcript)
 (libraries masc masc_test_deps masc.keeper_fork masc.keeper_scheduling_laws masc.keeper_runtime masc.keeper_chat_delivery_identity masc.keeper_chat_operations masc.ag_ui masc.outside_text_laws yojson unix))

(test
 (name test_keeper_fork_workload)
 (modules test_keeper_fork_workload)
 (libraries keeper_fork_workload keeper_fork_evidence_trial keeper_fork_evidence_score masc.keeper_fork masc.keeper_scheduling_laws masc.fs_compat eio eio_main alcotest yojson))

(test
 (name test_keeper_fork_reply)
 (modules test_keeper_fork_reply)
 (libraries masc masc_test_deps masc.server masc.gate masc.http_client masc.keeper_fork masc.fs_compat alcotest eio
  eio_main yojson))
