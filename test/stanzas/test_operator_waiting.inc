; What begins to wait for the operator is told to the desktop of the server's
; host, and the notice goes when the wait ends.

(test
 (name test_operator_waiting)
 (modules test_operator_waiting)
 (libraries goal_measure_fixture masc.goal_measure alcotest eio eio_main unix masc
  masc.fs_compat masc.masc_types masc_goal masc_server masc_test_deps masc_workspace yojson))
