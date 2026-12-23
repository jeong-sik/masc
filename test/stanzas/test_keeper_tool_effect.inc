; RFC a-turn-that-read-others-text-asks-before-acting-outward layer 1e: what a
; Keeper tool call does and whose text its result brings into the session.

(test
 (name test_keeper_tool_effect)
 (modules test_keeper_tool_effect)
 (libraries
  alcotest
  eio_main
  masc
  masc_test_deps
  masc.gate
  masc.masc_workspace
  masc.keeper_runtime
  masc.keeper_tool_name
  masc.keeper_types_profile_sandbox
  masc.outside_text_laws
  mcp_protocol
  yojson))
