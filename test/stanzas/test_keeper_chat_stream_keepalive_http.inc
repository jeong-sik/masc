(test
 (name test_keeper_chat_stream_keepalive_http)
 (modules test_keeper_chat_stream_keepalive_http keeper_first_chat_fixture)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries masc_test_deps bigstringaf eio.mock exact_output_fixture))
