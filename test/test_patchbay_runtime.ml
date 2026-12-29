(** Stage 2 live runtime unit tests for [Masc.Patchbay_runtime]. *)

let () =
  match Sys.argv with
  | [|_; arg; base_path; stage|] when String.equal arg Test_patchbay_runtime_restart.argument ->
      Test_patchbay_runtime_restart.child ~base_path stage
  | _ ->
    Alcotest.run "Patchbay_runtime"
    (List.concat
       [ Test_patchbay_runtime_routing.suites
       ; Test_patchbay_runtime_tasks.suites
       ; Test_patchbay_runtime_passage.suites
       ; Test_patchbay_runtime_fusion.suites
       ; Test_patchbay_runtime_kept_rows.suites
       ; Test_patchbay_runtime_unread.suites
       ])
