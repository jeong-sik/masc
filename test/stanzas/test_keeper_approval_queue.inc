(test
 (name test_keeper_approval_queue)
 (modules
   test_keeper_approval_queue
   test_keeper_approval_queue_attempts
   test_keeper_approval_queue_audit
   test_keeper_approval_queue_decisions
   test_keeper_approval_queue_fixture
   test_keeper_approval_queue_replays
   test_keeper_approval_queue_retirement
   test_keeper_approval_queue_snapshots
   test_keeper_approval_queue_submissions)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries alcotest masc masc.keeper_approval masc.keeper_checkpoint_ref masc_test_deps eio_main))

(test
 (name test_keeper_gate_workspace_alias)
 (modules test_keeper_gate_workspace_alias)
 (libraries alcotest masc masc.keeper_approval masc_test_deps))

(test
 (name test_keeper_gate_carried_grant)
 (modules test_keeper_gate_carried_grant)
 (libraries alcotest masc masc.keeper_approval masc_test_deps))

(test
 (name test_keeper_gate_judge_lanes)
 (modules test_keeper_gate_judge_lanes)
 (libraries alcotest masc masc.keeper_approval masc_test_deps))

(test
 (name test_keeper_native_continuation_projection)
 (modules test_keeper_native_continuation_projection)
 (libraries alcotest masc masc.keeper_approval masc_test_deps))
