; Slack links against the writer zone, on real files in temporary
; directories: a link and the person its Slack account acts as, a second link
; of the same account, an unlink and its intent, an owner who is not active,
; a taken id, blocked links and owners, and a stopped zone. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_authz_slack_link)
 (modules test_authz_slack_link)
 (libraries alcotest eio_main unix masc.auth jose mirage-crypto-pk mirage-crypto-rng.unix ptime yojson))
