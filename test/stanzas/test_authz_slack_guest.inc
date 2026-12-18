; Slack guest grants against the writer zone, on real files in temporary
; directories: grants of the owner of a Person Keeper and of an Admin on an
; Operator Keeper, the refusals of everybody else, a revocation and its
; intent, a blocked revocation, a deleted owner, a taken id, and who may
; grant. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_slack_guest)
 (modules test_authz_slack_guest)
 (libraries alcotest eio_main unix masc.auth masc_test_rbac_fixture))
