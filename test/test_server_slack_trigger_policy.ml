(* masc#29078 — the Slack gateway's trigger-policy resolution must
   delegate to the single canonical grammar in [Slack_gateway_state] and apply
   the same precedence and failure posture as the Discord sibling
   ([test_server_discord_trigger_policy]).

   These assertions pin the contract: a missing file or key and a blank value
   yield the default, and an unparseable value is a typed load error. It never
   quietly resolves to a policy the operator did not write — the default is
   [Mention_or_thread], which is wider than [Mention_only], so a silent
   fallback would broaden the trigger surface on a typo. *)

let () =
  Alcotest.run "server_slack_trigger_policy"
    (List.concat
       [ Test_server_slack_trigger_policy_load.suites
       ; Test_server_slack_trigger_policy_apps.suites
       ; Test_server_slack_trigger_policy_admission.suites
       ; Test_server_slack_trigger_policy_controls.suites
       ])
