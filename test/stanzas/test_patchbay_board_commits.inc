(test
 (name test_patchbay_board_commits)
 (modules test_patchbay_board_commits)
 (libraries alcotest eio eio_main fs_compat masc_core masc.board_handlers masc.masc_board
  masc.patchbay masc.patchbay_task_input masc_types masc.agent_core.digest mirage-crypto-rng.unix unix yojson))
