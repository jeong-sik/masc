let () =
  Alcotest.run "masc_tui_keymap_matrix"
    (List.concat
       [ Test_keymap_axes.suites
       ; Test_keymap_journeys.suites
       ; Test_keymap_config_and_ime.suites
       ; Test_keymap_scroll_bounds.suites
       ; Test_keymap_reachability.suites
       ; Test_keymap_surface_guards.suites
       ; Test_keymap_ask_modal.suites
       ; Test_keymap_consistency.suites
       ])
