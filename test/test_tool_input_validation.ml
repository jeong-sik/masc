(** Unit tests for Tool_input_validation — AGENT_CORE-delegated strict validation.

    Tests the integration: MASC JSON Schema
    -> Agent_core.Types.tool_schema_of_input_schema
    -> Agent_core.Tool_input_validation.validate -> pre_hook_action mapping.

    AGENT_CORE 0.212 (agent_core@6f3648d6, "hard-cut implicit agent governance") removed
    implicit type coercion from validate: a string value for an
    integer/boolean/number parameter is now a deterministic Reject with a
    typed error the caller can act on, not a silent repair. These tests
    codify that strict contract. *)

let () =
  Alcotest.run "Tool_input_validation (AGENT_CORE delegation)"
    (List.concat
       [ Test_tool_input_validation_rules.suites
       ; Test_tool_input_validation_tools.suites
       ; Test_tool_input_validation_schemas.suites
       ])
