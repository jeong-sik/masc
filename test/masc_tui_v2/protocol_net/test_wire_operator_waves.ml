open Masc_tui_protocol
open Test_protocol_net_fixture

let test_wave4_layer1_wire_codecs () =
  (* 1. AG-UI retry, checkpoint, native tool progress, stream protocol error *)
  let retry =
    expect_ok "decode KEEPER_PROVIDER_RETRY"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "name": "masc.KEEPER_PROVIDER_RETRY",
              "value": {
                "attempt": {
                  "routing_run_id": "r1",
                  "runtime_id": "claude-main",
                  "lane_attempt_index": 1
                },
                "retry": {
                  "observation_id": "o1",
                  "attempt": 2,
                  "max_retries": 4,
                  "retry_delay_ms": 1500,
                  "error_status": 429
                }
              },
              "metadata": {
                "masc": {
                  "runId": "keeper-operation-run-op-1"
                }
              }
            }|}))
  in
  (match retry with
  | Wire_chat_stream.Chunk_provider_retry
      {
        operation_id = Some "op-1";
        runtime_id = Some "claude-main";
        attempt = 2;
        max_retries = 4;
        retry_delay_ms = 1500;
        error_status = Some 429;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_provider_retry");
  let ckpt =
    expect_ok "decode KEEPER_CONTINUATION_CHECKPOINT"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "name": "masc.KEEPER_CONTINUATION_CHECKPOINT",
              "value": {
                "message": "saved after tool batch",
                "request_id": "req-7"
              },
              "metadata": {
                "masc": {
                  "runId": "keeper-operation-run-op-1"
                }
              }
            }|}))
  in
  (match ckpt with
  | Wire_chat_stream.Chunk_continuation_checkpoint
      {
        operation_id = Some "op-1";
        message = "saved after tool batch";
        request_id = Some "req-7";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_continuation_checkpoint");
  let prog =
    expect_ok "decode KEEPER_NATIVE_TOOL_PROGRESS"
      (Wire_chat_stream.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "name": "masc.KEEPER_NATIVE_TOOL_PROGRESS",
              "value": {
                "toolStreamScope": 1,
                "toolCallBlockIndex": 0,
                "toolCallId": "tc-9",
                "toolCallName": "Bash",
                "progress": {
                  "kind": "output_observed",
                  "byte_count": 512
                }
              },
              "metadata": {
                "masc": {
                  "runId": "keeper-operation-run-op-1"
                }
              }
            }|}))
  in
  (match prog with
  | Wire_chat_stream.Chunk_native_tool_progress
      {
        operation_id = Some "op-1";
        tool_use_id = "native:scope-1-block-0";
        tool_name = Some "Bash";
        progress_label = "512B out";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_native_tool_progress");
  (* 2. Turn Flow decoder validates exact turn identity and decodes intake + outcomes *)
  let flow =
    expect_ok "decode_turn_flow observed"
      (Wire_turn_records.decode_turn_flow ~keeper:"alpha" ~trace_id:"tr-1"
         ~turn_id:4
         (parse_json
            {|{
              "keeper": "alpha",
              "trace_id": "tr-1",
              "turn_id": 4,
              "older_cursor": "previous/window",
              "manifest_total_rows_exact": true,
              "manifest_scan_diagnostics": {
                "schema": "keeper.runtime_manifest_scan_diagnostics.v1",
                "unsupported_event_count": 0,
                "unsupported_event_counts": [],
                "invalid_manifest_row_count": 0,
                "invalid_json_row_count": 0,
                "unsupported_event_unattributed_count": 0,
                "samples": []
              },
              "runtime_lens": { "axes": { "lifecycle": { "turn_started_count": 1 } } },
              "manifest_rows": [
                {
                  "keeper_name": "alpha",
                  "trace_id": "tr-1",
                  "keeper_turn_id": 4,
                  "event": "turn_started",
                  "status": "ok",
                  "runtime_id": "claude-main",
                  "decision": {
                    "channel": "direct",
                    "routing_action": "dispatch",
                    "routing_reason": "primary",
                    "intake_sources": [
                      {
                        "stimulus_id": "stim-1",
                        "source_kind": "chat",
                        "source_snapshot_ref": "snap-1",
                        "admitted_revision": "rev-1",
                        "first_admitted_at": 1795252000.0
                      }
                    ]
                  }
                }
              ],
              "source_outcomes": {
                "schema": "masc.keeper.turn-source-outcomes/v1",
                "state": "observed",
                "observed_at": 1795252005.0,
                "coverage": {
                  "state": "read",
                  "rows_inspected": 1,
                  "invalid_json_rows": 0,
                  "invalid_ledger_rows": 0,
                  "storage_error": false
                },
                "sources": [
                  {
                    "stimulus_id": "stim-1",
                    "source_snapshot_ref": "snap-1",
                    "admitted_revision": "rev-1",
                    "receipts": [
                      {
                        "transition_id": "tx-1",
                        "event_id": "ev-1",
                        "applied_at": 1795252004.0,
                        "kind": "ack_turn_completed"
                      }
                    ]
                  }
                ]
              }
            }|}))
  in
  Alcotest.(check (option string)) "earlier page boundary" (Some "previous/window") flow.older_cursor;
  Alcotest.(check string) "cursor survives request encoding"
    "/api/v1/keepers/alpha/runtime-trace?trace_id=tr-1&turn_id=4&limit=500&cursor=previous%2Fwindow"
    (Wire_turn_records.keeper_turn_flow_path ~keeper:"alpha" ~trace_id:"tr-1" ~turn_id:4
       ?cursor:flow.older_cursor ());
  (match flow.intake with
  | Wire_turn_records.Intake_observed { channel = Some "direct"; sources = [ s ] } ->
      Alcotest.(check string) "stimulus_id" "stim-1" s.stimulus_id
  | _ -> Alcotest.fail "expected Intake_observed");
  ignore
    (expect_err "decode_turn_flow rejects wrong turn_id"
       (Wire_turn_records.decode_turn_flow ~keeper:"alpha" ~trace_id:"tr-1"
          ~turn_id:99
          (parse_json {|{"keeper":"alpha","trace_id":"tr-1","turn_id":4}|}))
      : string);
  (* 3. Checkpoints inventory + purge + operator note + directive/clear encoders *)
  let inv =
    expect_ok "decode_keeper_checkpoints_inventory"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints_inventory
         (parse_json
            {|{
              "keeper": "alpha",
              "trace_id": "tr-1",
              "current_status": "available",
              "current": {
                "snapshot_id": "tr-1.json",
                "source_kind": "agent_core_current",
                "is_current": true,
                "status": "available",
                "message_count": 42,
                "file_stat": { "size_bytes": 8192, "mtime": 1795252000.0 }
              },
              "current_error": null,
              "history": [],
              "history_errors": []
            }|}))
  in
  Alcotest.(check string) "ckpt status" "available" inv.current_status;
  let del_res =
    expect_ok "decode_checkpoint_delete_result server keys"
      (Wire_keeper_checkpoints.decode_checkpoint_delete_result
         (parse_json
            {|{
              "deleted_snapshot_ids": ["snap-1", "snap-2"],
              "missing_snapshot_ids": ["snap-missing"],
              "refused_snapshot_ids": ["snap-cur"],
              "failed_snapshot_ids": []
            }|}))
  in
  Alcotest.(check (list string)) "deleted_snapshot_ids" [ "snap-1"; "snap-2" ]
    del_res.deleted;
  Alcotest.(check (list string)) "missing_snapshot_ids" [ "snap-missing" ]
    del_res.missing;
  Alcotest.(check (list string)) "refused_snapshot_ids" [ "snap-cur" ]
    del_res.refused;
  let note =
    expect_ok "decode_keeper_operator_note"
      (Wire_keeper_control.decode_keeper_operator_note ~keeper:"alpha"
         (parse_json
            {|{
              "keeper": "alpha",
              "pending": true,
              "note": {
                "text": "focus on P0",
                "created_at": 1795252000.0,
                "created_by": "admin",
                "consumed_at": null,
                "consumed_turn": null
              }
            }|}))
  in
  Alcotest.(check bool) "note pending" true (note.delivery = Pending);
  let saved = Wire_keeper_control.decode_operator_note_write ~keeper:"alpha" ~text:" text " in
  let receipt ok words =
    `Assoc [ "ok", `Bool ok; "keeper", `String "alpha"; "pending", `Bool true;
             "note", `Assoc [ "created_by", `String "dana"; "created_at", `Float 5.;
                              "consumed_at", `Null; "consumed_turn", `Null; "text", `String words ] ] in
  Alcotest.(check bool) "only exact submitted text and a positive save receipt close a draft" true
    (Result.is_ok (saved (receipt true " text "))
     && Result.is_error (saved (receipt true "text"))
     && Result.is_error (saved (receipt false " text ")));
  let read ~pending ~author ~at ~turn =
    Wire_keeper_control.decode_keeper_operator_note ~keeper:"alpha"
      (`Assoc [ "keeper", `String "alpha"; "pending", pending;
                "note", `Assoc [ "created_by", author; "created_at", `Float 5.;
                                  "consumed_at", at; "consumed_turn", turn; "text", `String " text " ] ])
  in
  let consumed = read ~pending:(`Bool false) ~author:(`String "dana") ~at:(`Float 7.) ~turn:(`Int 4) in
  (match consumed with
   | Ok { delivery = Consumed { turn = 4; _ }; created_by = "dana"; text = " text "; _ } -> ()
   | Ok _ | Error _ -> Alcotest.fail "lost the delivery or the exact note");
  List.iter (fun answer ->
    Alcotest.(check bool) "ambiguous consumption and absent authors never prefill a note" true (Result.is_error answer))
    [ read ~pending:`Null ~author:(`String "dana") ~at:`Null ~turn:`Null;
      read ~pending:(`Bool true) ~author:`Null ~at:`Null ~turn:`Null;
      read ~pending:(`Bool true) ~author:(`String "dana") ~at:(`Float 7.) ~turn:(`Int 4);
      read ~pending:(`Bool false) ~author:(`String "dana") ~at:`Null ~turn:`Null;
      read ~pending:(`Bool false) ~author:(`String "dana") ~at:(`Float 7.) ~turn:`Null ];
  let ws : Wire_common.expected_workspace =
    { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" }
  in
  let dir_json =
    Wire_keeper_control.encode_keeper_directive_body ~expected_workspace:ws
      (Wire_keeper_control.Directive_resume { operator_operation_id = "op-uuid-1" })
    |> Yojson.Safe.to_string
  in
  Alcotest.(check bool) "resume body carries operator_operation_id" true
    (String.length dir_json > 0
     && Wire_common.has_field (parse_json dir_json) "operator_operation_id"
     && Wire_common.has_field (parse_json dir_json) "expected_workspace")

let test_wave4_layer2_wire_codecs () =
  (* 1. Full GraphQL Query.dashboardGate snapshot: pending + retry_meta + rules + recent_resolved + hitl *)
  let snap =
    expect_ok "decode_gate_snapshot full"
      (Wire_gate.decode_gate_snapshot
         (parse_json
            {|{
              "data": {
                "dashboardGate": {
                  "generatedAt": "2026-11-24T09:00:00Z",
                  "approvalQueue": {
                    "__typename": "DashboardGateApprovalQueueReady",
                    "items": [
                      {
                        "approvalId": "appr-1",
                        "decisionRoute": "DASHBOARD_GATE",
                        "keeperName": "alpha",
                        "toolName": "outside_text_auto",
                        "heldTool": "WebSearch",
                        "inputHash": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                        "sequence": 3,
                        "waitingSec": 12.5,
                        "inputJson": "{\"cmd\":\"git push\"}",
                        "phase": "BLOCKED",
                        "exactAttempt": {
                          "__typename": "DashboardGateExactAttemptUnbound",
                          "unbound": true
                        },
                        "summaryAttemptDisposition": {
                          "__typename": "DashboardGateDispositionIdentityUnbound",
                          "operatorDetail": "No prior attempt"
                        },
                        "summaryStatus": {
                          "__typename": "DashboardGateSummaryAvailable",
                          "summary": {
                            "contextSummary": "Pushes feature branch",
                            "judgment": "REQUIRE_HUMAN"
                          }
                        }
                      }
                    ]
                  },
                  "approvalRules": {
                    "__typename": "DashboardGateApprovalRulesReady",
                    "rules": [
                      {
                        "ruleId": "rule-1",
                        "keeperName": "alpha",
                        "toolName": "Bash",
                        "requestFingerprint": "fp-abc",
                        "createdAt": 1795240000.0,
                        "createdBy": "admin",
                        "sourceApprovalId": "appr-0",
                        "expiresAt": null
                      }
                    ]
                  },
                  "recentResolved": {
                    "__typename": "DashboardGateRecentResolvedReady",
                    "items": [
                      {
                        "approvalId": "appr-0",
                        "event": "resolved",
                        "keeperName": "alpha",
                        "toolName": "outside_text_auto",
                        "heldTool": "WebSearch",
                        "decision": "approve",
                        "decisionKind": "APPROVE",
                        "decisionReason": null,
                        "resolvedAt": 1795249000.0,
                        "actor": "admin",
                        "decisionSource": "HUMAN_OPERATOR"
                      }
                    ],
                    "page": { "truncated": false, "scanExhausted": false }
                  },
                  "hitl": {
                    "gateMode": { "__typename": "DashboardGateModeReady", "mode": "AUTO_JUDGE", "configured": true },
                    "externalGateMode": { "__typename": "DashboardGateModeReady", "mode": "MANUAL", "configured": false },
                    "judgeLane": { "__typename": "DashboardGateJudgeLaneAvailable", "laneId": "exact/hitl_summary", "slots": ["slot-a"] }
                  }
                }
              }
            }|}))
  in
  Alcotest.(check int) "gate pending count" 1 (List.length snap.pending);
  Alcotest.(check int) "gate retry_meta count" 1 (List.length snap.retry_meta);
  Alcotest.(check int) "gate rules count" 1 (List.length snap.rules);
  Alcotest.(check int) "gate recent_resolved count" 1 (List.length snap.recent_resolved);
  Alcotest.(check (list string)) "a held call goes by the name of its tool"
    [ "WebSearch"; "WebSearch" ]
    (List.map (fun (row : Wire_gate.gate_pending) -> row.tool_name) snap.pending
     @ List.map (fun (row : Wire_gate.gate_resolved_row) -> row.tool) snap.recent_resolved);
  let partial =
    expect_ok "gate snapshot retains audit when the queue is unavailable"
      (Wire_gate.decode_gate_snapshot
         (parse_json
            {|{
              "data": {
                "dashboardGate": {
                  "generatedAt": "2026-11-24T09:00:00Z",
                  "approvalQueue": {
                    "__typename": "DashboardGateApprovalQueueUnavailable",
                    "title": "Queue unavailable",
                    "operatorDetail": "read failed"
                  },
                  "approvalRules": {
                    "__typename": "DashboardGateApprovalRulesReady",
                    "rules": []
                  },
                  "recentResolved": {
                    "__typename": "DashboardGateRecentResolvedReady",
                    "items": [
                      {
                        "approvalId": "appr-0",
                        "event": "resolved",
                        "keeperName": "alpha",
                        "toolName": "Bash",
                        "heldTool": null,
                        "decision": "approve",
                        "decisionKind": "APPROVE",
                        "decisionReason": null,
                        "resolvedAt": 1795249000.0,
                        "actor": null,
                        "decisionSource": "HUMAN_OPERATOR"
                      }
                    ],
                    "page": { "truncated": false, "scanExhausted": true }
                  },
                  "hitl": {
                    "gateMode": { "__typename": "DashboardGateModeReady", "mode": "MANUAL", "configured": false },
                    "externalGateMode": { "__typename": "DashboardGateModeReady", "mode": "MANUAL", "configured": false },
                    "judgeLane": { "__typename": "DashboardGateJudgeLaneUnavailable", "laneId": "exact/hitl_summary", "reason": "off" }
                  }
                }
              }
            }|}))
  in
  Alcotest.(check (option string)) "queue error retained"
    (Some "Queue unavailable: read failed") partial.pending_error;
  Alcotest.(check (list string)) "audit still received, under its own name" [ "Bash" ]
    (List.map (fun (row : Wire_gate.gate_resolved_row) -> row.tool) partial.recent_resolved);
  Alcotest.(check bool) "audit scan did not cover the window" true
    partial.recent_resolved_partial;
  let rm = List.hd snap.retry_meta in
  Alcotest.(check bool) "the judge's advice and its words" true
    (rm.summary
     = Wire_gate.Summary_available
         { judgment = Wire_gate.Judged_require_human; text = Some "Pushes feature branch" });
  let ws : Wire_common.expected_workspace =
    { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" }
  in
  let res_body =
    Wire_gate.encode_gate_resolution_with_policy ~id:"appr-1" ~approved:true
      ~reason:None ~remember_rule:true ~rule_expires_at:1800000000.0
      ~expected_workspace:ws ()
  in
  Alcotest.(check bool) "remember_rule encoded" true
    (Wire_common.has_field res_body "remember_rule"
     && Wire_common.has_field res_body "rule_expires_at"
     && Wire_common.has_field res_body "expected_workspace");
  let retry_body = Wire_gate.encode_gate_retry ~expected_workspace:ws rm in
  Alcotest.(check bool) "retry closed fields" true
    (Wire_common.has_field retry_body "input_hash"
     && Wire_common.has_field retry_body "sequence"
     && Wire_common.has_field retry_body "exact_attempt"
     && Wire_common.has_field retry_body "summary_attempt_disposition");
  (* 2. Tool approval modes + late approval attempts + ack_uncertain + gate tool events *)
  let modes =
    expect_ok "decode_tool_approval_modes"
      (Wire_gate.decode_tool_approval_modes
         (parse_json
            {|{"data":{"keeperToolApprovalModes":{"overrides":[{"keeper":"alpha","mode":"YOLO"}],"defaultMode":"AUTO","restoreError":null}}}|}))
  in
  Alcotest.(check int) "1 override" 1 (List.length modes.overrides);
  let attempts =
    expect_ok "decode_late_approval_attempts"
      (Wire_gate.decode_late_approval_attempts
         (parse_json
            {|{"data":{"keeperLateApprovalAttempts":{"__typename":"KeeperLateApprovalAttempts","attempts":[{"consumeId":"c-1","keeperName":"alpha","toolName":"Bash","argsFingerprint":"fp-1","consumedAt":1795250000.0}]}}}|}))
  in
  (match attempts with
   | Wire_gate.Late_approval_attempts rows ->
       Alcotest.(check int) "1 late attempt" 1 (List.length rows)
   | Wire_gate.Late_approval_journal_fault _ ->
       Alcotest.fail "expected the attempts member");
  (match
     expect_ok "decode_late_approval_attempts fenced journal"
       (Wire_gate.decode_late_approval_attempts
          (parse_json
             {|{"data":{"keeperLateApprovalAttempts":{"__typename":"KeeperLateApprovalUnavailable","reason":"CORRUPT_JOURNAL"}}}|}))
   with
   | Wire_gate.Late_approval_journal_fault Wire_gate.Late_journal_corrupt -> ()
   | Wire_gate.Late_approval_attempts _
   | Wire_gate.Late_approval_journal_fault Wire_gate.Late_journal_unavailable ->
       Alcotest.fail "expected the corrupt-journal fault");
  let ack_body =
    Wire_gate.encode_hitl_ack_uncertain ~keeper_name:"alpha" ~consume_id:"c-1"
  in
  (match ack_body with
   | `Assoc fields -> Alcotest.(check int) "ack_uncertain exact 3 fields" 3 (List.length fields)
   | _ -> Alcotest.fail "expected object");
  let gte =
    expect_ok "decode_gate_tool_events"
      (Wire_gate.decode_gate_tool_events
         (parse_json
            {|{"data":{"gateToolEvents":{"generatedAt":1795597200.0,"windowMinutes":60,"toolRejections":[{"tool":"Bash","reason":"policy","count":4}],"approvalQueue":{"__typename":"GateApprovalQueue","depth":2,"p50WaitSec":3.5,"p95WaitSec":10.0,"oldestPendingSec":12.0}}}}|}))
  in
  Alcotest.(check int) "gate tool_rejections" 1 (List.length gte.tool_rejections);
  (match gte.queue with
   | Wire_gate.Gate_queue_ready q ->
       Alcotest.(check int) "gate queue depth" 2 q.depth
   | Wire_gate.Gate_queue_unavailable _ -> Alcotest.fail "expected a readable queue");
  let unavailable =
    expect_ok "decode_gate_tool_events unavailable"
      (Wire_gate.decode_gate_tool_events
         (parse_json
            {|{"data":{"gateToolEvents":{"generatedAt":1795597200.0,"windowMinutes":60,"toolRejections":[],"approvalQueue":{"__typename":"GateApprovalQueueUnavailable","title":"Gate durable queue unavailable","operatorDetail":"/q: reset required"}}}}|}))
  in
  (match unavailable.queue with
   | Wire_gate.Gate_queue_unavailable msg ->
       Alcotest.(check string) "unavailable queue carries its reason"
         "Gate durable queue unavailable: /q: reset required" msg
   | Wire_gate.Gate_queue_ready _ ->
       Alcotest.fail "an unreadable queue must not decode as an empty one");
  Alcotest.(check bool) "gate path carries the window variable" true
    (String.ends_with
       ~suffix:"&variables=%7B%22windowMinutes%22%3A180%7D"
       (Wire_gate.gate_tool_events_path ~window_minutes:180 ()));
  (* 3. Tool Quality + Keeper Waiting Inventory + Stateless MCP 2026-07-28 *)
  let tq_json sampling =
    Printf.sprintf
      {|{"data":{"toolQuality":{"generatedAt":"2026-11-24T09:00:00Z","sampling":%S,"total":100,"success":92,"failure":8,"deferred":1,"unsettled":0,"malformed":0,"successRate":92.0,"byTool":[{"name":"masc_status","calls":40,"successPct":100.0,"avgMs":12.5,"outputTruncatedCount":0,"avgOutputChars":250.0}],"byKeeper":[{"name":"alpha","calls":60,"successPct":95.0}],"byRuntime":[{"name":"claude-main","calls":100,"successPct":92.0}],"failureCategories":[{"category":"timeout","count":5}]}}}|}
      sampling
  in
  let tq =
    expect_ok "decode_tool_quality"
      (Wire_tool_quality.decode_tool_quality (parse_json (tq_json "WINDOW_HOURS")))
  in
  Alcotest.(check int) "tool quality total" 100 tq.total;
  Alcotest.(check string) "window sampling reads as window_hours"
    "window_hours" tq.sampling_mode;
  Alcotest.(check int) "tool quality failure categories" 1
    (List.length tq.failure_categories);
  (match Wire_tool_quality.decode_tool_quality (parse_json (tq_json "RECENT_N")) with
   | Ok recent ->
       Alcotest.(check string) "recent sampling reads as recent_n" "recent_n"
         recent.sampling_mode
   | Error msg -> Alcotest.fail msg);
  (match Wire_tool_quality.decode_tool_quality (parse_json (tq_json "BOGUS")) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown sampling must fail to decode");
  Alcotest.(check bool) "tool quality path carries the window variable" true
    (String.ends_with ~suffix:"&variables=%7B%22windowHours%22%3A24.0%7D"
       (Wire_tool_quality.tool_quality_path ~window_hours:24));
  let hdrs = Wire_mcp_tools.mcp_headers ~method_:"tools/call" ~tool_name:"masc_status" () in
  Alcotest.(check (option string)) "MCP-Protocol-Version" (Some "2026-07-28")
    (List.assoc_opt "MCP-Protocol-Version" hdrs);
  Alcotest.(check (option string)) "Mcp-Method" (Some "tools/call")
    (List.assoc_opt "Mcp-Method" hdrs);
  Alcotest.(check (option string)) "Mcp-Name" (Some "masc_status")
    (List.assoc_opt "Mcp-Name" hdrs);
  let mcp_tools =
    expect_ok "decode_mcp_tools_list"
      (Wire_mcp_tools.decode_mcp_tools_list
         (parse_json
            {|{
              "jsonrpc": "2.0",
              "id": 1,
              "result": {
                "tools": [
                  {
                    "name": "masc_board_list",
                    "description": "List board posts",
                    "inputSchema": {
                      "type": "object",
                      "properties": { "limit": { "type": "integer" }, "hearth": { "type": "string" } },
                      "required": ["limit"]
                    }
                  }
                ]
              }
            }|}))
  in
  Alcotest.(check int) "1 mcp tool" 1 (List.length mcp_tools);
  Alcotest.(check (list string)) "required params" [ "limit" ]
    (List.hd mcp_tools).required_params;
  let mcp_res =
    expect_ok "decode_mcp_tools_call_result ok"
      (Wire_mcp_tools.decode_mcp_tools_call_result ~tool_name:"masc_status"
         (parse_json
            {|{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"healthy"}],"isError":false}}|}))
  in
  Alcotest.(check bool) "mcp call ok" false mcp_res.is_error;
  Alcotest.(check (list string)) "mcp call text" [ "healthy" ] mcp_res.content_texts;
  let mcp_err =
    expect_ok "decode_mcp_tools_call_result jsonrpc error"
      (Wire_mcp_tools.decode_mcp_tools_call_result ~tool_name:"masc_status"
         (parse_json
            {|{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"bad params"}}|}))
  in
  Alcotest.(check bool) "mcp call error flagged" true mcp_err.is_error

let test_wave4_layer3_wire_codecs () =
  (* 1. Skills snapshot hands the editor the reference in the published shape *)
  let sk_snap =
    expect_ok "decode_skills_snapshot rebuilds reference_json"
      (Wire_skills.decode_skills_snapshot
         (parse_json
            {|{"data":{"skills":{
              "__typename": "SkillCatalogReady",
              "snapshotRevision": "snap-rev-1",
              "surfaces": [
                {
                  "__typename": "SkillInstructionSurface",
                  "reference": {
                    "identity": { "sourceId": "workspace", "packageId": "ocaml-coding", "name": "ocaml-coding" },
                    "contentRevision": "sha256:abc"
                  },
                  "activationTool": "masc_skill",
                  "execution": "on_demand",
                  "bodyBytes": 12
                }
              ],
              "shadows": [],
              "rejections": [
                { "sourceId": "workspace", "packageId": "notes", "kind": "DOCUMENT_REJECTED",
                  "diagnostics": ["SKILL.md name \"note\" does not match directory \"notes\""] },
                { "sourceId": "workspace", "packageId": "locked", "kind": "DOCUMENT_UNREADABLE",
                  "diagnostics": [] }
              ]
            }}}|}))
  in
  Alcotest.(check (list string)) "a rejected Skill says why"
    [ {|notes: SKILL.md name "note" does not match directory "notes"|}
    ; "locked: document_unreadable" ]
    sk_snap.rejections;
  Alcotest.(check int) "skills surface count" 1 (List.length sk_snap.surfaces);
  Alcotest.(check bool) "reference_json has the published shape" true
    ((List.hd sk_snap.surfaces).reference_json
     = Some
         (`Assoc
            [ ( "identity",
                `Assoc
                  [ ("source_id", `String "workspace");
                    ("package_id", `String "ocaml-coding");
                    ("name", `String "ocaml-coding") ] );
              ("content_revision", `String "sha256:abc") ]));
  (* 2. Skill editor sources, loaded, preview, outcome, refresh *)
  let sources =
    expect_ok "decode_skill_editor_sources"
      (Wire_skills.decode_skill_editor_sources
         (parse_json {|{"status":"ready","sources":[{"source_id":"workspace"},{"source_id":"local"}]}|}))
  in
  Alcotest.(check (list string)) "writable sources" [ "workspace"; "local" ] sources;
  let loaded =
    expect_ok "decode_skill_editor_loaded"
      (Wire_skills.decode_skill_editor_loaded
         (parse_json
            {|{
              "status": "ready",
              "reference": { "identity": { "source_id": "workspace", "package_id": "demo", "name": "demo" }, "content_revision": "rev-1" },
              "snapshot_revision": "snap-1",
              "source_text": "---\nname: demo\n---\nHello",
              "access": "read_write"
            }|}))
  in
  Alcotest.(check string) "loaded access" "read_write"
    (Wire_skills.skill_access_to_string loaded.access);
  let read status reference =
    Wire_skills.decode_skill_editor_loaded
      (`Assoc [ "status", `String status; "reference", reference;
                "snapshot_revision", `String "snap-1"; "source_text", `String "draft";
                "access", `String "read_write" ])
  in
  Alcotest.(check bool) "an error cannot supply writable text" true
    (Result.is_error (read "failed" loaded.reference_json));
  Alcotest.(check bool) "an unversioned read cannot supply writable text" true
    (Result.is_error (read "ready" (`Assoc [ "identity", `Assoc [] ])));
  let prev =
    expect_ok "decode_skill_editor_preview"
      (Wire_skills.decode_skill_editor_preview
         (parse_json
            {|{"ok":true,"status":"valid","preview":{"reference":{"identity":{"source_id":"workspace","package_id":"demo","name":"demo"},"content_revision":"rev-2"}}}|}))
  in
  Alcotest.(check string) "the preview names the skill it checked"
    loaded.reference prev.checked;
  let deleted =
    parse_json
      {|{"status":"deleted_and_published","reference":{"identity":{"source_id":"workspace","package_id":"demo","name":"demo"},"content_revision":"rev-1"},"snapshot_revision":"snap-2","recovery_id":"rec-1","audit_status":"audit_call_returned"}|}
  in
  let decode request json = Wire_skills.decode_skill_editor_outcome ~request json in
  let removal = Wire_skills.Delete_skill loaded.reference_json in
  let update = Wire_skills.Save_skill loaded.reference_json in
  let creation = Wire_skills.Create_skill { source_id = "workspace"; package_id = "demo" } in
  let outcome = expect_ok "decode deleted" (decode removal deleted) in
  Alcotest.(check bool) "delete status and recovery location" true
    (outcome.status = Wire_skills.Skill_deleted_published && outcome.recovery_id = Some "rec-1");
  let document ?(source = "workspace") ?(revision = "rev-2") ?(previous = "rev-1") status =
    let identity =
      `Assoc [ "source_id", `String source; "package_id", `String "demo"; "name", `String "demo" ]
    in
    let reference = `Assoc [ "identity", identity; "content_revision", `String revision ] in
    let fields =
      match status with
      | "saved_and_published" | "saved_but_unpublished" ->
          [ "previous_content_revision", `String previous;
            "previous_body_root", `String "workspace";
            "previous_body_path", `String (".masc/skill-history/" ^ previous ^ ".md") ]
      | _ -> []
    in
    `Assoc ([ "status", `String status; "snapshot_revision", `String "snap-2";
               "reason", `String "catalog unavailable";
               "preview", `Assoc [ "reference", reference ] ] @ fields)
  in
  let unchanged = expect_ok "unchanged" (decode update (document ~revision:"rev-1" "unchanged")) in
  Alcotest.(check bool) "same source and revision" true (unchanged.status = Wire_skills.Skill_unchanged);
  let applied = expect_ok "applied" (decode update (document "saved_and_published")) in
  let unpublished = expect_ok "not live" (decode update (document "saved_but_unpublished")) in
  (match applied.status, unpublished.status with
   | Skill_saved_published applied_change, Skill_saved_unpublished pending ->
       Alcotest.(check bool) "both recover the overwritten document" true
         (applied_change = pending &&
          Wire_skills.history_for_reference ~stale:true applied.status loaded.reference_json =
          Some applied_change.history)
   | _ -> Alcotest.fail "the write result lost the publication distinction");
  let failure code previous =
    Wire_skills.decode_skill_save_failure ~requested:loaded.reference_json
      (`Assoc [ "ok", `Bool false; "code", `String code;
                "previous_content_revision", `String previous;
                "previous_body_root", `String "source";
                "previous_body_path", `String (".masc-skill-history/" ^ previous ^ ".md") ])
  in
  let unknown = expect_ok "previous text survived" (failure "write_failed" "rev-1") in
  Alcotest.(check bool) "a failed replacement only confirms the archive" true
    (match unknown.status with
     | Skill_save_unconfirmed { root = Source_root; previous; _ } ->
         String.equal previous.content_revision "rev-1" && Option.is_none unknown.snapshot_revision
     | _ -> false);
  Alcotest.(check bool) "another error or file cannot supply recovery metadata" true
    (Result.is_error (failure "write_failed" "rev-other") &&
     Result.is_error (failure "previous_body_not_saved" "rev-1"));
  List.iter
    (fun (request, reply) ->
      Alcotest.(check bool) "no confirmation for another action, source or revision" true
        (Result.is_error (decode request reply)))
    [ update, deleted; creation, deleted; removal, document "created_and_published";
      update, document "created_and_published"; creation, document "saved_and_published";
      creation, document ~source:"elsewhere" "created_and_published";
      update, document "saved"; update, document "unchanged";
      update, document ~revision:"rev-1" "saved_and_published";
      update, document ~revision:"rev-1" "saved_but_unpublished";
      update, document ~source:"elsewhere" "saved_and_published";
      update, document ~previous:"rev-9" "saved_but_unpublished" ];
  let refresh =
    expect_ok "decode_skill_refresh_receipt"
      (Wire_skills.decode_skill_refresh_receipt
         (parse_json {|{"ok":true,"snapshot_revision":"snap-3","publication":"published"}|}))
  in
  Alcotest.(check string) "refresh publication" "published" refresh.publication;
  let del_body =
    Wire_skills.encode_skill_delete_body ~reference_json:loaded.reference_json
      ~confirmed:true
  in
  Alcotest.(check bool) "delete body carries confirmed=true" true
    (match del_body with
    | `Assoc fs -> List.assoc_opt "confirmed" fs = Some (`Bool true)
    | _ -> false);
  (* 3. Async requests *)
  let async_snap =
    expect_ok "decode_async_requests"
      (Wire_async_requests.decode_async_requests
         (parse_json
            {|{
              "data": {
                "asyncRequests": {
                  "__typename": "AsyncRequestsReady",
                  "requests": [
                    {
                      "requestId": "req-1",
                      "keeperName": "alpha",
                      "submittedBy": "operator",
                      "status": "RUNNING",
                      "workerOwnership": "RUNTIME_OWNED",
                      "submittedAt": 1795250000.0,
                      "elapsedSec": 3.5
                    }
                  ],
                  "recordErrors": 0
                }
              }
            }|}))
  in
  (match async_snap.state with
  | Wire_async_requests.Async_ready c ->
      Alcotest.(check int) "async active" 1 c.active
  | Wire_async_requests.Async_unavailable _ ->
      Alcotest.fail "expected Async_ready for status=ready");
  Alcotest.(check int) "async rows" 1 (List.length async_snap.requests);
  let async_unavail =
    expect_ok "decode_async_requests unavailable"
      (Wire_async_requests.decode_async_requests
         (parse_json
            {|{
              "data": {
                "asyncRequests": {
                  "__typename": "AsyncRequestsUnavailable",
                  "kind": "DIRECTORY_READ_FAILED",
                  "reason": "disk full"
                }
              }
            }|}))
  in
  (match async_unavail.state with
  | Wire_async_requests.Async_unavailable { status; error_detail } ->
      Alcotest.(check string) "unavailable status" "unavailable" status;
      Alcotest.(check (option string)) "unavailable detail"
        (Some "directory_read_failed: disk full") error_detail
  | Wire_async_requests.Async_ready _ ->
      Alcotest.fail "unavailable broker must not fabricate Async_ready zeros");
  (* 4. Prompts *)
  let prompts =
    expect_ok "decode_prompts_catalog"
      (Wire_prompts.decode_prompts_catalog
         (parse_json
            {|{
              "data": {
                "prompts": {
                  "prompts": [
                    {
                      "id": "prompt-1",
                      "key": "keeper.system",
                      "category": "keeper",
                      "operatorSurface": "PRIMARY",
                      "description": "Base prompt",
                      "effective": "Hello {{name}}",
                      "source": "OVERRIDE",
                      "override": {
                        "id": "text-1",
                        "key": "keeper.system",
                        "value": "Hello {{name}}",
                        "heldBackReason": null,
                        "defaultMoved": false,
                        "revision": "r-1"
                      },
                      "revision": "r-1",
                      "templateVariables": ["name"]
                    }
                  ],
                  "heldBack": [
                    null,
                    {
                      "id": "text-2",
                      "key": "keeper.old",
                      "value": "Old text",
                      "heldBackReason": "unknown prompt",
                      "defaultMoved": true,
                      "revision": "r-2"
                    }
                  ]
                }
              }
            }|}))
  in
  Alcotest.(check int) "prompts count" 1 (List.length prompts.prompts);
  Alcotest.(check (option string)) "the saved text of a prompt"
    (Some "Hello {{name}}")
    (Option.map
       (fun (saved : Wire_prompts.saved_text) -> saved.value)
       (List.hd prompts.prompts).saved);
  Alcotest.(check string) "prompt operator surface" "primary"
    (List.hd prompts.prompts).operator_surface;
  Alcotest.(check bool) "prompt source" true
    ((List.hd prompts.prompts).source = Prompts_graphql_t.OVERRIDE);
  Alcotest.(check (list (pair string (option string)))) "held back overrides after a null entry"
    [ ("keeper.old", Some "unknown prompt") ]
    (List.map
       (fun (h : Wire_prompts.saved_text) -> (h.key, h.held_back_reason))
       prompts.held_back);
  (* 5. Presets *)
  let presets =
    expect_ok "decode_presets_listing"
      (Wire_presets.decode_presets_listing
         (parse_json
            {|{
              "data": {
                "presets": {
                  "presets": [
                    {
                      "name": "baseline",
                      "description": "Stable",
                      "createdAt": "2026-11-24T00:00:00Z",
                      "overrideCount": 2,
                      "overrideKeys": ["a", "b"],
                      "keepers": ["alpha"],
                      "assignmentCount": 1,
                      "laneCount": 2
                    }
                  ],
                  "unreadable": [{ "name": "broken", "reason": "bad toml" }]
                }
              }
            }|}))
  in
  Alcotest.(check int) "presets count" 1 (List.length presets.presets);
  Alcotest.(check (list (pair string int))) "preset counts by name"
    [ ("baseline", 2) ]
    (List.map
       (fun (p : Wire_presets.preset_manifest) -> (p.name, p.override_count))
       presets.presets);
  Alcotest.(check (list (pair string string))) "unreadable presets"
    [ ("broken", "bad toml") ]
    (List.map
       (fun (u : Wire_presets.preset_unreadable) -> (u.name, u.reason))
       presets.unreadable);
  let pdet =
    expect_ok "decode_preset_detail"
      (Wire_presets.decode_preset_detail
         (parse_json
            {|{
              "data": {
                "preset": {
                  "__typename": "PresetDetailFound",
                  "preset": {
                    "name": "baseline",
                    "description": "Stable",
                    "createdAt": "2026-11-24T00:00:00Z",
                    "promptOverrides": [{ "key": "a" }],
                    "instructions": [{ "keeperFile": "alpha" }],
                    "assignments": [{ "keeper": "alpha", "runtime": "claude" }],
                    "lanes": [{ "laneId": "verifier_exact" }]
                  },
                  "directory": "/tmp/.masc/presets/baseline",
                  "savedSettings": { "status": "DIFFERS", "reason": null },
                  "jobsBackToDefault": [
                    { "job": "librarian_exact", "onNow": false, "onAfter": true, "lacks": null },
                    { "job": "workspace_memory_reader", "onNow": true, "onAfter": false, "lacks": null },
                    { "job": "verifier_exact", "onNow": true, "onAfter": true, "lacks": "ABLE_ACCOUNT" }
                  ],
                  "defaultPrompts": { "status": "MATCHES", "changes": [] }
                }
              }
            }|}))
  in
  Alcotest.(check string) "preset detail saved_settings" "differs"
    pdet.saved_settings_status;
  Alcotest.(check (list string)) "preset detail lane_ids" [ "verifier_exact" ]
    pdet.lane_ids;
  Alcotest.(check bool) "a job a restore turns on again, one it turns off and one it stops" true
    (pdet.jobs_back_to_default
    = Some
        [ { Wire_presets.job = "librarian_exact"; on_now = false; on_after = true; lacks = None }
        ; { job = "workspace_memory_reader"; on_now = true; on_after = false; lacks = None }
        ; { job = "verifier_exact"; on_now = true; on_after = true; lacks = Some Lacks_able_account }
        ]);
  let decode = Wire_presets.decode_preset_restore_report ~name:"baseline" in
  let simple = parse_json {|{
    "ok":true,
    "report":{
      "restored":"baseline", "autosave":"before",
      "prompt_overrides":{"effect":"immediate","applied":[],"skipped":[]},
      "instructions":{"effect":"keeper_restart","applied":[],"skipped":[]},
      "runtime":{"effect":"runtime_commit","status":"unchanged"}
    }
  }|} in
  let replace key value = function
    | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
    | _ -> Alcotest.fail "expected object"
  in
  let report = Yojson.Safe.Util.member "report" simple in
  let changed key value = replace "report" (replace key value report) simple in
  let names = Yojson.Safe.Util.member "instructions" report in
  let without_backup = `Assoc (List.remove_assoc "autosave" (Yojson.Safe.Util.to_assoc report)) in
  List.iter (fun body ->
      Alcotest.(check bool) "no inferred restore or invented backup" true (Result.is_error (decode body)))
    [ report; replace "ok" (`Bool false) simple; replace "error" (`String "refused") simple;
      changed "restored" (`String "other"); replace "report" without_backup simple;
      changed "autosave" (`String "  "); changed "autosave" (`Int 42); changed "autosave" (`String "../other");
      changed "instructions" (replace "applied" (`List [ `Null ]) names);
      changed "instructions" (replace "effect" (`String "immediate") names) ];
  let actual = expect_ok "valid restore" (decode simple) in
  Alcotest.(check string) "the server names the backup" "before" actual.autosave;
  let save = Wire_presets.decode_preset_saved ~name:"baseline" in
  let saved = parse_json {|{"ok":true,"preset":{"name":"baseline","description":"",
      "created_at":"2026-10-07T02:15:46Z","override_count":1,"override_keys":["keeper.worldview"],
      "keepers":[],"assignment_count":0,"lane_count":0}}|} in
  let manifest = Yojson.Safe.Util.member "preset" saved in
  let bad_count = replace "preset" (replace "override_count" (`Int 0) manifest) saved in
  let wrong = replace "preset" (replace "name" (`String "other") manifest) saved in
  ignore (expect_ok "save" (save saved));
  List.iter (fun body ->
      Alcotest.(check bool) "save requires this preset and consistent counts" true
        (Result.is_error (save body)))
    [ wrong; bad_count; simple; replace "success" (`Bool false) saved;
      replace "error_code" (`String "denied") saved ];
  let delete = Wire_presets.decode_preset_deleted ~name:"baseline" in
  ignore (expect_ok "delete" (delete (parse_json {|{"ok":true,"deleted":"baseline"}|})));
  Alcotest.(check bool) "another preset was deleted" true
    (Result.is_error (delete (parse_json {|{"ok":true,"deleted":"other"}|})));
  let module R = Runtime_commit_wire in
  let receipt durability lock_warnings =
    R.Commit.make ~source_revision:(R.config_source_revision_of_text "[keeper]\n")
      ~order:(R.next_config_commit_order None) ~durability ~lock_warnings
    |> R.Commit.to_yojson
  in
  let commit =
    receipt (R.Durability_unconfirmed { detail = "fsync: EIO" })
      [ R.Config_lock_release_unconfirmed "not released" ]
  in
  let kept = parse_json {|{"status":"kept","reason":"busy","requires_restart":false,
    "next_boot_publishes":false}|} in
  let committed =
    `Assoc [ "effect", `String "runtime_commit"; "status", `String "committed";
      "comments_lost", `Bool true; "commit", commit; "exact_output_registry", kept ]
  in
  let with_commit value = replace "commit" value committed in
  let with_registry value = replace "exact_output_registry" value committed in
  let without key obj = `Assoc (List.remove_assoc key (Yojson.Safe.Util.to_assoc obj)) in
  let applied = parse_json {|{"status":"applied","requires_restart":false}|} in
  let idle = parse_json {|{"status":"unpublished","requires_restart":false,"reason":null}|} in
  List.iter (fun runtime ->
      Alcotest.(check bool) "reject missing or contradictory runtime evidence" true
        (Result.is_error (decode (changed "runtime" runtime))))
    [ replace "status" (`String "unchanged") committed;
      replace "commit" commit (Yojson.Safe.Util.member "runtime" report);
      without "commit" committed;
      with_commit (without "order" commit);
      with_commit (replace "order" (`String "0") commit);
      with_commit (without "source_revision" commit);
      with_commit (replace "source_revision" (`String "guess") commit);
      with_commit (replace "durability" (`String "durable") commit);
      with_commit (replace "warnings" (parse_json {|[{"code":"lock","detail":"busy"}]|}) commit);
      with_registry (replace "requires_restart" (`Bool true) kept);
      with_registry (replace "next_boot_publishes" (`Bool true) kept);
      with_registry (without "next_boot_publishes" kept);
      with_registry (without "requires_restart" applied);
      with_registry (replace "reason" (`String "failed") applied);
      with_registry (without "reason" idle);
      with_registry (replace "reason" (`String "  ") idle) ];
  List.iter (fun (registry, warnings) ->
      let runtime = replace "commit" (receipt R.Durable []) (with_registry registry) in
      let actual = expect_ok "durable" (decode (changed "runtime" runtime)) in
      Alcotest.(check bool) "unpublished jobs carry only the reported warning" true
        (actual.runtime_outcome =
           Wire_presets.Preset_runtime_committed { comments_lost = true; warnings }))
    [ applied, []; idle, [];
      replace "reason" (`String "no slot") idle, [ Wire_presets.Preset_jobs_idle "no slot" ] ];
  let instructions =
    parse_json {|{"effect":"keeper_restart","applied":["alpha"],
      "skipped":[{"key":"beta","reason":"no keeper TOML"}]}|}
  in
  let restored = report |> replace "runtime" committed |> replace "instructions" instructions in
  let prep =
    expect_ok "decode_preset_restore_report" (decode (replace "report" restored simple))
  in
  Alcotest.(check bool) "preset restore says what is not as it should be" true
    (prep.runtime_outcome
    = Wire_presets.Preset_runtime_committed
        {
          comments_lost = true;
          warnings =
            [
              Preset_disk_unconfirmed "fsync: EIO";
              Preset_lock_release_unconfirmed "not released";
              Preset_jobs_kept "busy";
            ];
        });
  Alcotest.(check (list (pair string string))) "and what it skipped"
    [ ("beta", "no keeper TOML") ]
    prep.skipped

let test_wave4_layer4_wire_codecs () =
  let valid_sha = String.make 64 'a' in
  let open Yojson.Safe.Util in
  let rd =
    expect_ok "decode_exact_lane_run_detail"
      (Wire_lane_runs.decode_exact_lane_run_detail
         (parse_json
            {|{
              "data": {
                "laneRun": {
                  "__typename": "LaneRunDetailFound",
                  "generatedAt": "2026-11-24T00:00:00Z",
                  "run": {
                    "runId": "run-99",
                    "runKind": "EXACT_OUTPUT",
                    "lane": "verifier",
                    "subjectId": "task-1",
                    "status": "SUCCEEDED",
                    "startedAt": 1700000000.0,
                    "actor": "alpha",
                    "elapsedSeconds": 1.25,
                    "selectedSlot": "s1"
                  },
                  "inputJson": "{\"q\":\"hi\"}",
                  "outputJson": "{\"ok\":true}",
                  "inputAvailability": { "state": "AVAILABLE", "error": null },
                  "outputAvailability": { "state": "AVAILABLE", "error": null },
                  "skillEvidenceState": "NO_KEEPER_SKILLS"
                }
              }
            }|}))
  in
  Alcotest.(check string) "exact run detail run_id" "run-99" rd.run_id;
  Alcotest.(check (option string)) "exact run skill evidence"
    (Some "no_keeper_skills") rd.skill_evidence_state;
  let with_error field code =
    let unavailable =
      `Assoc [ "state", `String "UNAVAILABLE"; "error", `Assoc ["code", `String code] ]
    in
    let fields = Yojson.Safe.Util.to_assoc rd.raw_json in
    let run = `Assoc ((field, unavailable) :: List.remove_assoc field fields) in
    expect_ok "lane payload availability"
      (Wire_lane_runs.decode_exact_lane_run_detail_read
         (`Assoc ["data", `Assoc ["laneRun", run]]))
  in
  List.iter (fun field ->
    Alcotest.(check bool) "changed row requires a fresh read" true
      (with_error field "SNAPSHOT_CHANGED"
       = Wire_lane_runs.Lane_run_detail_changed { run_id = rd.run_id }))
    ["inputAvailability"; "outputAvailability"];
  Alcotest.(check bool) "one missing payload keeps the usable side" true
    (with_error "outputAvailability" "MISSING_COMPLETION"
     |> function
     | Wire_lane_runs.Lane_run_detail_found d -> d.input_json = rd.input_json && d.output_json = None
     | Wire_lane_runs.Lane_run_detail_changed _ | Wire_lane_runs.Lane_run_detail_ambiguous _
     | Wire_lane_runs.Lane_run_detail_not_found _ -> false);
  (* 3. Lane Add-ons operator codecs *)
  let decl_create =
    Wire_lane_addons.encode_addon_declaration_save ~mode:`Create ~file_name:"demo.toml"
      ~source_text:"id = \"demo\"" ~expected_source_revision:(Some valid_sha)
  in
  Alcotest.(check bool) "addon decl create omits expected_source_revision" true
    (decl_create |> member "expected_source_revision" = `Null);
  let decl_save =
    Wire_lane_addons.encode_addon_declaration_save ~mode:`Save ~file_name:"demo.toml"
      ~source_text:"id = \"demo\"" ~expected_source_revision:(Some valid_sha)
  in
  Alcotest.(check string) "addon decl save includes valid sha" valid_sha
    (decl_save |> member "expected_source_revision" |> to_string);
  let act_body =
    Wire_lane_addons.encode_lane_addon_action ~instance_id:"inst-1"
      ~expected_incarnation:"inst-1" ~request_id:"tui-addon-1"
      ~action:(`Assoc [ ("op", `String "ping") ])
  in
  Alcotest.(check string) "addon act expected_incarnation" "inst-1"
    (act_body |> member "expected_incarnation" |> to_string);
  let asks =
    expect_ok "decode_lane_addon_asks"
      (Wire_lane_addons.decode_lane_addon_asks
         (parse_json
            {|{"asks":[{"declaration_id":"decl-1","title":"Demo","ask_id":"ask-1","asked_at":1700000002.0,
               "study":{"instance_id":"worker-3","questions_lane":"lesson/round","review_lane":"lesson/recall",
                        "measures_lane":"lesson/scores","sessions_lane":"lesson/attempts"},
               "questions":[{"question_id":"q-1","header":"Approval","prompt":"Confirm?","mode":"single"}],"resolution":{"state":"open"}},
              {"declaration_id":"decl-1","title":"Demo","ask_id":"ask-2","asked_at":1700000002.0,"keeper":{"name":"alpha","called":true},
               "questions":[],"resolution":{"state":"open"}},
              {"declaration_id":"decl-1","title":"Demo","ask_id":"ask-3","asked_at":1700000002.0,
               "keeper":{"name":"beta","called":false,"detail":"no call seen"},"questions":[],"resolution":{"state":"open"}}]}|}))
  in
  Alcotest.(check (list (option (pair string (option string))))) "whom each addon ask is for"
    [None; Some ("alpha", None); Some ("beta", Some "no call seen")]
    (List.map (fun (row : Wire_lane_addons.lane_addon_ask_row) ->
       Option.map (fun (asked : Wire_lane_addons.lane_addon_ask_keeper) ->
         asked.keeper_name, asked.package_only) row.asked_for) asks);
  Alcotest.(check bool) "addon ask resolution state" true
    (match (List.hd asks).resolution with Wire_approvals.Ask_open -> true | _ -> false);
  Alcotest.(check (list (option string))) "only the announced study has a worker"
    [Some "worker-3"; None; None]
    (List.map (fun (row : Wire_lane_addons.lane_addon_ask_row) ->
       match row.study with
       | Some (Wire_lane_addons.Serving study) -> Some study.instance_id
       | Some (Waiting_for_worker | Study_disabled) | None -> None) asks);
  Alcotest.(check bool) "a study without its namespaced lanes cannot be opened"
    true (Result.is_error (Wire_lane_addons.decode_lane_addon_asks (parse_json
      {|{"asks":[{"declaration_id":"decl-1","title":"Demo","ask_id":"ask-1",
         "asked_at":1,"questions":[],"resolution":{"state":"open"},"study":{"instance_id":"worker-3"}}]}|})));
  Alcotest.(check bool) "a session lane cannot also carry the answer keys"
    true (Result.is_error (Wire_lane_addons.decode_study_address (parse_json
      {|{"study":{"instance_id":"active","questions_lane":"lessons","measures_lane":"score",
          "review_lane":"review","sessions_lane":"lessons"}}|})));
  let answers = parse_json
      {|[{"question_id":"q-1","response":{"kind":"chose","choice_ids":["yes"]}},
          {"question_id":"q-2","response":{"kind":"wrote","text":"note"}},
          {"question_id":"q-3","response":{"kind":"skipped"}}]|} in
  let decoded = expect_ok "decode structured slash answers" (Wire_approvals.decode_ask_answers answers) in
  let answer_request = Wire_lane_addons.encode_lane_addon_ask_answer
      ~declaration_id:"decl-1" ~ask_id:"ask-1" ~answers:decoded () in
  Alcotest.(check string) "slash and modal use the same answer shape"
    (Yojson.Safe.to_string answers) (Yojson.Safe.to_string (member "answers" answer_request));
  Alcotest.(check bool) "answers reject unknown response kinds" true
    (Result.is_error (Wire_approvals.decode_ask_answers
        (parse_json {|[{"question_id":"q-1","response":{"kind":"choose"}}]|})));
  let missed_by body =
    Wire_lane_addons.decode_lane_addon_ask_answer (parse_json body)
    |> Result.map (Option.map (fun (untold : Wire_lane_addons.untold_keeper) ->
         untold.keeper_name, untold.detail))
  in
  List.iter (fun (label, body, expected) ->
      Alcotest.(check (option (pair string string))) label expected (expect_ok label (missed_by body)))
    [ "a server that does not say who was told", {|{"recorded":true}|}, None
    ; "an answer for nobody in particular", {|{"recorded":true,"told":null}|}, None
    ; "an answer that reached the Keeper", {|{"recorded":true,"told":{"keeper":"alpha","delivered":true}}|}, None
    ; "an answer that did not reach the Keeper",
      {|{"recorded":true,"told":{"keeper":"alpha","delivered":false,"detail":"its queue is closed"}}|},
      Some ("alpha", "its queue is closed") ];
  Alcotest.(check bool) "an answer that did not reach the Keeper says why" true
    (Result.is_error (missed_by {|{"recorded":true,"told":{"keeper":"alpha","delivered":false}}|}));
  (* 4. Browser operator codecs *)
  let sc_req =
    Wire_browser_lane.encode_browser_scene_request ~client_id:"cl-1" ~tab_id:7
      ~view:`Regions
  in
  Alcotest.(check string) "browser scene lane" "live"
    (sc_req |> member "lane" |> to_string);
  Alcotest.(check int) "browser scene tabId" 7
    (sc_req |> member "tabId" |> to_int)

let test_browser_view_receipts () =
  let open Wire_browser_lane in
  let client_id, tab_id = "cl-1", 7 in
  let view = `Regions in
  let read_scene = decode_browser_scene_response ~client_id ~tab_id ~view in
  let read_shot = decode_browser_screenshot_response ~client_id ~tab_id in
  let body fields = `Assoc ["ok", `Bool true; "data", `Assoc fields] in
  let connection =
    ["clientId", `String client_id; "tabId", `Int tab_id; "browserSpace", `Assoc ["id", `Int 3];
     "url", `String "about:blank"; "title", `String ""]
  in
  let replace name value rows = (name, value) :: List.remove_assoc name rows in
  let read label = function
    | View_read value -> value
    | View_deferred | View_refused _ -> Alcotest.fail label
  in
  let viewport = `Assoc ["width", `Int 1280; "height", `Int 720; "scrollX", `Int 0; "scrollY", `Int 0] in
  let control =
    ["nodeId", `String "n1"; "kind", `String "control"; "tag", `String "button";
     "text", `String "Go"; "clickable", `Bool true; "editable", `Bool false; "disabled", `Bool false]
  in
  let scene =
    connection @ ["schema", `String "masc.browser.scene.v1"; "documentId", `String "doc";
      "view", `String "regions"; "viewport", viewport; "truncated", `Bool true;
      "nodes", `List [`Assoc control]]
  in
  let sc = read "scene" (expect_ok "scene" (read_scene (body scene))) in
  Alcotest.(check (option int)) "space ID" (Some 3) sc.target.target_space;
  Alcotest.(check (float 0.)) "viewport width" 1280. sc.width;
  Alcotest.(check bool) "partial scene" true sc.truncated;
  let node = List.hd sc.nodes in
  (match node.kind with
   | Control { clickable; editable; disabled } ->
       Alcotest.(check (triple bool bool bool)) "control fields" (true,false,false)
         (clickable,editable,disabled)
   | Text | Region | Raster -> Alcotest.fail "expected control");
  List.iter (fun fields ->
    ignore (expect_err "invalid scene" (read_scene (body fields)) : string))
    [ replace "clientId" (`String "other") scene; replace "tabId" (`Int 6) scene
    ; replace "view" (`String "content") scene; List.remove_assoc "truncated" scene
    ; List.remove_assoc "viewport" scene; List.remove_assoc "nodes" scene
    ; replace "nodes" (`List [`Assoc (List.remove_assoc "editable" control)]) scene ];
  let png = expect_ok "encode PNG" (Rgb_png.encode ~width:1 ~height:1 ~rgb:"abc") in
  let shot = ("mimeType", `String "image/png") :: ("data", `String (Base64.encode_string png)) :: connection in
  let sh = read "shot" (expect_ok "screenshot" (read_shot (body shot))) in
  Alcotest.(check int) "decoded PNG bytes" (String.length png) sh.image_bytes;
  Alcotest.(check int) "tab ID" tab_id sh.target.target_tab;
  List.iter (fun fields ->
    ignore (expect_err "invalid capture" (read_shot (body fields)) : string))
    [ replace "clientId" (`String "other") shot; replace "tabId" (`Int 8) shot
    ; List.remove_assoc "data" shot; List.remove_assoc "mimeType" shot
    ; replace "data" (`String "AAAA") shot; replace "data" (`String "!") shot
    ; replace "data" (`String (Base64.encode_string (String.sub png 0 (String.length png - 1)))) shot ];
  let bad = `Assoc ["ok", `String "yes"; "data", `Assoc scene] in
  ignore (expect_err "bad status" (read_scene bad) : string);
  ignore (expect_err "missing status" (read_shot (`Assoc ["data", `Assoc shot])) : string);
  let pending = `Assoc ["ok", `Bool false; "status", `String "deferred"] in
  (match expect_ok "pending read" (read_shot pending) with
   | View_deferred -> ()
   | View_read _ | View_refused _ -> Alcotest.fail "capture not yet confirmed")

let test_browser_operation_receipts () =
  let open Wire_browser_lane in
  let decode = decode_browser_op_receipt ~request:Command in
  let envelope data = `Assoc ["ok", `Bool true; "data", `Assoc data] in
  let command status ok =
    let payload = `Assoc ["ok", `Bool ok; "data", `Assoc []] in
    let answer = `Assoc ["status", `String status; "payload", payload] in
    let value = `Assoc ["reply", `String "issue"; "answer", answer] in
    envelope ["isError", `Bool false; "structuredContent", value]
  in
  let confirmed = expect_ok "browser command" (decode (command "answered" true)) in
  Alcotest.(check bool) "the tool and browser confirmed" true (confirmed = Command_completed);
  List.iter (fun value ->
    ignore (expect_err "missing or contradictory command outcome" (decode value) : string))
    [ `Assoc []; `Assoc ["ok", `Bool true]; `Assoc ["ok", `String "true"; "data", `Assoc []]
    ; envelope ["isError", `String "false"]; envelope ["isError", `Bool false]
    ; command "timed_out" true; command "answered" false ];
  let failed = envelope ["isError", `Bool true;
                         "content", `List [`Assoc ["type", `String "text"; "text", `String "tab closed"]]] in
  Alcotest.(check bool) "inner MCP error survives HTTP acceptance" true
    (expect_ok "tool failure" (decode failed) = Operation_failed "tab closed");
  let request = Interaction { client_id = "cl-1"; tab_id = 7; action = "click"; expected_url = None } in
  let interact = decode_browser_op_receipt ~request in
  let pending = `Assoc ["ok", `Bool false; "status", `String "deferred"] in
  Alcotest.(check bool) "deferred action" true
    (expect_ok "deferred" (interact pending) = Operation_deferred);
  let action client tab name = envelope
    ["clientId", `String client; "tabId", `Int tab; "action", `String name] in
  let clicked = expect_ok "click" (interact (action "cl-1" 7 "click")) in
  Alcotest.(check bool) "interaction belongs to the pinned tab" true
    (clicked = Interaction_completed { target_client = "cl-1"; target_space = None; target_tab = 7 });
  List.iter (fun value ->
    ignore (expect_err "interaction without its own receipt" (interact value) : string))
    [ envelope []; action "other" 7 "click"; action "cl-1" 8 "click";
      action "cl-1" 7 "fill"; command "answered" true ]

let test_study_observation () =
  let open Wire_study in
  let history = parse_json
    {|{"asks":[{"declaration_id":"a","title":"Course","ask_id":"new","asked_at":10,
         "study":{"instance_id":"active","questions_lane":"lessons","measures_lane":"score","review_lane":"review","sessions_lane":"sessions"},
         "questions":[],"resolution":{"state":"open"}},
       {"declaration_id":"a","title":"Course","ask_id":"done","asked_at":1,
         "study":{"instance_id":"active","questions_lane":"lessons","measures_lane":"score","review_lane":"review","sessions_lane":"sessions"},
         "questions":[],"resolution":{"state":"answered","answered_at":2,"answered_question_ids":["q"]}}]}|} in
  let target = match expect_ok "last answered study" (Test_wire_study.inline Latest history) with
    | Latest_answer (Some target) -> target
    | Latest_answer None | Recorded_awaiting_worker _ | Results _ -> Alcotest.fail "missing answer"
  in
  let observe ?(grading = `Null) ?(written = false) ?(stopping = false)
      ?(observed_at = `Float 2.25) id kind =
    let instance = `Assoc ["instance_id", `String id; "configuration", `Assoc ["id", `String "a"];
                           "runtime_presence", `String "live"; "stopping", `Bool stopping] in
    let row lane fields =
      `Assoc ["lane_id", `String (id ^ "/" ^ lane); "observed_at", observed_at; "fields", `Assoc fields]
    in
    let fields = Yojson.Safe.Util.to_assoc (parse_json
      {|{"topic":"cursor","item_id":"i1","question":{"question_id":"q","header":"Records",
         "prompt":"What advances?","mode":"multi","free_text":{"kind":"choices_only"},
         "choices":[{"choice_id":"x","label":"session"},
           {"choice_id":"y","label":"clock"}]},"response":{"kind":"chose","choice_ids":["y"]},
         "key":{"kind":"choices","choice_ids":["x"]},"explanation":"Only a posed session counts.",
         "judgments":[{"request_id":"g1","rationale":"Earlier grade."},
                      {"request_id":"g2","rationale":"This answer used time."}],
         "sources":[{"source_id":"notes","pin":"demo@2","quote":"A posed session advances."}]}|}) in
    let fields =
      if not written then fields else
        ("question", parse_json {|{"prompt":"Explain.","mode":"single","free_text":{"kind":"allowed"},"choices":[]}|})
        :: ("response", parse_json {|{"kind":"wrote","text":"A clock."}|})
        :: ("key", parse_json {|{"kind":"rubric","points":["Mention the session."]}|})
        :: List.fold_left (fun f key -> List.remove_assoc key f) fields ["question"; "response"; "key"]
    in
    let rows = [row "lessons" ["ask_id", `String "earlier"];
                row "lessons" (["ask_id", `String "done"; "verdict", `String kind; "grading", grading] @ fields);
                row "review" (("latest", `String kind) :: fields);
                row "score" ["score", parse_json {|{"n":2,"d":3}|};
                             "participation", parse_json {|{"n":3,"d":4}|};
                             "recovery", parse_json {|{"n":0,"d":0}|}]] in
    Test_wire_study.inline (Snapshot target) (`Assoc ["instances", `List [instance]; "rows", `List rows])
  in
  (match expect_ok "latest installed observation" (observe "active" "incorrect") with
   | Results { round = [{ response = Some ["clock"]; expected = Choices ["session"];
                           observed_at = at; judgment_id = Some "g2";
                           rationale = Some "This answer used time.";
                           explanation = Some "Only a posed session counts.";
                           verdict = Incorrect; sources = [{ pin = "demo@2"; _ }]; _ }];
               review = [{ item_id = "i1"; observed_at = reviewed_at; judgment_id = Some "g2";
                           rationale = Some "This answer used time.";
                           explanation = Some "Only a posed session counts."; _ }];
               measures = Some { score = { n = 2; d = 3 }; recovery = { d = 0; _ }; _ } }
     when Float.equal at 2.25 && Float.equal reviewed_at 2.25 -> ()
   | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "the round, score or review came from the wrong record");
  Alcotest.(check bool) "an unknown attempt time cannot stand in for an earlier answer" true
    (Result.is_error (observe ~observed_at:`Null "active" "incorrect"));
  Alcotest.(check bool) "a replacement instance cannot supply this grade" true
    (Result.is_error (observe "replaced" "incorrect"));
  Alcotest.(check bool) "a retiring instance cannot supply this grade" true
    (Result.is_error (observe ~stopping:true "active" "incorrect"));
  (match expect_ok "written feedback" (observe ~written:true "active" "incorrect") with
   | Results { round = [{ expected = Rubric ["Mention the session."];
                          rationale = Some "This answer used time.";
                          explanation = Some "Only a posed session counts."; _ }];
               review = [{ expected = Rubric _; explanation = Some _; rationale = Some _; _ }]; _ } -> ()
   | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "a graded written answer keeps its rubric and explanation");
  let grading = parse_json {|{"state":"waiting","delivery":{"state":"grants_changed"}}|} in
  (match expect_ok "grade withheld" (observe ~grading "active" "awaiting_judgment") with
   | Results {round = [{verdict = Awaiting_judgment; grading_problem = Some Grants_changed; _}]; _} -> ()
   | Results _ | Latest_answer _ | Recorded_awaiting_worker _ -> Alcotest.fail "missing change of source permissions");
  Alcotest.(check bool) "unknown verdict is not graded" true
    (Result.is_error (observe "active" "submitted"))

let test_board_receipts () =
  let open Wire_board_mutation in
  let receipt ?(ok = true) ?(state = "completed") ?(extra = []) tool_name data =
    `Assoc [ "ok", `Bool ok;
             "result", `Assoc ([ "disposition", `String state; "tool_name", `String tool_name;
                                  "data", data ] @ extra) ] in
  let digest text = `String (Agent_core_sha256.hex text) in
  let saved fields = `Assoc ([ "id", `String "written"; "author", `String "dana";
                                "unresolved", `List [ `String "nobody" ] ] @ fields) in
  let confirmed = Ok (Published { id = "written"; unresolved = [ "nobody" ] }) in
  let posting = post ~title:" Title " ~body:" Body " ~hearth:(Some "Ops")
      ~attachment_ids:["one"; "two"; "one"] in
  let posted text = saved [ "title", `String "Title"; "hearth", `String "ops";
                             "body_sha256", digest text; "attachment_ids", `List [ `String "one"; `String "two" ] ] in
  let tool = "masc_board_post" in
  Alcotest.(check bool) "normalized title, digest, attachments and unresolved recipients" true
    (posting (receipt tool (posted "Body")) = confirmed);
  List.iter (fun body ->
      Alcotest.(check bool) "draft needs the same completed post" true (Result.is_error (posting body)))
    [ `Assoc [ "ok", `Bool true ]; receipt tool (posted "Other");
      receipt ~ok:false tool (posted "Body"); receipt ~state:"deferred" tool (posted "Body") ];
  let failure disposition data = receipt ~ok:false ~state:"failed"
      ~extra:[ "effect_disposition", `String disposition ] tool data in
  let committed = `Assoc [ "committed_post_id", `String "stored" ] in
  Alcotest.(check bool) "only a proven commit survives a response error" true
    (post_after_error (failure "proven_post_effect" committed)
       = Ok (Post_confirmed (Committed_without_reply "stored"))
     && post_after_error (failure "effect_outcome_unknown" `Null) = Ok Post_unconfirmed
     && Result.is_error (post_after_error (failure "proven_pre_effect" `Null)));
  let reply = comment ~post_id:"p" ~parent_id:(Some "reply-to") ~content:"comment" in
  let replied target parent text =
    receipt "masc_board_comment" (saved [ "post_id", `String target; "parent_id", parent;
                                         "content_sha256", digest text ]) in
  Alcotest.(check bool) "matching comment" true
    (reply (replied "p" (`String "reply-to") "comment") = confirmed);
  List.iter (fun body ->
      Alcotest.(check bool) "reject a different post, parent or body" true (Result.is_error (reply body)))
    [ replied "other" (`String "reply-to") "comment"; replied "p" `Null "comment";
      replied "p" (`String "reply-to") "other" ];
  let cast = vote ~target:(`Comment "c") ~direction:`Down in
  let voted target direction changed =
    let fields = [ "comment_id", `String target; "direction", `String direction; "changed", `Bool changed ] in
    receipt "masc_board_comment_vote" (`String "arbitrary text")
      ~extra:[ "metadata", `Assoc [ "vote", `Assoc fields ] ] in
  Alcotest.(check bool) "ignore presentation text and distinguish duplicate votes" true
    (cast (voted "c" "down" true) = Ok Recorded && cast (voted "c" "down" false) = Ok Already_voted
     && Result.is_error (cast (voted "c" "up" true)) && Result.is_error (cast (voted "other" "down" true)));
  let gql_wrap field payload =
    `Assoc [ ("data", `Assoc [ (field, payload) ]) ]
  in
  let pinned = pin ~post_id:"p" ~node_id:"node-p" ~pinned:false in
  let pin_written entry =
    gql_wrap "setBoardPostPinned"
      (`Assoc [ ("__typename", `String "BoardEntryWritten"); ("entry", entry) ])
  in
  let pin_entry ~node_id ~post_id ~is_pinned =
    `Assoc
      [ ("__typename", `String "BoardPost")
      ; ("id", `String node_id)
      ; ("postId", `String post_id)
      ; ("pinned", `Bool is_pinned)
      ]
  in
  let pin_failed detail =
    gql_wrap "setBoardPostPinned"
      (`Assoc [ ("__typename", `String "BoardWriteFailed"); ("detail", `String detail) ])
  in
  Alcotest.(check bool) "pin requires matching state or refusal" true
    (pinned (pin_written (pin_entry ~node_id:"node-p" ~post_id:"p" ~is_pinned:false))
     = Ok Pin_confirmed
     && pinned (pin_written `Null) = Ok Pin_confirmed
     && pinned (pin_failed "not authorized") = Ok (Pin_refused "not authorized")
     && Result.is_error
          (pinned (pin_written (pin_entry ~node_id:"node-p" ~post_id:"p" ~is_pinned:true)))
     && Result.is_error
          (pinned (pin_written (pin_entry ~node_id:"node-other" ~post_id:"p" ~is_pinned:false)))
     && Result.is_error
          (pinned (pin_written (pin_entry ~node_id:"node-p" ~post_id:"other" ~is_pinned:false)))
     && Result.is_error
          (pinned (`Assoc [ ("data", `Null); ("errors", `List [ `Assoc [ ("message", `String "denied") ] ]) ])));
  let delete_resp payload =
    delete ~node_id:"node-p" (gql_wrap "deleteBoardPost" payload)
  in
  Alcotest.(check bool) "deletion outcome distinguishes durable, pending, decision, and refusal" true
    (delete_resp
       (`Assoc [ ("__typename", `String "BoardPostDeleted"); ("deletedId", `String "node-p") ])
     = Ok (Delete_outcome Deleted)
     && delete_resp
          (`Assoc
             [ ("__typename", `String "BoardPostDeletionPending")
             ; ("goneId", `String "node-p")
             ; ("detail", `String "persisting")
             ])
        = Ok (Delete_outcome Persistence_pending)
     && delete_resp
          (`Assoc
             [ ("__typename", `String "BoardPostDeletionPending")
             ; ("goneId", `Null)
             ; ("detail", `String "waiting for confirmation")
             ])
        = Ok (Delete_outcome Decision_pending)
     && delete_resp
          (`Assoc [ ("__typename", `String "BoardWriteFailed"); ("detail", `String "forbidden") ])
        = Ok (Delete_refused "forbidden")
     && Result.is_error
          (delete_resp
             (`Assoc [ ("__typename", `String "BoardPostDeleted"); ("deletedId", `String "node-other") ]))
     && Result.is_error
          (delete_resp
             (`Assoc
                [ ("__typename", `String "BoardPostDeletionPending")
                ; ("goneId", `String "node-other")
                ; ("detail", `String "persisting")
                ]))
     && Result.is_error
          (delete ~node_id:"node-p"
             (`Assoc [ ("data", `Null); ("errors", `List [ `Assoc [ ("message", `String "denied") ] ]) ])))

let suites =
  [ ( "operator_waves"
    , [ Alcotest.test_case "Board writes require their own receipts" `Quick test_board_receipts
      ; Alcotest.test_case "Feature Wave 4 Layer 1: Turn Flow, Memory OS snapshot, Checkpoints, Operator Note & AG-UI Retry/Progress" `Quick
            test_wave4_layer1_wire_codecs
      ; Alcotest.test_case "Feature Wave 4 Layer 2: HITL Gate Policy/Rules/Modes/Retry/Recovery, Tool Quality, Waiting Inventory & Stateless MCP 2026-07-28" `Quick
            test_wave4_layer2_wire_codecs
      ; Alcotest.test_case "Feature Wave 4 Layer 3: Skills Editor/CRUD, Async Requests, Prompts, Presets & Runtime Params" `Quick
            test_wave4_layer3_wire_codecs
      ; Alcotest.test_case "Feature Wave 4 Layer 4: Runtime Lanes CRUD, Exact Run Detail, Verifiers, Add-ons & Browser Operator" `Quick
            test_wave4_layer4_wire_codecs
      ; Alcotest.test_case "Browser views belong to the requested page and carry measured bytes" `Quick
            test_browser_view_receipts
      ; Alcotest.test_case "Browser actions require positive receipts" `Quick
            test_browser_operation_receipts
      ; Alcotest.test_case "Study answers and citations belong to the live installation" `Quick
            test_study_observation
      ; Alcotest.test_case "Read the published quiz and its review" `Quick
            Test_wire_study.read_observation
      ; Alcotest.test_case "Study pages keep the same question, revision and byte range" `Quick
            Test_wire_study.page_protocol
      ; Alcotest.test_case "Study pages return the published round and the entire review" `Quick
            Test_wire_study.read_pages
      ; Alcotest.test_case "Study waits follow one grade across inline and paged reads" `Quick
            Test_wire_study.grading_waits
      ] )
  ]
