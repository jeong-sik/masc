; The body of a Slack link record: its bytes, how it is read, the Slack ids
; it accepts, and a record that carries it. There is no (action ...) field,
; so the targeted CI runner builds the executable before the suite starts and
; only the run is under the timeout.

(test
 (name test_authz_slack_link_event)
 (modules test_authz_slack_link_event)
 (libraries alcotest yojson masc.auth))
