(test
 (name test_keeper_roster_wire)
 (modules test_keeper_roster_wire)
 (deps (source_tree fixtures/keeper_roster_wire))
 (libraries alcotest base64 masc_test_deps bigstringaf eio.mock masc.config_dir_resolver
  masc.runtime masc.keeper_chat_wire))
