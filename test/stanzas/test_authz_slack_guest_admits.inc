; Which Slack guest grant lets a Slack person talk to a Keeper, against the
; writer zone on real files in temporary directories: the person's own grant
; before a channel grant, a held revocation, a disabled owner, an owner whose
; revocation is held, and an Operator Keeper. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_slack_guest_admits)
 (modules test_authz_slack_guest_admits)
 (libraries alcotest eio_main unix masc.auth masc_test_rbac_fixture))
