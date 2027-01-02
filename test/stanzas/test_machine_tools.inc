; One set of tools for every shared machine: what a call for a machine turns
; into, and what one caller is offered.

(test
 (name test_machine_tools)
 (modules test_machine_tools)
 (libraries
  mcp_protocol
  alcotest
  yojson
  masc
  masc.masc_core
  masc.masc_types
  masc.masc_tool_surface
  masc.tool_input_contract
  masc.machine_controller_contract
  masc.msx_tool
  masc.outside_text_laws
  masc.string_util))
