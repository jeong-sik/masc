; Who a Keeper answers through a Slack app, against a real zone with an
; Admin, a member, an Operator Keeper and a member's Person Keeper, whose
; Slack accounts are linked through ID tokens signed with a run-time RSA key:
; the decision for one writer, a linked person judged as their browser
; session, and the gateway turning an unlinked writer away with one
; ephemeral and no turn. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_sender_access)
 (modules test_slack_sender_access)
 (libraries masc masc_test_deps jose mirage-crypto-pk mirage-crypto-rng.unix ptime yojson))
