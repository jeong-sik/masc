; The Play seat lock: a second holder waits, an alias shares it, and a lock
; that cannot be prepared runs nothing.

(test
 (name test_play_seat_lock)
 (modules test_play_seat_lock)
 (action (run %{test}))
 (libraries masc_test_deps alcotest masc eio eio_main fs_compat unix))
