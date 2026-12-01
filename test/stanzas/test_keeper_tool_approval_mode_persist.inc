(test
 (name test_keeper_tool_approval_mode_persist)
 (modules test_keeper_tool_approval_mode_persist)
 (libraries alcotest astring bigstringaf eio eio_main threads unix masc
   masc.dated_jsonl masc.fs_compat yojson masc_test_deps))
