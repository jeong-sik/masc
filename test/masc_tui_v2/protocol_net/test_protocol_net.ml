let () =
  Alcotest.run "masc_tui_v2_protocol_net"
    (List.concat
       [ Test_wire_values.suites
       ; Test_wire_fleet_and_turns.suites
       ; Test_wire_chat.suites
       ; Test_wire_work_and_board.suites
       ; Test_wire_accounts_and_infra.suites
       ; Test_wire_settings.suites
       ; Test_wire_observer_frames.suites
       ; Test_wire_keeper_detail.suites
       ; Test_wire_feature_waves.suites
       ; Test_wire_operator_waves.suites
       ; Test_tui_net.suites
       ])
