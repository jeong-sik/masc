; Tls_ciphers: the order masc's TLS clients and servers name their ciphers in
(test
 (name test_tls_ciphers)
 (modules test_tls_ciphers)
 (libraries alcotest masc.tls_ciphers fmt tls))
