(library
 (name played_mac)
 (modules played_mac)
 (libraries masc.mac_apps masc.mac_apps_worker uunf))

(test
 (name test_mac_apps_worker)
 (modules test_mac_apps_worker)
 (libraries alcotest base64 masc.lane_addon_call_context masc.lane_addon_tool_result masc.lane_worker_reply
  masc.mac_apps masc.mac_apps_worker masc.string_util mcp_protocol played_mac threads.posix uunf yojson))
