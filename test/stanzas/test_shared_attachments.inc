; Which attachments the shared route serves: what a chosen post, comment or wiki
; page points at, and nothing else. It reads the decision of
; Server_shared_attachment_http over a real Board, attachment store and wiki;
; the bytes and headers are in test_shared_board_routes.

(test
 (name test_shared_attachments)
 (modules test_shared_attachments)
 (libraries masc_test_deps masc.server alcotest httpun otoml eio eio_main unix mirage-crypto-rng.unix))
