; The Slack guests that the Slack guest records add up to: who may grant and
; revoke on a Person Keeper and on an Operator Keeper, one live grant per
; guest and Keeper, a grant id named once for good, and the grants of a
; Keeper that is gone. There is no (action ...) field, so the targeted CI
; runner builds the executable before the suite starts and only the run is
; under the timeout.

(test
 (name test_authz_slack_guest_state)
 (modules test_authz_slack_guest_state)
 (libraries alcotest masc.auth))
