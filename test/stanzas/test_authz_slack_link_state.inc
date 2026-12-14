; The Slack links that the Slack link records add up to: who may link and
; unlink, one live link per Slack account, and a link id named once for good.
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_slack_link_state)
 (modules test_authz_slack_link_state)
 (libraries alcotest masc.auth))
