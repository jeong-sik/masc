; The shared Board routes over the router: which credentials are let in, what an
; Admin and a Reader both get, that no other route of the table asks for a
; permission a Reader has, and that /mcp refuses a Reader. What the answers
; hold is in test_shared_board.

(test
 (name test_shared_board_routes)
 (modules test_shared_board_routes)
 (libraries masc_test_deps masc.server alcotest yojson bigstringaf httpun eio eio_main unix mirage-crypto-rng.unix))
