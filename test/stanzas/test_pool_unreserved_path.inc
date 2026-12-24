(test
 (name test_pool_unreserved_path)
 (modules test_pool_unreserved_path)
 ;; One request through the pool to a loopback listener. The subject is what
 ;; the listener reads on the wire.
 (libraries alcotest eio eio_main masc.http_client))
