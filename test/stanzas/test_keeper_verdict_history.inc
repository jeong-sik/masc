(test
 (name test_keeper_verdict_history)
 (modules test_keeper_verdict_history)
 (libraries alcotest masc_test_deps masc.keeper_event_queue_transition_laws
  masc.storage_locking threads.posix unix))
