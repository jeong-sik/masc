; Which connection a chat gateway listens to and answers on.
(test
 (name test_gateway_socket)
 (modules test_gateway_socket)
 (libraries alcotest eio eio_main masc.gate masc.wss_connection))
