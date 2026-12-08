; A locked update of an append-only JSONL file reads only the rows after the
; end its caller names under the lock.

(test
 (name test_fs_compat_update_after_cursor)
 (modules test_fs_compat_update_after_cursor)
 (libraries fs_compat alcotest unix threads.posix))
