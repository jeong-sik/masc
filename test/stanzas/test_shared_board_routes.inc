; The shared Board, wiki and artifact routes over the router: which credentials are let in, what an
; Admin and a Reader both get, that no other route of the table asks for a
; permission a Reader has, that /mcp refuses a Reader, and an account server's
; Shared_source reading them on loopback. What the answers hold is in
; test_shared_board.

(test
 (name test_shared_board_routes)
 (modules test_shared_board_routes)
 (libraries masc_test_deps masc.server alcotest yojson bigstringaf httpun gluten eio eio_main unix mirage-crypto-rng.unix))
