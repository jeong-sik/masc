let () =
  Alcotest.run
    "keeper owner"
    (List.concat
       [ Test_keeper_owner_waits.suites
       ; Test_keeper_owner_commands.suites
       ; Test_keeper_owner_slot.suites
       ; Test_keeper_owner_stops.suites
       ; Test_keeper_owner_restarts.suites
       ; Test_keeper_owner_retries.suites
       ; Test_keeper_owner_recovery.suites
       ; Test_keeper_owner_submissions.suites
       ; Test_keeper_owner_inventory.suites
       ])
