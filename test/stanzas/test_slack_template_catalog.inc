; The Slack templates a build offers: which files under slack-templates/ are
; read, how a broken or stray file is reported, and that every shipped seed
; reads and fills its own example. There is no (action ...) field, so the
; targeted CI runner builds the executable before the suite starts and only
; the run is under the timeout.

(test
 (name test_slack_template_catalog)
 (modules test_slack_template_catalog)
 (libraries alcotest masc.slack_template))
