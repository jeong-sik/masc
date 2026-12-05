; How fibers of one process wait for a keyed workspace lease on the
; filesystem backend: a release wakes them, and a wait still ends.

(test
 (name test_workspace_keyed_lock_wait)
 (modules test_workspace_keyed_lock_wait)
 (libraries masc_test_deps))
