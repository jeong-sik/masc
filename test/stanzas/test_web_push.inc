; Web Push stage 1: RFC 8291 encryption against its Appendix A, the VAPID
; token checked with its own key, and the VAPID key file made once.

(test
 (name test_web_push)
 (modules test_web_push)
 (libraries alcotest digestif eio eio_main mirage-crypto-ec mirage-crypto-rng unix uri yojson
  masc.web_push masc_test_deps))
