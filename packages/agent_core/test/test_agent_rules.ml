let () =
  Alcotest.run
    "agent rules"
    (List.concat
       [ Test_agent_tool_execution_types.suites
       ; Test_agent_trace.suites
       ; Test_agent_turn_rules.suites
       ; Test_hooks_rules.suites
       ; Test_mcp_rules.suites
       ; Test_otel_span_scope.suites
       ; Test_pipeline_rules.suites
       ; Test_pipeline_stage_prepare.suites
       ])
;;
