; Slack_rest_client pure-helper tests.
(test
 (name test_slack_rest_client)
 (modules test_slack_rest_client)
 (libraries alcotest eio yojson masc.gate masc.masc_core masc.http_client masc.string_util))
