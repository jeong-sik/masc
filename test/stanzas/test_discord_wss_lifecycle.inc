(test
 (name test_discord_wss_lifecycle)
 (modules test_discord_wss_lifecycle)
 (libraries
  alcotest
  masc.wss_connection
  eio
  eio_main))
