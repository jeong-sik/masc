let () =
  Alcotest.run
    "runtime_claude_code"
    (List.concat
       [ Test_runtime_claude_code_launch.suites
       ; Test_runtime_claude_code_admission.suites
       ; Test_runtime_claude_code_terminal.suites
       ; Test_runtime_claude_code_calls.suites
       ; Test_runtime_claude_code_mcp.suites
       ; Test_runtime_claude_code_frames.suites
       ])
