(test
 (name test_server_keeper_oauth_disconnect)
 (modules test_server_keeper_oauth_disconnect)
 (libraries alcotest str unix yojson masc.server masc.keeper_identity masc.config
   masc.config_dir_resolver
   masc.embedded_config masc masc.auth masc.masc_types masc.mcp_client
   masc.http_client masc.mcp_transport_protocol
   masc_test_rbac_fixture eio eio_main httpun bigstringaf fs_compat uri))
