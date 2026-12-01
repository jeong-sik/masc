; What the shared artifact routes answer: the latest revision of the chosen
; artifacts with the columns the RFC lists. It reads the answer functions of
; Server_shared_artifact_http over a real artifact store; the routes and their
; credentials are in test_shared_board_routes.

(test
 (name test_shared_artifacts)
 (modules test_shared_artifacts)
 (libraries masc_test_deps masc.server masc_tui_protocol alcotest yojson httpun otoml eio eio_main unix))
