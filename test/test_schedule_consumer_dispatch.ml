let () =
  Alcotest.run "Schedule_consumer_dispatch"
    (List.concat
       [ Test_schedule_consumer_dispatch_occurrence.suites
       ; Test_schedule_consumer_dispatch_wake.suites
       ; Test_schedule_consumer_dispatch_cancel.suites
       ; Test_schedule_consumer_dispatch_recovery.suites
       ; Test_schedule_consumer_dispatch_reads.suites
       ])
