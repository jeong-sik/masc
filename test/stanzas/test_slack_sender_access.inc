; Who a Keeper answers through a Slack app, against a real zone with an
; Admin, a member, a Player, an Operator Keeper and a member's Person Keeper,
; whose Slack accounts are linked through ID tokens signed with a run-time
; RSA key: the decision for one writer, the permission of the dashboard's
; turn route, a linked person judged as their browser session, and the
; owner check of a Slack message's turn when it starts, whom a turn works
; for (its principal), which of a guest's queued messages share a turn,
; and where each writer of a thread stands to that principal. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_sender_access)
 (modules test_slack_sender_access)
 (libraries
  masc
  masc_test_deps
  masc.keeper_chat_operations
  masc.keeper_runtime
  masc.masc_types
  masc.outside_text_laws
  masc.server
  slack_id_token_fixture
  ptime
  yojson))
