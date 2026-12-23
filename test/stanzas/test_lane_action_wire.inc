; The outcome names an add-on worker writes and the host reads for one act
; (lib/lane_action_wire). Python workers import the generated host ID and act decisions.

(test
 (name test_lane_action_wire)
 (modules test_lane_action_wire)
 (libraries alcotest yojson masc.lane_action_laws masc.lane_action_wire))

(executable
 (name emit_lane_worker_wire)
 (modules emit_lane_worker_wire)
 (libraries yojson masc.lane_action_laws masc.lane_action_wire masc.lane_worker_reply))

(rule
 (target lane_worker_wire.py)
 (action (with-stdout-to %{target} (run %{exe:emit_lane_worker_wire.exe}))))

(rule
 (alias runtest)
 (action
  (diff %{workspace_root}/addons/lane_worker_wire.py
        lane_worker_wire.py)))
