; Keeper_slack_inbound_files: a Slack message's files are read when its turn
; starts (RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.5).
(test
 (name test_slack_inbound_files)
 (modules test_slack_inbound_files)
 (libraries
  alcotest
  base64
  eio_main
  masc_process
  masc
  masc.attachment_store
  masc.gate
  masc_test_deps
  unix))
