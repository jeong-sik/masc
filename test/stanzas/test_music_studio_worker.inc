(test
 (name test_music_studio_worker)
 (modules test_music_studio_worker)
 (libraries alcotest eio eio.unix eio_main masc.lane_addon_tool_result masc.lane_worker_reply masc.music_companion
  masc.music_studio_worker masc.tool_types mcp_protocol unix yojson))
