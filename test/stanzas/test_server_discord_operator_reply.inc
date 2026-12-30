(test
 (name test_server_discord_operator_reply)
 (modules test_server_discord_operator_reply)
 (libraries alcotest attachment_files masc_test_host_access masc masc.attachment_store masc.auth masc.gate
  masc.keeper_chat_delivery_identity masc.server masc.sse_event eio eio_main
  httpun unix yojson masc.fs_compat))
