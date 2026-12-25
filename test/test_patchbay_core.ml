let () =
  Alcotest.run "patchbay_core"
    (List.concat
       [ Test_patchbay_core_groups.suites
       ; Test_patchbay_core_signals.suites
       ; Test_patchbay_core_files.suites
       ; Test_patchbay_core_engine.suites
       ; Test_patchbay_core_walks.suites
       ])
