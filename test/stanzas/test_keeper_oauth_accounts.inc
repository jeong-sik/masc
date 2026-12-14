(test
 (name test_keeper_oauth_accounts)
 (modules test_keeper_oauth_accounts)
 (libraries alcotest unix yojson masc.server masc.keeper_identity masc masc.mcp_client
   eio eio_main fs_compat))
