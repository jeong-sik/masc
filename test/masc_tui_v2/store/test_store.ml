let () =
  Alcotest.run "masc_tui_store"
    (List.concat
       [ Test_store_accounts.suites
       ; Test_store_discord_reply.suites
       ; Test_store_slash_commands.suites
       ; Test_store_command_mutations.suites
       ; Test_store_reads.suites
       ; Test_store_connection.suites
       ; Test_store_chat_session.suites
       ; Test_store_work.suites
       ; Test_store_approvals.suites
       ; Test_store_keepers.suites
       ; Test_store_keeper_controls.suites
       ; Test_store_keeper_group.suites
       ; Test_store_keepers_workspace.suites
       ; Test_store_chat_stream.suites
       ; Test_store_chat_observer.suites
       ; Test_store_chat_turn.suites
       ; Test_store_chat_transcript.suites
       ; Test_store_chat_unsent.suites
       ; Test_store_memory.suites
       ; Test_store_board_author.suites
       ; Test_store_board_copy.suites
       ; Test_store_board_direct.suites
       ; Test_store_knowledge.suites
       ; Test_store_knowledge_tabs.suites
       ; Test_store_skills_and_addons.suites
       ; Test_store_settings.suites
       ; Test_store_infra.suites
       ; Test_store_pulse.suites
       ; Test_store_navigation.suites
       ; Test_store_zoom.suites
       ; Test_store_overlays.suites
       ; Test_store_ux_sweep.suites
       ; Test_store_review_rounds.suites
       ; Test_store_artifacts.suites
       ])
