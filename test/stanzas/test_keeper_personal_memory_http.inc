(test
 (name test_keeper_personal_memory_http)
 (modules test_keeper_personal_memory_http)
 ; masc_tui_protocol: the terminal client's codec is held to these routes.
 (libraries masc_test_deps bigstringaf masc_tui_protocol masc.time_codec))
