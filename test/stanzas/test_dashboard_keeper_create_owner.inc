(test
 (name test_dashboard_keeper_create_owner)
 (modules test_dashboard_keeper_create_owner keeper_create_correction)
 (libraries masc masc.shared_types masc_server masc_test_deps alcotest yojson httpun eio eio_main
  masc_tui_core masc_tui_keymap masc_tui_protocol masc_tui_store))
