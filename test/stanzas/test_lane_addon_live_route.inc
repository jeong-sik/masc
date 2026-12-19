; GET /api/v1/lane-addons/live: the MSX and DOS change counters and the read
; route, over a ROM-less MSX, small hand-assembled COM programs and the real
; lane-addon router.
(test
 (name test_lane_addon_live_route)
 (modules test_lane_addon_live_route)
 (libraries machine_worker_fixture mcp_protocol masc.machine_configuration masc_test_deps alcotest yojson base64 masc.masc_compression bigstringaf unix eio eio_main gluten httpun masc.http_client masc.sse_wire masc.machine_live_publication masc.msx_lane masc.dos_lane masc.machine_checkpoint masc.machine_action_feed masc.server masc.agent_core.digest))
