(test
 (name test_server_provider_dispatch)
 (modules test_server_provider_dispatch)
 (libraries masc.server masc.auth masc.runtime masc_random_id masc.agent_core.llm_provider
   masc.agent_core.digest alcotest unix sqlite3 yojson))
