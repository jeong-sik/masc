; Sign in with Slack, with Slack played by the test: the claim checks of an
; ID token signed with an RSA key made for the run, the authorization URL, the
; answer of the token endpoint, the exchange, and the transaction of a Slack
; link. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_oidc_slack)
 (modules test_oidc_slack)
 (libraries alcotest masc.auth jose mirage-crypto-pk mirage-crypto-rng.unix ptime uri yojson))
