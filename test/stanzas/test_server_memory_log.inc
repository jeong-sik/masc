; #30673: the server's periodic memory log line. Unread values are written
; unknown, never 0, and the resident size probe reads on the test host.
(test
 (name test_server_memory_log)
 (modules test_server_memory_log)
 (libraries masc_test_deps))
