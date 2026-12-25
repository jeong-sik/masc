; How fibers of one process take their turns at a keyed workspace lease on
; the filesystem backend: a release wakes the next one, a wait lasts as long as
; the turns before it, and only fibers that would wait for each other are
; refused.

(test
 (name test_workspace_keyed_lock_wait)
 (modules test_workspace_keyed_lock_wait)
 (libraries masc_test_deps))
