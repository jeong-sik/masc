; The Slack gateway against a real zone with linked Slack accounts: an
; unlinked writer is told whom to ask for a guest code and gets no turn, a
; linked writer who may talk reaches a turn, one who may not is told so,
; the writer's own
; workspace decides, the ambient lane keeps only admitted writers, only an
; admitted opener of the Messages tab gets the Keeper's prompts, a tool
; approval presser is judged by their link, and an untrusted zone turns
; every entry into a retry. A Keeper's guests: a guest's message is a turn
; of the chat queue that the turn start judges a guest's, no fork takes it,
; and a thread a guest called is joined. A person's reaction on the bot's message
; opens a turn in that message's thread. The verdict of each decision on each path
; is checked without the gateway. An owner code sent by direct message makes
; the writer the Keeper's owner, a link code links the writer's account to
; the person who took it, and a guest code makes the writer a guest of the
; Keeper. A message that names no
; writer's workspace gets the one users.info names. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_server_slack_sender_gate)
 (modules
  test_server_slack_sender_gate
  slack_sender_gate_rig
  slack_sender_gate_verdict_cases
  slack_guest_gateway_cases
  slack_reaction_turn_cases
  slack_owner_code_gateway_cases
  slack_link_code_gateway_cases
  slack_guest_code_gateway_cases
  slack_sender_team_lookup_cases)
 (libraries alcotest masc masc.keeper_chat_operations masc.outside_text_laws masc.patchbay masc_test_deps slack_id_token_fixture
  ptime ptime.clock yojson))
