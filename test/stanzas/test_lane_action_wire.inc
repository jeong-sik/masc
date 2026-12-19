; The outcome names an add-on worker writes and the host reads for one act
; (lib/lane_action_wire). Python workers already send these three names.

(test
 (name test_lane_action_wire)
 (modules test_lane_action_wire)
 (libraries alcotest yojson masc.lane_action_laws masc.lane_action_wire))
