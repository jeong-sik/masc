; Server Slack trigger-policy parser delegates to the single strict
; grammar. Links masc_test_deps for masc.server (Server_slack_*).
(test
 (name test_server_slack_trigger_policy)
 (modules
   test_server_slack_trigger_policy
   test_server_slack_trigger_policy_admission
   test_server_slack_trigger_policy_apps
   test_server_slack_trigger_policy_controls
   test_server_slack_trigger_policy_fixture
   test_server_slack_trigger_policy_load)
 (libraries alcotest masc masc.outside_text_laws masc.patchbay masc_test_deps))
