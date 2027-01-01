let () =
  Alcotest.run "masc_tui_app"
    (List.concat
       [ Test_app_music_launch.suites
       ; Test_app_model_accounts.suites
       ; Test_app_cli_args.suites
       ; Test_app_connectors.suites
       ; Test_app_scheduler.suites
       ; Test_app_repositories.suites
       ; Test_app_schedules.suites
       ; Test_app_commands.suites
       ; Test_app_decisions.suites
       ; Test_app_work_receipts.suites
       ; Test_app_addons.suites
       ; Test_app_board.suites
       ; Test_app_lifecycle.suites
       ; Test_app_local_programs.suites
       ; Test_app_reads.suites
       ; Test_app_keeper_writes.suites
       ; Test_app_preferences.suites
       ; Test_app_skill_editor.suites
       ; Test_app_study.suites
       ; Test_app_streams.suites
       ; Test_app_process.suites
       ; Test_app_dictation.suites
       ])
