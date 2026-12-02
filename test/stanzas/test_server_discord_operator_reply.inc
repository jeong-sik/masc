(test
 (name test_server_discord_operator_reply)
 (modules test_server_discord_operator_reply)
 (libraries alcotest masc masc.attachment_store masc.gate masc.server
  masc.sse_event eio eio_main httpun unix yojson))
