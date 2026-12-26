let () =
  Alcotest.run "keeper_vision_tool"
    (List.concat
       [ Test_keeper_vision_tool_request.suites
       ; Test_keeper_vision_tool_failover.suites
       ; Test_keeper_vision_tool_standing.suites
       ; Test_keeper_vision_tool_eviction.suites
       ; Test_keeper_vision_tool_browser.suites
       ; Test_keeper_vision_tool_native_image.suites
       ])
