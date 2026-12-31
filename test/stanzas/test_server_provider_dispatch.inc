(test
 (name test_server_provider_dispatch)
 (modules test_server_provider_dispatch)
 (libraries masc_test_deps masc.server masc.auth masc.runtime masc_random_id masc.agent_core.llm_provider
   masc.agent_core.digest alcotest eio eio_main unix sqlite3 yojson))
