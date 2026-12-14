; The Slack gateway against a real zone with linked Slack accounts: an
; unlinked writer is told to link and gets no turn, a linked writer who may
; talk reaches a turn, one who may not is told so, the writer's own
; workspace decides, the ambient lane keeps only admitted writers, and a
; tool approval presser is judged by their link. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_server_slack_sender_gate)
 (modules test_server_slack_sender_gate)
 (libraries alcotest masc masc_test_deps slack_id_token_fixture ptime yojson))
