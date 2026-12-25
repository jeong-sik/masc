; Focused socket, dispatch and policy tests for Discord_gateway_client.
(test
 (name test_discord_gateway_client)
 (modules test_discord_gateway_client)
 (libraries alcotest eio eio_main masc.gate masc.wss_connection yojson))
