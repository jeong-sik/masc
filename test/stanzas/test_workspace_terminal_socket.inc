; The VM terminal's socket over the production route: after HTTP 101 it judges
; the named Keeper against the session that opened it.

(test
 (name test_workspace_terminal_socket)
 (modules test_workspace_terminal_socket)
 (libraries masc_test_deps gluten ws-direct-core))
