(test
 (name test_keeper_shared_login)
 (modules test_keeper_shared_login)
 (libraries alcotest re unix yojson masc.server masc.keeper_identity masc masc.mcp_client
   masc.http_client eio eio_main fs_compat))
