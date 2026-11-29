; Memory molt requests join without loss, the uninstalled-receiver warning is
; logged once per budget, and per-id counters survive compaction (task-4202).
(test
 (name test_memory_convergence_invariants)
 (modules test_memory_convergence_invariants)
 (libraries alcotest masc masc_test_deps yojson unix))
