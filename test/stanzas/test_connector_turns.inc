; The finished turns in which a Keeper used a connected service, and
; Query.connectorTurns over them.
(test
 (name test_connector_turns)
 (modules test_connector_turns)
 (libraries
  masc_test_deps
  masc.keeper_approval
  masc.keeper_identity
  masc.patchbay
  masc.patchbay_stage
  masc.tool_types
  masc_schedule
  unix
  yojson))
