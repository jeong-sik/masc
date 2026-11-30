; Per-file dune stanza for the git setup Bootstrap plants under a Keeper's
; root on a remote_ssh endpoint. Lives here per test/stanzas/README.md to
; avoid the conflict-runtime hotspot in the legacy grouped (tests ...) stanza.

(test
 (name test_keeper_remote_git_config)
 (modules test_keeper_remote_git_config)
 (libraries masc_test_deps alcotest))
