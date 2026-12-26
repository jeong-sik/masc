; The checkpoint transaction refuses writes whose turn_count is
; older than the last saved one (stale-writer clobber guard, 2026-06-10
; voice incident).

(test
 (name test_keeper_checkpoint_stale_guard)
 (modules
   test_keeper_checkpoint_stale_guard
   test_keeper_checkpoint_stale_guard_encoding
   test_keeper_checkpoint_stale_guard_fixture
   test_keeper_checkpoint_stale_guard_history
   test_keeper_checkpoint_stale_guard_install
   test_keeper_checkpoint_stale_guard_reuse
   test_keeper_checkpoint_stale_guard_run_context
   test_keeper_checkpoint_stale_guard_summary
   test_keeper_checkpoint_stale_guard_watermark)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc_test_deps masc.keeper_checkpoint_ref))
