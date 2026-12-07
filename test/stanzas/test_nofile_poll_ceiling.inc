; #54638: the server's open-file soft limit stops at the macOS poll(2)
; ceiling, and a fiber can wait on the highest descriptor it can hold.
(test
 (name test_nofile_poll_ceiling)
 (modules test_nofile_poll_ceiling)
 (libraries alcotest masc.keeper_runtime eio_main eio.unix unix))
