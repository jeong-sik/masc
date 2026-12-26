let () =
  Alcotest.run
    "keeper pending queue current schema"
    (List.concat
       [ Test_keeper_event_queue_state_v2_durability.suites
       ; Test_keeper_event_queue_state_v2_state.suites
       ; Test_keeper_event_queue_state_v2_reads.suites
       ; Test_keeper_event_queue_state_v2_turns.suites
       ; Test_keeper_event_queue_state_v2_outbox.suites
       ])
