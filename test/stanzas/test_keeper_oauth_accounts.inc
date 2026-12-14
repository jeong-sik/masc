(test
 (name test_keeper_oauth_accounts)
 (modules test_keeper_oauth_accounts)
 (libraries alcotest unix masc.server masc.keeper_identity masc eio eio_main
   fs_compat))
