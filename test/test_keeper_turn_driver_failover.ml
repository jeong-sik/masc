let () =
  Alcotest.run
    "keeper_turn_driver_failover"
    (List.concat
       [ Test_keeper_turn_driver_failover_spare.suites
       ; Test_keeper_turn_driver_failover_lanes.suites
       ; Test_keeper_turn_driver_failover_documents.suites
       ; Test_keeper_turn_driver_failover_images.suites
       ; Test_keeper_turn_driver_failover_attempts.suites
       ; Test_keeper_turn_driver_failover_rests.suites
       ; Test_keeper_turn_driver_failover_refusals.suites
       ; Test_keeper_turn_driver_failover_retries.suites
       ; Test_keeper_turn_driver_failover_resumes.suites
       ])
