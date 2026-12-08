; The read model of access changes: which records become an entry, what an
; entry holds, and how the ring pages. Pure checks, no workspace and no files.
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_change_view)
 (modules test_authz_change_view)
 (libraries masc_test_deps))
