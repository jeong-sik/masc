; What a Keeper writes itself into a Slack conversation, on a real zone with
; one guest and one person it answers: a post, a thread title and a question
; stay out of the guest's conversation, and the same calls in the other's wait
; for the operator at the Gate. The accounts are linked through an ID token
; signed with a run-time RSA key. The notice of a woken turn reads its wording
; from config/prompts through DUNE_SOURCEROOT, so that directory is a
; dependency. No network.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_slack_guest_posts)
 (modules test_slack_guest_posts)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  astring
  masc
  masc_test_deps
  masc.gate
  masc.keeper_runtime
  masc.masc_types
  masc.masc_workspace
  masc.outside_text_laws
  slack_id_token_fixture
  alcotest
  eio_main
  ptime
  unix
  yojson))
