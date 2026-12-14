; The Slack gateway against a real zone with linked Slack accounts: an
; unlinked writer is told to link and gets no turn, a linked writer who may
; talk reaches a turn, one who may not is told so, the writer's own
; workspace decides, the ambient lane keeps only admitted writers, only an
; admitted opener of the Messages tab gets the Keeper's prompts, a tool
; approval presser is judged by their link, and an untrusted zone turns
; every entry into a retry. The verdict of each decision on each path is
; checked without the gateway. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_server_slack_sender_gate)
 (modules
  test_server_slack_sender_gate
  slack_sender_gate_rig
  slack_sender_gate_verdict_cases)
 (libraries alcotest masc masc_test_deps slack_id_token_fixture ptime yojson))
