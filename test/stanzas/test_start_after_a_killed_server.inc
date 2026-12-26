; A server that was killed while it held a workspace lock does not keep the
; next one from starting. The killed server is a process of its own: this
; executable, started again with a flag.

(test
 (name test_start_after_a_killed_server)
 (modules test_start_after_a_killed_server)
 (libraries masc_test_deps))
