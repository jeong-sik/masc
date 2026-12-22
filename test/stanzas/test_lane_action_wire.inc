; The outcome names an add-on worker writes and the host reads for one act
; (lib/lane_action_wire). TRPG also uses the extracted receipt decision below.

(test
 (name test_lane_action_wire)
 (modules test_lane_action_wire)
 (libraries alcotest yojson masc.lane_action_laws masc.lane_action_wire))

(executable
 (name emit_trpg_act_receipts)
 (modules emit_trpg_act_receipts)
 (libraries yojson masc.lane_action_laws masc.lane_action_wire masc.lane_worker_reply))

(rule
 (target trpg-act-receipts.json)
 (action (with-stdout-to %{target} (run %{exe:emit_trpg_act_receipts.exe}))))

(rule
 (alias runtest)
 (action
  (diff %{workspace_root}/addons/trpg-table/act-receipts.json
        trpg-act-receipts.json)))
