let () =
  Alcotest.run "Schedule_store"
    (List.concat
       [ Test_schedule_store_definitions.suites
       ; Test_schedule_store_retention.suites
       ; Test_schedule_store_corruption.suites
       ; Test_schedule_store_finished.suites
       ; Test_schedule_store_due.suites
       ])
