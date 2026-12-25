(test
 (name test_outbound_address)
 (modules test_outbound_address)
 (libraries alcotest eio eio_main fmt ipaddr masc masc.auth masc.egress_proxy_net masc.http_client masc.outbound_address masc.server unix uri))
