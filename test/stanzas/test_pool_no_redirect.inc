(test
 (name test_pool_no_redirect)
 (modules test_pool_no_redirect)
 ;; One request through the pool to one loopback listener whose redirect names
 ;; a second. The subject is what each listener reads on the wire.
 (libraries alcotest eio eio_main masc.http_client))
