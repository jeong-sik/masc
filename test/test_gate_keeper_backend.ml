let () =
  Alcotest.run "Gate_keeper_backend"
    (List.concat
       [ Test_gate_keeper_backend_requests.suites
       ; Test_gate_keeper_backend_multimodal.suites
       ; Test_gate_keeper_backend_tools.suites
       ; Test_gate_keeper_backend_text.suites
       ; Test_gate_keeper_backend_media.suites
       ; Test_gate_keeper_backend_ends.suites
       ])
