; Per-file dune stanza for the history tail readers: what they answer for a
; regular file, from an Eio fiber, and that a path which is not a regular
; file is refused without waiting. Lives here per test/stanzas/README.md to
; avoid the conflict-runtime hotspot in the legacy grouped (tests ...) stanza.

(test
 (name test_keeper_memory_recall_tail)
 (modules test_keeper_memory_recall_tail)
 (libraries masc_test_deps masc alcotest eio eio_main))
