; What the [share] table would show (masc share show): the counts of a hearth
; against what the shared routes show, the Direct posts that are counted and
; never shown, the names and numbers the preview is made of, and the lines for
; the terminal. The route that makes it is in test_shared_board_routes.

(test
 (name test_share_preview)
 (modules test_share_preview)
 (libraries masc_test_deps masc.server alcotest yojson otoml eio eio_main unix mirage-crypto-rng.unix))
