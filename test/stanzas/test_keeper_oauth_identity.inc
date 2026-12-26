(test
 (name test_keeper_oauth_identity)
 (modules
   test_keeper_oauth_identity
   test_keeper_oauth_identity_clients
   test_keeper_oauth_identity_declaration
   test_keeper_oauth_identity_discovery
   test_keeper_oauth_identity_exchange
   test_keeper_oauth_identity_fixture
   test_keeper_oauth_identity_login
   test_keeper_oauth_identity_pending)
 ;; masc for Keeper_secret_projection: the declaration names where tokens go
 ;; and the projection decides what it accepts, and nothing but a test makes
 ;; those two agree.
 (libraries alcotest str unix uri yojson masc masc.keeper_identity masc.auth
   masc.embedded_config masc.http_client masc.string_util fs_compat))
