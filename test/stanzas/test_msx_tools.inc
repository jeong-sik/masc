; MSX worker handler tests with a ROM-less machine.
(test
 (name test_msx_tools)
 (modules test_msx_tools)
 (libraries masc.machine_checkpoint masc_test_deps masc.embedded_config masc.msx_tool masc.msx_tools
  masc.machine_configuration
  alcotest yojson unix eio_main fs_compat ocaml-msx.msx masc masc.string_util masc.msx_lane masc.board_handlers
  masc.tool_types masc.tool_schemas
  masc.keeper_metrics masc.agent_core masc.agent_core.digest))
