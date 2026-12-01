; What the shared Board answers: the chosen posts, comments and sub-boards, the
; columns the RFC lists, and nothing of what was not chosen. It reads the
; answer functions of Server_shared_board_http over a real Board store; the
; routes are in test_shared_board_routes.

(test
 (name test_shared_board)
 (modules test_shared_board)
 (libraries masc_test_deps masc.server alcotest yojson httpun otoml eio eio_main unix mirage-crypto-rng.unix))
