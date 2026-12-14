; The Slack link routes against the writer zone on real files, with Slack
; played by the test: a person links a Slack account, sees it, and unlinks
; it; an account linked already, a browser of another person, an ended
; session and the other refused requests write nothing. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_link_routes)
 (modules test_slack_link_routes)
 (libraries masc_test_deps jose mirage-crypto-pk mirage-crypto-rng.unix ptime uri yojson))
