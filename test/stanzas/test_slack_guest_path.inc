; The way in for a Slack guest's message, through a Keeper's real chat queue
; and the server's own turn runner: a turn opens only where an enabled patch
; carries the message, the guest is told once when none does, and each message
; that goes through leaves one line on its cable. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_guest_path)
 (modules test_slack_guest_path)
 (libraries
  masc
  masc_test_deps
  masc.keeper_chat_operations
  masc.keeper_runtime
  masc.masc_types
  masc.patchbay
  masc.server
  alcotest
  eio.mock
  eio_main
  unix
  yojson))
