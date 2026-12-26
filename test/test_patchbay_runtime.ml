(** Stage 2 live runtime unit tests for [Masc.Patchbay_runtime]. *)

let () =
  Alcotest.run "Patchbay_runtime"
    (List.concat
       [ Test_patchbay_runtime_routing.suites
       ; Test_patchbay_runtime_tasks.suites
       ; Test_patchbay_runtime_passage.suites
       ; Test_patchbay_runtime_fusion.suites
       ; Test_patchbay_runtime_kept_rows.suites
       ; Test_patchbay_runtime_unread.suites
       ])
