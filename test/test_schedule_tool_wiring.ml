let () =
  Alcotest.run "Schedule_tool_wiring"
    (List.concat
       [ Test_schedule_tool_wiring_create.suites
       ; Test_schedule_tool_wiring_calendar.suites
       ; Test_schedule_tool_wiring_update.suites
       ; Test_schedule_tool_wiring_cancel.suites
       ; Test_schedule_tool_wiring_reads.suites
       ])
