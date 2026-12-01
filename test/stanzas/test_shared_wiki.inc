; What the shared wiki answers: the chosen pages and the columns the RFC lists,
; with the tag counts and search ranking of those pages alone. It reads the
; answer functions of Server_shared_wiki_http over a real wiki directory; the
; routes and their credentials are in test_shared_board_routes.

(test
 (name test_shared_wiki)
 (modules test_shared_wiki)
 (libraries masc_test_deps masc.server alcotest yojson httpun otoml eio eio_main unix))
