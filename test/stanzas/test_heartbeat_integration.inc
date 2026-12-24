(test
 (name test_heartbeat_integration)
 (modules test_heartbeat_integration)
 (libraries masc_test_deps masc masc.config masc.outside_text_laws fs_compat alcotest eio eio_main unix))
