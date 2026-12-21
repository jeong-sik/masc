; RFC operator-keeper-runtime-over-mcp D1: masc_keeper_runtime_assign is
; reached by the operator's MCP PAT through the Keeper judgment, never by a
; person's Keeper, and never from a Keeper turn.
(test
 (name test_keeper_runtime_assign_access)
 (modules test_keeper_runtime_assign_access)
 (libraries alcotest masc_test_deps))
