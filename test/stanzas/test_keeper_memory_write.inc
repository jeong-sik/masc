; Per-file dune stanza for the keeper Memory write runtime
; validation suite. Lives here per
; test/stanzas/README.md to avoid the conflict-runtime hotspot
; in the legacy grouped (tests ...) stanza.

(test
 (name test_keeper_memory_write)
 (modules
   keeper_question_experiment
   test_keeper_memory_write
   test_keeper_memory_write_commits
   test_keeper_memory_write_failures
   test_keeper_memory_write_fixture
   test_keeper_memory_write_question
   test_keeper_memory_write_recall
   test_keeper_memory_write_search
   test_keeper_memory_write_sources)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries closed_turns_fixture masc_test_deps masc masc_tool_blob_store
  exact_output_fixture masc.runtime alcotest base64 cohttp eio eio_main))
