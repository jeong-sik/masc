; Web Push stage 2b: what the server sends when a wait begins, to whom, and
; what each answer of the push service does to the subscription.

(test
 (name test_web_push_send)
 (modules test_web_push_send)
 (libraries alcotest digestif eio eio_main mirage-crypto mirage-crypto-ec unix uri yojson
  masc_server masc.outbound_address masc.web_push masc_test_deps))
