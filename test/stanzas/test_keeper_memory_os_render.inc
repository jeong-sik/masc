; Per-file dune stanza for the keeper Memory OS recall rendering
; suite. Lives here per test/stanzas/README.md to avoid the
; conflict-runtime hotspot in the legacy grouped (tests ...) stanza.

(test
 (name test_keeper_memory_os_render)
 (modules test_keeper_memory_os_render)
 (libraries masc_test_deps masc alcotest))
