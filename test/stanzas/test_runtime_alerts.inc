(test
 (name test_runtime_alerts)
 (modules test_runtime_alerts)
 (libraries alcotest eio eio_main unix masc masc.fs_compat masc.masc_core masc.runtime
  masc.mac_login_session
  masc_server masc_test_deps))
