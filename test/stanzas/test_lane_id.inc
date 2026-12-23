; Machine_lane and Standalone_lane: every lane has one wire id that reads back.
(test
 (name test_lane_id)
 (modules test_lane_id)
 (libraries alcotest masc masc.runtime masc_test_deps))
