(test
 (name test_dashboard_rocq)
 (modules test_dashboard_rocq)
 (libraries alcotest rocq_fixture masc.dashboard_rocq masc.agent_core.digest masc.fs_compat unix yojson))
