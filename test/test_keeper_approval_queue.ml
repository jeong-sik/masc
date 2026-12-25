let () =
  Alcotest.run
    "Keeper_approval_queue"
    (List.concat
       [ Test_keeper_approval_queue_submissions.suites
       ; Test_keeper_approval_queue_decisions.suites
       ; Test_keeper_approval_queue_retirement.suites
       ; Test_keeper_approval_queue_attempts.suites
       ; Test_keeper_approval_queue_snapshots.suites
       ; Test_keeper_approval_queue_replays.suites
       ; Test_keeper_approval_queue_audit.suites
       ])
