let () =
  Alcotest.run "browser_ego_peer"
    (List.concat
       [ Test_browser_ego_peer_spaces.suites
       ; Test_browser_ego_peer_input.suites
       ; Test_browser_ego_peer_looks.suites
       ; Test_browser_ego_peer_reads.suites
       ; Test_browser_ego_peer_transfers.suites
       ; Test_browser_ego_peer_navigation.suites
       ])
