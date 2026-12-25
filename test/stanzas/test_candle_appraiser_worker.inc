(test
 (name test_candle_appraiser_worker)
 (modules test_candle_appraiser_worker)
 (libraries alcotest masc.candle_appraiser_worker masc.fs_compat masc.lane_worker_reply mcp_protocol unix yojson))
