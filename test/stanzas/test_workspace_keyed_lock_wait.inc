; How fibers of one process wait for a keyed workspace lease:
; in-process waiters do not poll, and a nested acquisition still ends.

(test
 (name test_workspace_keyed_lock_wait)
 (modules test_workspace_keyed_lock_wait)
 (libraries masc_test_deps))
