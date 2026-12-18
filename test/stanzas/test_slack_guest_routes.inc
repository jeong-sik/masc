; The Slack guest routes against the writer zone on real files, judged as the
; server judges them (Server_login_http.slack_guest_routes): the owner of a
; Person Keeper and an Admin on an Operator Keeper grant, list and revoke
; Slack guests, and take a guest code of that Keeper; another person, a
; request without a session and a body that does not parse write nothing.
; No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_guest_routes)
 (modules test_slack_guest_routes)
 (libraries masc_test_deps yojson))
