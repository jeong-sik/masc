; Slack Block Kit templates: reading a template, refusing a wrong one, checking
; values, and replacing a slot node with a value. There is no (action ...)
; field, so the targeted CI runner builds the executable before the suite
; starts and only the run is under the timeout.

(test
 (name test_slack_template)
 (modules test_slack_template)
 (libraries alcotest yojson masc.slack_template))
