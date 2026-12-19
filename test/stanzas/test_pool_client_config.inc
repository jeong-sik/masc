(test
 (name test_pool_client_config)
 (modules test_pool_client_config)
 ;; Reads the configuration the pool hands to the clients it creates. No
 ;; server and no network: the value is the pool's own.
 (libraries alcotest piaf masc.http_client))
