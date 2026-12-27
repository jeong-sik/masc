(test
 (name test_lane_addon_stored_file)
 (modules test_lane_addon_stored_file)
 (libraries masc masc.agent_core masc.agent_core.digest masc.attachment_store masc.design_studio_worker masc.fs_compat
  masc.lane_addon_call_context masc.masc_tool_blob_store masc.string_util mcp_protocol alcotest eio eio_main
  unix yojson))
