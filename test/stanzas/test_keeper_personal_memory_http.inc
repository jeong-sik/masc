(test
 (name test_keeper_personal_memory_http)
 (modules test_keeper_personal_memory_http keeper_memory_replacement_cases)
 ; masc_tui_protocol: the terminal client's codec is held to these routes.
 (libraries masc_test_deps dated_jsonl bigstringaf masc_tui_protocol masc.time_codec
  masc.masc_candle masc.masc_candle_store masc.keeper_portrait sqlite3))
