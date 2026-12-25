; Server_slack_turn_reactions: operation state to Slack reaction (RFC
; a-keeper-uses-slack-to-the-full §3.2).
(test
 (name test_slack_turn_reactions)
 (modules test_slack_turn_reactions)
 (libraries
  alcotest
  masc
  masc.agent_core.digest
  masc.gate
  masc.keeper_chat_operations
  masc.keeper_operation_identity
  masc.keeper_runtime
  masc.server
  yojson))
