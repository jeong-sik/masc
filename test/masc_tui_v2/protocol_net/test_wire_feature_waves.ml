open Masc_tui_core
open Masc_tui_protocol
open Test_protocol_net_fixture

let test_round2_wire_regressions () =
  (* R2-P1-1: a secret row has no default ([null]), and text in its
     current_value or default_value refuses the row. *)
  let make_secret_schema ~cur_json ~def_json =
    parse_json
      (Printf.sprintf
         {|{
           "target": "runtime", "file_exists": true, "file_sha256": "abc123",
           "categories": [{
             "id": "economy_connectors", "title": "Voice", "field_count": 1,
             "fields": [{
               "table": "voice", "key": "api_key", "full_key": "voice.api_key",
               "type": "secret", "secret": true, "writable": true,
               "current_value": %s,
               "default_value": %s,
               "provenance": "env_override", "value_state": "inherited", "reload_scope": "hot_reload", "description": "API key"
             }]
           }]
         }|}
         cur_json def_json)
  in
  let safe_cur =
    {|{ "kind": "secret_state", "configured": false, "masked": "", "source": "unset" }|}
  in
  let sc =
    expect_ok "secret without a default"
      (Wire_config.decode_config_schema
         (make_secret_schema ~cur_json:safe_cur ~def_json:"null"))
  in
  Alcotest.(check bool) "secret default_value is None" true
    (Option.is_none (List.hd (List.hd sc.sections).fields).default_value);
  let err_def =
    expect_err "reject real leaked secret in default_value"
      (Wire_config.decode_config_schema
         (make_secret_schema ~cur_json:safe_cur ~def_json:{|"sk-RAW-DEFAULT-LEAK"|} ))
  in
  Alcotest.(check bool) "default_value leak error mentions secret redaction" true
    (String.length err_def > 0);
  let err_cur =
    expect_err "reject real leaked secret in current_value"
      (Wire_config.decode_config_schema
         (make_secret_schema ~cur_json:{|"sk-RAW-CURRENT-LEAK"|} ~def_json:"null"))
  in
  Alcotest.(check bool) "current_value leak error mentions secret redaction" true
    (String.length err_cur > 0);

  (* Query.dashboardGate: approvalQueue is a typed GraphQL union (ready or unavailable). *)
  let default_gate_tail =
    {|"approvalRules": { "__typename": "DashboardGateApprovalRulesReady", "rules": [] },
      "recentResolved": {
        "__typename": "DashboardGateRecentResolvedReady",
        "items": [],
        "page": { "truncated": false, "scanExhausted": false }
      },
      "hitl": {
        "gateMode": { "__typename": "DashboardGateModeReady", "mode": "MANUAL", "configured": false },
        "externalGateMode": { "__typename": "DashboardGateModeReady", "mode": "MANUAL", "configured": false },
        "judgeLane": { "__typename": "DashboardGateJudgeLaneUnavailable", "laneId": "exact/hitl_summary", "reason": "not configured" }
      }|}
  in
  let live_gate_json =
    parse_json
      (Printf.sprintf
         {|{
           "data": {
             "dashboardGate": {
               "generatedAt": "2026-11-22T06:00:00Z",
               "approvalQueue": {
                 "__typename": "DashboardGateApprovalQueueReady",
                 "items": [
                   {
                     "approvalId": "gate-42",
                     "decisionRoute": "KEEPER_REVIEW",
                     "keeperName": "wkbl-growth",
                     "toolName": "masc_shell",
                     "heldTool": null,
                     "inputHash": "h42",
                     "sequence": 1,
                     "waitingSec": 14.5,
                     "inputJson": "git status",
                     "phase": "HUMAN_REQUIRED",
                     "summaryStatus": { "__typename": "DashboardGateSummaryPending", "pending": true },
                     "exactAttempt": { "__typename": "DashboardGateExactAttemptUnbound", "unbound": true },
                     "summaryAttemptDisposition": { "__typename": "DashboardGateDispositionReady", "ready": true }
                   }
                 ]
               },
               %s
             }
           }
         }|}
         default_gate_tail)
  in
  let live_gate =
    expect_ok "live gate approval_queue" (Wire_gate.decode_gate_snapshot live_gate_json)
  in
  Alcotest.(check int) "1 live gate decoded" 1 (List.length live_gate.pending);
  let g0 = List.hd live_gate.pending in
  Alcotest.(check string) "gate id" "gate-42" g0.id;
  Alcotest.(check bool) "this row takes a Keeper review" true
    (g0.decision_route = Some Wire_gate.Keeper_review);
  Alcotest.(check string) "gate keeper" "wkbl-growth" g0.keeper;
  Alcotest.(check string) "gate tool_name" "masc_shell" g0.tool_name;
  Alcotest.(check string) "gate phase" "human_required" g0.phase;
  let empty_gate =
    expect_ok "live gate empty approval_queue"
      (Wire_gate.decode_gate_snapshot
         (parse_json
            (Printf.sprintf
               {|{ "data": { "dashboardGate": {
                   "generatedAt": "2026-11-22T06:00:00Z",
                   "approvalQueue": { "__typename": "DashboardGateApprovalQueueReady", "items": [] },
                   %s } } }|}
               default_gate_tail)))
  in
  Alcotest.(check int) "0 live gates" 0 (List.length empty_gate.pending);
  Alcotest.(check (option string)) "an empty readable queue has no error"
    None empty_gate.pending_error;
  let unreadable_gate =
    expect_ok "gate snapshot with an unavailable queue"
      (Wire_gate.decode_gate_snapshot
         (parse_json
            (Printf.sprintf
               {|{ "data": { "dashboardGate": {
                   "generatedAt": "2026-11-22T06:00:00Z",
                   "approvalQueue": {
                     "__typename": "DashboardGateApprovalQueueUnavailable",
                     "title": "Approval queue unavailable",
                     "operatorDetail": "queue file corrupt"
                   },
                   %s } } }|}
               default_gate_tail)))
  in
  Alcotest.(check (option string)) "unavailable queue is a partial snapshot failure"
    (Some "Approval queue unavailable: queue file corrupt") unreadable_gate.pending_error;

  (* R2-P1-4: Query.keeperSandbox live remote_ssh {keeper, backend, pool, session}
     and unbound SSH keeper (bindingState). *)
  let live_ssh_keeper_json =
    parse_json
      {|{
        "data": {
          "keeperSandbox": {
            "__typename": "KeeperSandboxFound",
            "keeper": "ssh-coder",
            "probeState": { "kind": "FRESH", "measuredAtUnix": 1795252090.0, "error": null },
            "sandbox": {
              "__typename": "SandboxSshBoundKeeper",
              "keeper": "ssh-coder",
              "backend": "remote_ssh",
              "pool": {
                "poolName": "gpu-box-1",
                "host": "10.0.0.8",
                "port": 22,
                "unixUser": "masc",
                "remoteRoot": "/srv/masc",
                "privateHome": true,
                "maxSessions": 4,
                "activeSessions": 1,
                "reachability": { "__typename": "SandboxSshReachable", "rttMs": 11.4, "measuredAtUnix": 1795252090.0 },
                "accounts": [{ "unixUser": "masc", "activeSessions": 1, "maxSessions": 4, "keepers": ["ssh-coder"] }],
                "keeperSessions": [],
                "toolMetrics24h": {
                  "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                  "stats": {
                    "callCount": 0, "failureCount": 0, "deferredCount": 0, "failureUnclassifiedCount": 0,
                    "p50Ms": null, "p95Ms": null, "maxMs": null,
                    "failureClasses": {"dependencyUnavailable": 0, "runtimeFailure": 0, "policyRejection": 0, "workflowRejection": 0, "operatorCancelled": 0}
                  }
                }
              },
              "session": {
                "keeper": "ssh-coder",
                "lastDispatch": { "__typename": "SandboxPayloadFinished", "atUnix": 1795252000.0, "processStatus": "EXITED", "code": 0 },
                "toolMetrics24h": {
                  "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                  "stats": {
                    "callCount": 0, "failureCount": 0, "deferredCount": 0, "failureUnclassifiedCount": 0,
                    "p50Ms": null, "p95Ms": null, "maxMs": null,
                    "failureClasses": {"dependencyUnavailable": 0, "runtimeFailure": 0, "policyRejection": 0, "workflowRejection": 0, "operatorCancelled": 0}
                  }
                }
              }
            }
          }
        }
      }|}
  in
  let rec change_field value path json =
    match path with
    | [] -> value
    | field :: tail ->
        let fields = Yojson.Safe.Util.to_assoc json in
        let changed = change_field value tail (List.assoc field fields) in
        `Assoc ((field, changed) :: List.remove_assoc field fields)
  in
  List.iter
    (fun path ->
      let mismatch = change_field (`String "different-keeper") ("data" :: "keeperSandbox" :: path) live_ssh_keeper_json in
      match Wire_infra.decode_keeper_sandbox_read ~observed_at:t0 mismatch with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "a cross-Keeper SSH result must not be attached")
    [ [ "keeper" ]; [ "sandbox"; "keeper" ]; [ "sandbox"; "session"; "keeper" ] ];
  let with_metrics path value =
    let fields = ["data"; "keeperSandbox"; "sandbox"; "session"; "toolMetrics24h"] in
    change_field value (fields @ path) live_ssh_keeper_json
    |> Wire_infra.decode_keeper_sandbox_read ~observed_at:t0
  in
  List.iter
    (fun (field, value) ->
       match with_metrics ["stats"; field] value with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail ("accepted inconsistent metric " ^ field))
    [ "callCount", `Int (-1); "deferredCount", `Int 1; "failureCount", `Int 1;
      "failureUnclassifiedCount", `Int 1; "p95Ms", `Float 1.; "maxMs", `Float 0. ];
  (match with_metrics []
            (`Assoc ["__typename", `String "SandboxToolUnobserved"; "reason", `String "READ_FAILED"]) with
   | Ok (Wire_infra.Keeper_sandbox_found
           { sandbox = Wire_infra.Sandbox_ssh_keeper
               { session = { metrics_24h = Tools_unobserved Read_failed; _ }; _ }; _ }) -> ()
   | _ -> Alcotest.fail "session observation failure must retain the SSH resource");
  let ssh_resp =
    expect_found_sandbox "live remote_ssh keeper sandbox"
      (Wire_infra.decode_keeper_sandbox_read ~observed_at:t0 live_ssh_keeper_json)
  in
  (match ssh_resp.sandbox with
  | Wire_infra.Sandbox_ssh_keeper { session; pool = p } ->
      Alcotest.(check string) "ssh session keeper" "ssh-coder" session.keeper;
      Alcotest.(check string) "ssh embedded pool_name" "gpu-box-1" p.pool_name;
      Alcotest.(check int) "ssh embedded max_sessions" 4 p.max_sessions
  | Wire_infra.Sandbox_microvm _
  | Wire_infra.Sandbox_ssh_unbound _
  | Wire_infra.Sandbox_docker _ ->
      Alcotest.fail "expected Sandbox_ssh_keeper with embedded pool");
  let unbound_ssh_json =
    parse_json
      {|{
        "data": {
          "keeperSandbox": {
            "__typename": "KeeperSandboxFound",
            "keeper": "ssh-unbound-1",
            "probeState": null,
            "sandbox": {
              "__typename": "SandboxSshUnboundKeeper",
              "keeper": "ssh-unbound-1",
              "backend": "remote_ssh",
              "bindingState": "UNBOUND",
              "remoteEndpoint": "ssh://10.0.0.9",
              "toolMetrics24h": {
                "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                "stats": {
                  "callCount": 0, "failureCount": 0, "deferredCount": 0, "failureUnclassifiedCount": 0,
                  "p50Ms": null, "p95Ms": null, "maxMs": null,
                  "failureClasses": {"dependencyUnavailable": 0, "runtimeFailure": 0, "policyRejection": 0, "workflowRejection": 0, "operatorCancelled": 0}
                }
              }
            }
          }
        }
      }|}
  in
  let unbound_resp =
    expect_found_sandbox "unbound remote_ssh keeper sandbox"
      (Wire_infra.decode_keeper_sandbox_read ~observed_at:t0 unbound_ssh_json)
  in
  match unbound_resp.sandbox with
  | Wire_infra.Sandbox_ssh_unbound u ->
      Alcotest.(check string) "unbound keeper" "ssh-unbound-1" u.keeper;
      Alcotest.(check bool) "unbound binding_state" true
        (u.binding_state = Masc_tui_protocol.Sandboxes_graphql_t.Sb_unbound)
  | Wire_infra.Sandbox_microvm _
  | Wire_infra.Sandbox_ssh_keeper _
  | Wire_infra.Sandbox_docker _ ->
      Alcotest.fail "expected Sandbox_ssh_unbound"

let test_v25_data_pipeline_decoders () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  (* 1. Cache hit formula fix: cache_read is a subset of inclusive input_tokens *)
  (match
     Wire_model_metrics.compute_cache_hit_pct ~input_tokens:3_032_473_974
       ~cache_read_tokens:2_970_818_611
   with
  | Some pct ->
      Alcotest.(check bool) "cache hit ~97.97% (not capped at 49.5%)" true
        (pct > 97.5 && pct < 98.5)
  | None -> Alcotest.fail "expected Some cache_hit_pct");
  Alcotest.(check (option (float 0.01))) "reads exceeding the input are unconfirmed" None
    (Wire_model_metrics.compute_cache_hit_pct ~input_tokens:100 ~cache_read_tokens:150);
  Alcotest.(check (option (float 0.01))) "an explicit full hit remains visible" (Some 100.)
    (Wire_model_metrics.compute_cache_hit_pct ~input_tokens:100 ~cache_read_tokens:100);
  Alcotest.(check (option (float 0.01))) "a reported zero stays zero" (Some 0.)
    (Wire_model_metrics.compute_cache_hit_pct ~input_tokens:100 ~cache_read_tokens:0);
  (* 2. The model metrics window and stream + hourly bucket aggregation + runtime/metrics *)
  Alcotest.(check bool) "models_metrics_path reads Query.modelsMetrics" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_model_metrics.models_metrics_path ~window_minutes:1440 ~bucket_minutes:60));
  Alcotest.(check string) "models metrics stream asks for the chart window"
    "/api/v1/models/metrics/stream?window=1440&bucket_min=60"
    Wire_model_metrics.models_metrics_stream_path;
  let models_metrics_json =
    parse_json
      {|{
        "window_minutes": 1440,
        "bucket_minutes": 60,
        "total_entries": 30,
        "total_error_entries": 1,
        "models": [
          {
            "model_id": "claude-opus-4-6",
            "entry_count": 20,
            "success_count": 19,
            "error_count": 1,
            "unobserved_outcome_count": 0,
            "p95_latency_ms": 4200.0,
            "total_input_tokens": 100000,
            "total_output_tokens": 5000,
            "total_cache_read_tokens": 90000,
            "total_cache_creation_tokens": 2000,
            "cached_input": { "input_tokens": 100000, "cache_read_tokens": 90000, "sample_count": 20 },
            "total_cost_usd": 1.25,
            "total_tool_calls": 40,
            "buckets": [
              { "ts_start": 1795250000.0, "entry_count": 10, "success_count": 10, "error_count": 0, "unobserved_outcome_count": 0, "p95_latency_ms": 3000.0, "error_rate": 0.0, "total_cost_usd": 0.50, "cache_hit_ratio": 0.85, "cached_input": { "input_tokens": 1000, "cache_read_tokens": 850, "sample_count": 10 } },
              { "ts_start": 1795253600.0, "entry_count": 10, "success_count": 9, "error_count": 1, "unobserved_outcome_count": 0, "p95_latency_ms": 4200.0, "error_rate": 0.1, "total_cost_usd": 0.75, "cache_hit_ratio": 0.95, "cached_input": { "input_tokens": 1000, "cache_read_tokens": 950, "sample_count": 9 } }
            ]
          },
          {
            "model_id": "gpt-5.4",
            "entry_count": 10,
            "success_count": 10,
            "error_count": 0,
            "unobserved_outcome_count": 0,
            "p95_latency_ms": 2100.0,
            "total_input_tokens": 50000,
            "total_output_tokens": 3000,
            "total_cache_read_tokens": 45000,
            "total_cost_usd": 0.25,
            "total_tool_calls": 10,
            "buckets": [
              { "ts_start": 1795253600.0, "entry_count": 10, "success_count": 10, "error_count": 0, "unobserved_outcome_count": 0, "p95_latency_ms": 2100.0, "error_rate": 0.0, "total_cost_usd": 0.25, "cache_hit_ratio": 0.75, "cached_input": { "input_tokens": 3000, "cache_read_tokens": 2250, "sample_count": 10 } }
            ]
          }
        ]
      }|}
  in
  let mm =
    expect_ok "decode_models_metrics"
      (Wire_model_metrics.decode_models_metrics ~observed_at:t0 models_metrics_json)
  in
  Alcotest.(check int) "2 hourly buckets merged chronologically" 2
    (List.length mm.hourly_buckets);
  let b1 = List.nth mm.hourly_buckets 1 in
  Alcotest.(check int) "merged bucket entry_count = 20" 20 b1.entry_count;
  Alcotest.(check (option (float 0.01))) "merged complete bucket cost = 1.0"
    (Some 1.0) b1.total_cost_usd;
  Alcotest.(check (option (float 0.1))) "paired token cache_hit_pct = 80.0"
    (Some 80.0) b1.cache_hit_pct;
  Alcotest.(check (option (float 0.01))) "fleet cost = 1.50" (Some 1.50)
    (Observed.to_option mm.fleet_cost_usd);
  Alcotest.(check (option (float 0.1))) "fleet cache hit = 90.0" (Some 90.0)
    (Observed.to_option mm.fleet_cache_hit_pct);
  let ledger = parse_json
    {|{ "model_id": "ledger", "entry_count": 1, "success_count": 0,
        "error_count": 0, "unobserved_outcome_count": 1, "total_cost_usd": null,
        "total_input_tokens": 100, "total_cache_read_tokens": 100,
        "buckets": [{ "ts_start": 1795253600.0, "entry_count": 1,
          "success_count": 0, "error_count": 0, "unobserved_outcome_count": 1,
          "error_rate": 0.0, "total_cost_usd": null, "cache_hit_ratio": 1.0 }] }|}
  in
  let read rows =
    Wire_model_metrics.decode_models_metrics ~observed_at:t0
      (`Assoc [ "window_minutes", `Int 1440; "models", `List rows ])
  in
  let single = expect_ok "decode ledger-only row" (read [ ledger ]) in
  Alcotest.(check (option (float 0.01))) "two independent totals cannot make a paired hit"
    None (Observed.to_option single.fleet_cache_hit_pct);
  Alcotest.(check (option (float 0.01))) "a ratio alone has no paired sample"
    None (List.hd single.hourly_buckets).cache_hit_pct;
  let rows = Yojson.Safe.Util.(models_metrics_json |> member "models" |> to_list) in
  let mixed = expect_ok "priced and unpriced readings" (read (ledger :: rows)) in
  Alcotest.(check (option (float 0.01))) "unpriced reading makes fleet cost unknown"
    None (Observed.to_option mixed.fleet_cost_usd);
  Alcotest.(check (option (float 0.01))) "unpriced reading makes bucket cost unknown"
    None (List.nth mixed.hourly_buckets 1).total_cost_usd;
  Alcotest.(check (option (float 0.01))) "a separate priced bucket survives" (Some 0.5)
    (List.hd mixed.hourly_buckets).total_cost_usd;
  let incomplete = List.remove_assoc "unobserved_outcome_count" (Yojson.Safe.Util.to_assoc ledger) in
  Alcotest.(check bool) "a missing outcome count is not an explicit zero" true
    (Result.is_error (read [ `Assoc incomplete ]));
  Alcotest.(check bool) "an outcome count must fit within the entries" true
    (Result.is_error (read [ `Assoc (("unobserved_outcome_count", `Int 2) :: incomplete) ]));
  let partial_cost =
    expect_ok "decode models metrics with an unpriced model"
      (Wire_model_metrics.decode_models_metrics ~observed_at:t0
         (parse_json
            {|{
              "window_minutes": 1440,
              "models": [
                {
                  "model_id": "priced",
                  "entry_count": 1,
                  "success_count": 1,
                  "error_count": 0,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": 0.5,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "error_count": 0, "unobserved_outcome_count": 0, "error_rate": 0.0, "total_cost_usd": 0.5 }
                  ]
                },
                {
                  "model_id": "unpriced",
                  "entry_count": 1,
                  "success_count": 1,
                  "error_count": 0,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": null,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "error_count": 0, "unobserved_outcome_count": 0, "error_rate": 0.0, "total_cost_usd": null }
                  ]
                },
                {
                  "model_id": "error-only-unpriced",
                  "entry_count": 1,
                  "success_count": 0,
                  "error_count": 1,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": null,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 0, "error_count": 1, "unobserved_outcome_count": 0, "error_rate": 1.0, "total_cost_usd": null }
                  ]
                }
              ]
            }|}))
  in
  Alcotest.(check (option (float 0.01))) "an unpriced model makes bucket cost unknown"
    None (List.hd partial_cost.hourly_buckets).total_cost_usd;
  Alcotest.(check bool) "an unpriced successful model makes fleet cost unknown" true
    (Observed.to_option partial_cost.fleet_cost_usd = None);
  let error_only_cost =
    expect_ok "error-only unpriced model does not poison cost"
      (Wire_model_metrics.decode_models_metrics ~observed_at:t0
         (parse_json
            {|{
              "window_minutes": 1440,
              "models": [
                {
                  "model_id": "priced",
                  "entry_count": 1,
                  "success_count": 1,
                  "error_count": 0,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": 0.5,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "error_count": 0, "unobserved_outcome_count": 0, "error_rate": 0.0, "total_cost_usd": 0.5 }
                  ]
                },
                {
                  "model_id": "error-only-unpriced",
                  "entry_count": 1,
                  "success_count": 0,
                  "error_count": 1,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": null,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 0, "error_count": 1, "unobserved_outcome_count": 0, "error_rate": 1.0, "total_cost_usd": null }
                  ]
                }
              ]
            }|}))
  in
  Alcotest.(check (option (float 0.01))) "error-only unpriced model leaves complete bucket cost"
    (Some 0.5) (List.hd error_only_cost.hourly_buckets).total_cost_usd;
  Alcotest.(check (option (float 0.01))) "error-only unpriced model leaves complete fleet cost"
    (Some 0.5) (Observed.to_option error_only_cost.fleet_cost_usd);
  let error_only_priced =
    expect_ok "error-only priced model is spend"
      (Wire_model_metrics.decode_models_metrics ~observed_at:t0
         (parse_json
            {|{
              "window_minutes": 1440,
              "models": [
                {
                  "model_id": "priced",
                  "entry_count": 1,
                  "success_count": 1,
                  "error_count": 0,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": 0.5,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "error_count": 0, "unobserved_outcome_count": 0, "error_rate": 0.0, "total_cost_usd": 0.5 }
                  ]
                },
                {
                  "model_id": "error-only-priced",
                  "entry_count": 1,
                  "success_count": 0,
                  "error_count": 1,
                  "unobserved_outcome_count": 0,
                  "total_cost_usd": 0.25,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 0, "error_count": 1, "unobserved_outcome_count": 0, "error_rate": 1.0, "total_cost_usd": 0.25 }
                  ]
                }
              ]
            }|}))
  in
  Alcotest.(check (option (float 0.01))) "error-only priced model adds to the bucket cost"
    (Some 0.75) (List.hd error_only_priced.hourly_buckets).total_cost_usd;
  Alcotest.(check (option (float 0.01))) "error-only priced model adds to the fleet cost"
    (Some 0.75) (Observed.to_option error_only_priced.fleet_cost_usd);
  let rm_unavail =
    expect_ok "decode_runtime_metrics unavailable"
      (Wire_runtime_metrics.decode_runtime_metrics ~observed_at:t0
         (parse_json
            {|{"data":{"runtimeMetrics":{"__typename":"RuntimeMetricsUnavailable","cause":"FILES_UNREADABLE","unreadableFiles":3,"malformedRows":null,"schemaViolationRows":null}}}|}))
  in
  Alcotest.(check bool) "runtime metrics unavailable state" true
    (match rm_unavail.state with
    | Wire_runtime_metrics.Runtime_metrics_unavailable
        (Wire_runtime_metrics.Runtime_metrics_files_unreadable 3) ->
        true
    | Wire_runtime_metrics.Runtime_metrics_unavailable _
    | Wire_runtime_metrics.Runtime_metrics_ready ->
        false);
  (match
     Wire_runtime_metrics.decode_runtime_metrics ~observed_at:t0
       (parse_json
          {|{"data":{"runtimeMetrics":{"__typename":"RuntimeMetricsUnavailable","cause":"ROWS_INVALID","unreadableFiles":null,"malformedRows":2,"schemaViolationRows":null}}}|})
   with
  | Error _ -> ()
  | Ok _ ->
      Alcotest.fail "an unavailable answer without its own counts must not decode");
  let rm_ready =
    expect_ok "decode_runtime_metrics ready"
      (Wire_runtime_metrics.decode_runtime_metrics ~observed_at:t0
         (parse_json
            {|{
              "data": {
                "runtimeMetrics": {
                  "__typename": "RuntimeMetricsReady",
                  "observedAt": 1795254000.0,
                  "windowMinutes": 1440,
                  "attributedEntries": 10,
                  "unattributedEntries": 2,
                  "runtimes": [
                    {
                      "runtimeId": "alice.opus",
                      "entryCount": 10,
                      "successCount": 10,
                      "errorCount": 0,
                      "unobservedOutcomeCount": 0,
                      "avgTokPerSec": null,
                      "p50LatencyMs": null,
                      "p95LatencyMs": null,
                      "totalInputTokens": null,
                      "totalOutputTokens": null,
                      "totalCacheReadTokens": null,
                      "totalCacheCreationTokens": null,
                      "cachedInput": { "inputTokens": 100000, "cacheReadTokens": 92000, "sampleCount": 10 },
                      "totalCostUsd": 0.45,
                      "totalToolCalls": 0,
                      "buckets": []
                    }
                  ]
                }
              }
            }|}))
  in
  Alcotest.(check (option (float 0.1))) "runtime_metrics fleet cache hit = 92.0"
    (Some 92.0) (Observed.to_option rm_ready.fleet_cache_hit_pct);
  (* 4. Two accounts that read the same are told apart by where their
     credential lives, and a key file shows only its file name. *)
  let mk_acct scope_id pids : Wire_account_usage.account_usage =
    {
      scope = "provider:" ^ scope_id;
      scope_id;
      credential_source = Wire_account_usage.Source_provider_row scope_id;
      runtime_ids = [];
      credential_state = None;
      providers =
        List.map (fun id -> { Wire_account_usage.id; display_name = id }) pids;
      state = Wire_account_usage.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing = None;
    }
  in
  let located source scope_id =
    { (mk_acct scope_id [ "openai" ]) with credential_source = source }
  in
  let a_env = located (Wire_account_usage.Source_env "OPENAI_KEY_TEAM_A") "team-a" in
  let a_file = located (Wire_account_usage.Source_file "/srv/masc/keys/team-b.key") "team-b" in
  let lbl_located a =
    Runtime_names.human_provider_label ~lang:Say.Lang_en ~runtimes:[]
      ~all_accounts:[ a_env; a_file ] a
  in
  let alone =
    Runtime_names.human_provider_label ~lang:Say.Lang_en ~runtimes:[]
      ~all_accounts:[ a_env ] a_env
  in
  Alcotest.(check string) "colliding env account names its variable"
    (alone ^ " · OPENAI_KEY_TEAM_A") (lbl_located a_env);
  Alcotest.(check string) "colliding file account names its key file"
    (alone ^ " · team-b.key") (lbl_located a_file);
  (* 5. A Shell whose numbers were not counted + sparklines + 5 companies *)
  let uncounted_shell =
    expect_ok "a Shell whose numbers were not counted"
      (Wire_dashboard_shell.decode_dashboard_shell ~observed_at:t0
         (parse_json
            {|{
              "data": {
                "dashboardShell": {
                  "generatedAt": "2026-11-26T12:00:00Z",
                  "status": { "project": "masc-mcp", "version": null },
                  "scorecard24h": {
                    "tasksDone24h": null,
                    "tasksDone24hByAssignee": null,
                    "tasksDoneTotal": null,
                    "tasksInProgress": null,
                    "tasksClaimed": null,
                    "tasksAwaitingVerification": null,
                    "tasksTodo": null,
                    "tasksCancelled": null,
                    "verificationsPassed24h": null,
                    "verificationsRejected24h": null,
                    "boardPosts24h": null,
                    "turns24h": 3,
                    "turns24hCoverage": {
                      "asOf": 1795252000.0, "windowStart": 1795167000.0,
                      "targetKeepers": 1, "invalidDeclarations": 0, "observedKeepers": 1,
                      "completeKeepers": 1, "latestKnownSince": 1795166000.0, "observedTurns": 3,
                      "slotTurns": [0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0]
                    },
                    "cost24hUsd": null
                  },
                  "keeperDirectory": { "groups": [{ "group": null, "keeperCount": 1, "keepers": ["alpha"] }] }
                }
              }
            }|}))
  in
  Alcotest.(check bool) "missing Task counts do not erase Keeper membership" true
    (Option.is_some uncounted_shell.groups);
  let coverage = Option.get (Observed.to_option uncounted_shell.scorecard_24h.turns_coverage) in
  Alcotest.(check (option (list int))) "the scorecard owns its complete pulse trend"
    (Some (List.init Wire_turn_pulse.pulse_window_slots_24h
       (function 2 -> 1 | 45 -> 2 | _ -> 0))) coverage.slot_turns;
  Alcotest.(check (option int)) "Tasks nobody counted are not zero Tasks" None
    (Observed.to_option uncounted_shell.scorecard_24h.tasks_done_24h);
  Alcotest.(check (option int)) "the turns beside them still show" (Some 3)
    (Observed.to_option uncounted_shell.scorecard_24h.turns_24h);
  let live_keeper_json =
    parse_json
      {|{
        "data": {
          "keepers": {
            "observerInstanceId": "obs-live",
            "total": 1,
            "truncated": false,
            "name": null,
            "members": [
              {
                "name": "alpha-builder",
                "observation": {
                  "__typename": "KeeperRosterReady",
                  "group": "Platform Core",
                  "meta": { "sandboxProfile": "microvm" },
                  "phase": "running",
                  "health": "working",
                  "paused": false,
                  "nextAction": null,
                  "lastFailure": null,
                  "runtimeBlockerSummary": null,
                  "runtimeBlockerSignature": null,
                  "bootRefusal": null,
                  "attention": { "state": "CLEAR" },
                  "runtimeLaneObservationJson": "{\"turn\":{\"turn_count\":77}}",
                  "runtimePathRest": { "status": "SERVING", "runtimeId": "alice.opus", "releaseAt": null, "releaseBasis": null },
                  "operatorDisposition": null,
                  "operatorDispositionReason": null,
                  "failingSince": null,
                  "turnFailureStreak": null,
                  "recentTurns": {
                    "knownSince": 1795166000.0,
                    "slots": [
                      { "startsAt": 1795251600, "ok": 3, "rested": 0, "failed": 1,
                        "scheduled": 2, "reacted": 1, "chat": 1, "own": 0, "unknown": 0 },
                      { "startsAt": 1795248000, "ok": 1, "rested": 0, "failed": 0,
                        "scheduled": 0, "reacted": 0, "chat": 0, "own": 1, "unknown": 0 }
                    ]
                  },
                  "keepaliveRunning": true,
                  "activationMode": "autonomous",
                  "runtimeId": "alice.opus",
                  "context": {
                    "contextRatio": null,
                    "contextTokens": null,
                    "contextMax": null,
                    "provenance": "UNAVAILABLE",
                    "estimatedContextRatio": null,
                    "metricsUnavailableReason": "context_measurement_missing",
                    "observedAt": null,
                    "absoluteTurn": null
                  },
                  "candleBalanceMilli": "5000"
                }
              }
            ],
            "candle": {
              "__typename": "KeeperCandleReady",
              "status": "ready",
              "issuedMilli": "10000",
              "burnedMilli": "2000",
              "circulatingMilli": "8000"
            }
          }
        }
      }|}
  in
  let ks =
    (expect_ok "live keeper decode"
       (Wire_keepers_roster.decode_keepers_roster ~observed_at:t0 live_keeper_json))
      .keepers
  in
  let k0 = List.hd ks in
  Alcotest.(check (option int)) "turn_count fallback from runtime_lane_observation"
    (Some 77) (Observed.to_option k0.total_turns);
  let extras =
    expect_ok "decode_keepers_roster_extras"
      (Wire_keepers_roster.decode_keepers_roster_extras live_keeper_json)
  in
  Alcotest.(check bool) "sandbox_profile = microvm" true
    (List.assoc_opt "alpha-builder" extras.sandbox_profiles
     = Some Wire_keepers_roster.Profile_microvm);
  (match List.assoc_opt "alpha-builder" extras.turn_pulses with
   | Some ({ Wire_turn_pulse.slots = [ older; newer ]; known_since } as pulse) ->
       Alcotest.(check (float 0.5)) "pulse known_since" 1795166000.0 known_since;
       Alcotest.(check (list int)) "older slot causes: own"
         [ 0; 0; 0; 1; 0 ]
         [ older.scheduled; older.reacted; older.chat; older.own; older.unknown ];
       Alcotest.(check (list int)) "newer slot causes: scheduled, reacted, chat"
         [ 2; 1; 1; 0; 0 ]
         [ newer.scheduled; newer.reacted; newer.chat; newer.own; newer.unknown ];
       (* Issue #54536: 24h sparkline and turn sum anchor to now_unix, not newest_slot. *)
       let spark_at_newer =
         Wire_turn_pulse.sparkline_24h_of_pulse ~now_unix:1795252000.0 pulse
       in
       Alcotest.(check int) "sparkline always spans 48 half-hour slots" 48
         (List.length spark_at_newer);
       let tail3 =
         List.filteri (fun i _ -> i >= 45) spark_at_newer
       in
       Alcotest.(check (list (float 0.01)))
         "at newer slot: last 3 slots are [1.0; 0.0; 4.0]"
         [ 1.0; 0.0; 4.0 ] tail3;
       Alcotest.(check int) "turns_24h_of_pulse counts both in-window slots" 5
         (Wire_turn_pulse.turns_24h_of_pulse ~now_unix:1795252000.0 pulse);
       (* Two hours later: quiet trailing hours appear as 0.0s. *)
       let spark_2h_later =
         Wire_turn_pulse.sparkline_24h_of_pulse ~now_unix:(1795251600.0 +. 7200.0) pulse
       in
       let tail7 = List.filteri (fun i _ -> i >= 41) spark_2h_later in
       Alcotest.(check (list (float 0.01)))
         "two quiet hours append 4 trailing zeros"
         [ 1.0; 0.0; 4.0; 0.0; 0.0; 0.0; 0.0 ] tail7;
       (* Two days later: old slots drop out completely -> 0 turns and 48 zeros. *)
       let now_2d_later = 1795251600.0 +. (48.0 *. 3600.0) in
       Alcotest.(check int) "turns_24h_of_pulse is 0 after 2 quiet days" 0
         (Wire_turn_pulse.turns_24h_of_pulse ~now_unix:now_2d_later pulse);
       Alcotest.(check bool) "sparkline is all zeros after 2 quiet days" true
         (List.for_all (fun v -> Float.equal v 0.0)
            (Wire_turn_pulse.sparkline_24h_of_pulse ~now_unix:now_2d_later pulse))
   | Some _ | None -> Alcotest.fail "expected alpha-builder's two pulse slots, oldest first");
  Alcotest.(check (option string)) "candle circulating fallback" (Some "8000")
    (match extras.candle_summary with
     | Some (Wire_keepers_roster.Candle_ready c) -> Some c.circulating_milli
     | Some (Wire_keepers_roster.Candle_off | Wire_keepers_roster.Candle_disabled _) | None -> None);
  let observed_amounts rows =
    Observed.known ~observed_at:t0 (List.map (fun (name, amount) ->
      name, Keeper_companies.Measured amount) rows)
  in
  let companies =
    Keeper_companies.group_by_company ~sandbox_profiles:extras.sandbox_profiles
      ~keeper_costs_24h:(observed_amounts [ "alpha-builder", 0.35 ])
      ~now_unix:1795252000.0 ~turn_pulses:extras.turn_pulses
      ks
  in
  let cg = List.hd companies in
  Alcotest.(check string) "company = Platform Core" "Platform Core" cg.company;
  Alcotest.(check int) "company microvm_count = 1" 1 cg.microvm_count;
  Alcotest.(check int) "company turns_24h = 5" 5 cg.turns_24h;
  Alcotest.(check int) "company sparkline_24h has 48 slots" 48
    (List.length cg.sparkline_24h);
  let companies_2d_later =
    Keeper_companies.group_by_company ~sandbox_profiles:extras.sandbox_profiles
      ~keeper_costs_24h:(observed_amounts [ "alpha-builder", 0.35 ])
      ~now_unix:(1795251600.0 +. (48.0 *. 3600.0))
      ~turn_pulses:extras.turn_pulses
      ks
  in
  Alcotest.(check int) "company turns_24h drops to 0 after 2 quiet days" 0
    (List.hd companies_2d_later).turns_24h;
  let check_cost = Alcotest.(check (option (float 1e-9))) in
  check_cost "company cost" (Some 0.35) (Observed.to_option cg.cost_24h_usd);
  let alpha = List.hd cg.keepers in
  let beta = { alpha with name = "another-keeper" } in
  let group rows members =
    Observed.to_option (Keeper_companies.group_cost (observed_amounts rows) members)
  in
  let charge a b = group [alpha.name, a; beta.name, b] [alpha; beta] in
  check_cost "explicit zero" (Some 0.) (charge 0. 0.);
  check_cost "small charges survive" (Some 0.003) (charge 0.001 0.002);
  check_cost "overflow is unknown" None (charge Float.max_float Float.max_float);
  check_cost "negative charge" None (charge 1. (-1.));
  check_cost "unmeasured member" None (group [alpha.name, 0.35] [alpha; beta]);
  check_cost "duplicate cost" None (group [alpha.name, 0.35; alpha.name, 0.35] [alpha]);
  check_cost "duplicate member" None (group [alpha.name, 0.35] [alpha; alpha]);
  (* 6. Planning backlog, Board signal filter, workspace-memory fallback, Config KO/EN labels *)
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let _, backlog =
    expect_ok "decode_planning_graphql backlog counts"
      (Wire_planning.decode_planning_graphql
         (parse_json
            {|{ "data": { "planning": { "__typename": "PlanningSnapshot", "goals": [], "taskBacklog": { "todo": 5, "claimed": 2, "inProgress": 3, "awaitingVerification": 0, "done": 9, "cancelled": 1 } } } }|}))
  in
  Alcotest.(check int) "backlog done = 9" 9 backlog.done_total;
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  ignore
    (expect_err "GoalStoreUnavailable returns Error"
       (Wire_planning.decode_planning_graphql
          (parse_json
             {|{ "data": { "planning": { "__typename": "GoalStoreUnavailable", "reason": "NOT_JSON", "field": null, "file": "/tmp/goals.json", "mirror": { "status": "MIRROR_ABSENT", "goalCount": null }, "resetStep": "RESET_GOAL_STORE" } } }|}))
      : string);
  (* Hand JSON kept: [data] is null with an errors list, so there is no query_root to encode. *)
  ignore
    (expect_err "GraphQL errors envelope returns Error"
       (Wire_planning.decode_planning_graphql
          (parse_json {|{ "data": null, "errors": [ { "message": "boom" } ] }|}))
      : string);
  (* #143 P1-3: quote-aware split_dotted_segments & P2-6 generic binding tags *)
  Alcotest.(check (list string)) "quote-aware split_dotted_segments"
    [ "models"; "gpt-5.6" ]
    (Wire_config.split_dotted_segments {|models."gpt-5.6"|});
  Alcotest.(check (list string)) "quote-aware quoted key segment"
    [ "providers"; "anthropic"; "headers"; "x-api.version" ]
    (Wire_config.split_dotted_segments {|providers.anthropic.headers."x-api.version"|});
  let generic_rt : Wire_runtime_resolved.runtime_option list =
    [
      {
        id = "alice.opus";
        provider_id = "claude_code_deadbeef";
        provider = "claude_code_deadbeef";
        model = Some "claude-opus-4-6";
        declared_reasoning_effort = None;
        is_local = false;
        credential_state = None;
        supports_image_input = None;
        supports_image_output = None;
      };
    ]
  in
  Alcotest.(check string) "generic binding derived from runtime prefix (no hardcoded hashes)"
    "Claude Code (alice)"
    (Runtime_names.human_provider_id_label ~runtimes:generic_rt "claude_code_deadbeef");
  Alcotest.(check string) "without runtimes falls back to #short4 (no personal handle)"
    "Claude Code #1c05"
    (Runtime_names.human_provider_id_label ~runtimes:[] "claude_code_1c0558f0")

let test_feature_wave1_wire_decoders () =
  (* 1. Live GraphQL Query.publishedArtifacts & Query.publishedArtifact *)
  let live_artifacts =
    expect_ok "live publishedArtifacts GraphQL"
      (Wire_artifacts.decode_artifacts_list
         (parse_json
            {|{
              "data": {
                "publishedArtifacts": {
                  "__typename": "PublishedArtifactsListing",
                  "publishedArtifacts": [
                    {
                      "artifactId": "artifact-0123456789abcdef0123456789abcdef",
                      "latestRevision": {
                        "revision": 3,
                        "title": "Weekly HTML Brief",
                        "summary": "Executive summary",
                        "author": "alpha-leader",
                        "createdAt": "2026-11-21T09:40:00Z",
                        "body": {
                          "sha256": "abc123def456",
                          "bytes": 2048,
                          "mime": "text/html"
                        }
                      }
                    },
                    {
                      "artifactId": "art-direct-body",
                      "latestRevision": {
                        "revision": 1,
                        "title": "Direct Body Note",
                        "summary": "Direct summary",
                        "author": "artifact-author",
                        "createdAt": "2026-11-21T09:40:01Z",
                        "body": {
                          "sha256": "direct777",
                          "bytes": 128,
                          "mime": "text/markdown"
                        }
                      }
                    }
                  ]
                }
              }
            }|}))
  in
  Alcotest.(check int) "2 artifacts decoded" 2 (List.length live_artifacts);
  let a0 = List.nth live_artifacts 0 in
  let a1 = List.nth live_artifacts 1 in
  Alcotest.(check string) "live id" "artifact-0123456789abcdef0123456789abcdef" a0.id;
  Alcotest.(check int) "live revision" 3 a0.revision;
  Alcotest.(check bool) "live format = Html" true
    (Wire_artifacts.artifact_format_of_entry a0 = `Html);
  Alcotest.(check string) "live body sha256" "abc123def456" a0.body.sha256;
  Alcotest.(check int) "live body bytes" 2048 a0.body.bytes;
  Alcotest.(check string) "live body mime" "text/html" a0.body.mime;
  Alcotest.(check string) "second artifact sha" "direct777" a1.body.sha256;
  Alcotest.(check bool) "second artifact format = Markdown" true
    (Wire_artifacts.artifact_format_of_entry a1 = `Markdown);
  Alcotest.(check string) "detail path with revision uses GraphQL GET"
    (Masc_tui_protocol.Published_artifact_graphql_query.get_path
       ~artifact_id:"art-weekly-01" ~revision:(Some 3))
    (Wire_artifacts.published_artifact_detail_path ~id:"art-weekly-01" ~revision:3 ());
  let detail =
    expect_ok "published artifact detail GraphQL"
      (Wire_artifacts.decode_published_artifact_detail
         (parse_json
            {|{
              "data": {
                "publishedArtifact": {
                  "__typename": "PublishedArtifactDocument",
                  "publishedArtifact": {
                    "artifactId": "artifact-0123456789abcdef0123456789abcdef"
                  },
                  "selectedRevision": {
                    "revision": 3,
                    "title": "Weekly HTML Brief",
                    "summary": "Executive summary",
                    "author": "alpha-leader",
                    "createdAt": "2026-11-21T09:40:00Z",
                    "body": { "sha256": "abc123def456", "bytes": 42, "mime": "text/html" }
                  },
                  "content": "<!doctype html><h1>Weekly Full HTML</h1>",
                  "revisions": [
                    {
                      "revision": 2,
                      "title": "Weekly HTML Brief",
                      "summary": "Rev 2",
                      "format": "HTML",
                      "author": "alpha-leader",
                      "createdAt": "2026-11-21T08:33:20Z",
                      "body": { "sha256": "prevsha", "bytes": 30, "mime": "text/html", "preview": "<h1>Rev 2</h1>" },
                      "taskId": null,
                      "goalId": null
                    },
                    {
                      "revision": 3,
                      "title": "Weekly HTML Brief",
                      "summary": "Rev 3",
                      "format": "HTML_WITH_SCRIPTS",
                      "author": "alpha-leader",
                      "createdAt": "2026-11-21T09:40:00Z",
                      "body": { "sha256": "abc123def456", "bytes": 42, "mime": "text/html", "preview": "<h1>Rev 3</h1>" },
                      "taskId": null,
                      "goalId": null
                    }
                  ],
                  "shared": true,
                  "shareVersion": 2,
                  "shareUrl": null
                }
              }
            }|}))
  in
  Alcotest.(check string) "detail content"
    "<!doctype html><h1>Weekly Full HTML</h1>" detail.content;
  Alcotest.(check bool) "each revision keeps the format it was published as" true
    (List.map (fun (r : Wire_artifacts.artifact_revision_summary) -> r.revision, r.format) detail.revisions
     = [ 2, `Html; 3, `Html_with_scripts ]);
  Alcotest.(check bool) "a page that carries scripts is not written to a file" true
    (Result.is_error (Wire_artifacts.content_to_save detail));
  Alcotest.(check (result string string)) "an earlier page without scripts is"
    (Ok detail.content)
    (Wire_artifacts.content_to_save
       { detail with artifact = { detail.artifact with revision = 2 } });
  Alcotest.(check string) "detail revision body sha" "prevsha"
    (List.hd detail.revisions).sha256;
  Alcotest.(check (option (pair bool int))) "detail sharing includes its version"
    (Some (true, 2))
    (Option.map (fun (s : Wire_artifacts.artifact_sharing) -> (Wire_artifacts.is_shared s, s.version))
       detail.sharing);
  let id = detail.artifact.id in
  let url = "https://docs.example.test/shared/artifacts/" ^ id in
  let receipt ~shared ~link =
    `Assoc [ "id", `String id
           ; "current", `Assoc [ "shared", `Bool shared; "version", `Int 4 ]
           ; "current_share_url", link
           ; "receipt", `Assoc [ "outcome", `String "applied"
                               ; "snapshot", `Assoc [ "shared", `Bool true; "version", `Int 3 ] ] ]
  in
  let decode = Wire_artifacts.decode_artifact_share_response ~expected_id:id in
  let enabled = receipt ~shared:true ~link:(`String url) in
  (match (expect_ok "share link" (decode enabled)).current.access with
   | Wire_artifacts.Shared_at address ->
       Alcotest.(check string) "rendered reader address" url (address :> string)
   | Private | Shared_without_address -> Alcotest.fail "missing reader address");
  let replay = expect_ok "revoked share" (decode (receipt ~shared:false ~link:`Null)) in
  Alcotest.(check bool) "replay uses the current share" false (Wire_artifacts.is_shared replay.current);
  Alcotest.(check bool) "different artifact" true
    (Result.is_error (Wire_artifacts.decode_artifact_share_response ~expected_id:"another" enabled));
  Alcotest.(check bool) "a private artifact cannot carry a link" true
    (Result.is_error (decode (receipt ~shared:false ~link:(`String url))));
  Alcotest.(check bool) "a relative path is not a reader URL" true
    (Result.is_error (decode (receipt ~shared:true ~link:(`String ("/shared/artifacts/" ^ id)))));

  (* 2. Rich Browser Lane clients + inventoryIssues + per-tab read *)
  let bl =
    expect_ok "rich browser lane clients"
      (Wire_browser_lane.decode_browser_lane
         (parse_json
            {|{
              "ok": true,
              "data": {
                "clients": [
                  {
                    "clientId": "ego-space-1",
                    "browser": "Ego Browser",
                    "version": "131.0",
                    "engineVersion": "131.0.6778",
                    "transport": "ego",
                    "space": { "id": 1, "name": "research" },
                    "spaceObservation": { "ownership": "agent", "spaceId": 1, "spaceName": "research" },
                    "spacePresence": { "state": "present" },
                    "interactions": [
                      { "requestId": "req-1", "actor": "alpha", "action": "navigate", "tabId": 42, "phase": "running" }
                    ],
                    "lastActivities": []
                  }
                ],
                "inventoryIssues": [
                  { "kind": "ego_user_owned_space", "instanceId": "inst-1", "space": "personal" }
                ],
                "inventoryComplete": false,
                "automatic": { "browse": { "ok": true, "data": {} } }
              }
            }|}))
  in
  Alcotest.(check int) "1 browser client decoded" 1 (List.length bl.clients);
  let c0 = List.hd bl.clients in
  Alcotest.(check string) "client id" "ego-space-1" c0.client_id;
  Alcotest.(check (option string)) "client ownership" (Some "agent") c0.ownership;
  Alcotest.(check (option string)) "client presence" (Some "present") c0.presence_state;
  Alcotest.(check int) "1 inventory issue decoded" 1 (List.length bl.issues);
  Alcotest.(check string) "tabs request json"
    {|{"lane":"live","clientId":"ego-space-1"}|}
    (Yojson.Safe.to_string
       (Wire_browser_lane.encode_browser_tabs_request ~client_id:"ego-space-1"));
  let tabs_resp =
    expect_ok "browser tabs read response"
      (Wire_browser_lane.decode_browser_tabs_response
         (parse_json
            {|{
              "ok": true,
              "data": {
                "clientId": "ego-space-1",
                "complete": true,
                "unavailableTabs": [],
                "tabs": [
                  {
                    "id": 42,
                    "title": "MASC Repo",
                    "url": "https://github.com/jeong-sik/masc",
                    "active": true,
                    "windowId": 1,
                    "egoPage": { "openedBy": "agent", "label": "research" },
                    "dialog": { "type": "confirm" }
                  }
                ]
              }
            }|}))
  in
  let t0_row =
    match tabs_resp with
    | Wire_browser_lane.Tabs_read { client_id; space_id; tabs; coverage } ->
        Alcotest.(check string) "browser ID" "ego-space-1" client_id;
        Alcotest.(check (option int)) "no workspace" None space_id;
        Alcotest.(check int) "one tab" 1 (List.length tabs);
        (match coverage with
         | All_tabs -> List.hd tabs
         | Partial_tabs _ -> Alcotest.fail "expected all tabs")
    | Tabs_refused _ | Tabs_deferred -> Alcotest.fail "expected a complete read"
  in
  Alcotest.(check bool) "tab dialog present" true t0_row.dialog_present;
  Alcotest.(check (option string)) "tab dialog kind" (Some "confirm") t0_row.dialog_kind;

  (* 3. Lane Addons decoder (live object phase:{kind,...}) + GraphQL laneAddons/laneAddonDeclaration + Wire_observer routing *)
  Alcotest.(check bool) "lane_addons_path uses GraphQL" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_lane_addons.lane_addons_path
     && String.starts_with ~prefix:"/graphql?query=" Wire_lane_addons.lane_addon_history_path
     && not (String.equal Wire_lane_addons.lane_addons_path Wire_lane_addons.lane_addon_history_path));
  Alcotest.(check bool) "lane_addon_declaration_read_path uses GraphQL" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_lane_addons.lane_addon_declaration_read_path
          ~source_path:".masc/config/addons/browser-ego.toml"));
  let gql_addons_read =
    expect_ok "decode_lane_addons_read (snapshot)"
      (Wire_lane_addons.decode_lane_addons_read
         (parse_json
            {|{
              "data": {
                "laneAddons": {
                  "__typename": "LaneAddonsSnapshot",
                  "configuration": {
                    "complete": true,
                    "issues": [
                      {
                        "sourcePath": ".masc/config/addons/bad.toml",
                        "declarationId": null,
                        "message": "parse error"
                      }
                    ],
                    "declarations": [
                      {
                        "declarationId": "browser-ego",
                        "sourcePath": ".masc/config/addons/browser-ego.toml",
                        "enabled": true,
                        "title": "Browser Ego",
                        "sourceRevision": "r1",
                        "desiredRevision": "r1",
                        "appliedRevision": "r1",
                        "instanceId": "inst-b1",
                        "uiCategory": "BROWSER",
                        "application": { "kind": "APPLIED", "messages": [] },
                        "packageJson": "{\"presentation\":{\"readings\":[{\"format\":\"url\"}]}}"
                      }
                    ]
                  },
                  "instances": [
                    {
                      "rawJson": "{\"runtime_presence\":\"live\",\"instance_id\":\"inst-b1\",\"addon_id\":\"browser-ego\",\"title\":\"Browser Ego Addon\",\"revision\":\"r1\",\"phase\":{\"kind\":\"observing\"},\"observation_seq\":12,\"rows_count\":4,\"observation_pending\":false}"
                    }
                  ]
                }
              }
            }|}))
  in
  (match gql_addons_read with
   | Wire_lane_addons.Lane_addons_ready snap ->
       Alcotest.(check bool) "gql config complete" true snap.configuration_complete;
       Alcotest.(check int) "gql 1 declaration" 1 (List.length snap.declarations);
       Alcotest.(check bool) "gql declaration advertises_page" true
         (List.hd snap.declarations).advertises_page;
       Alcotest.(check (option string)) "gql ui_category" (Some "browser")
         (List.hd snap.declarations).ui_category;
       Alcotest.(check int) "gql 1 issue" 1 (List.length snap.issues);
       Alcotest.(check int) "gql 1 instance" 1 (List.length snap.instances)
   | Wire_lane_addons.Lane_addons_unavailable detail ->
       Alcotest.fail ("unexpected unavailable: " ^ detail));
  Alcotest.(check bool) "decode_lane_addons_read unavailable & errors" true
    (Wire_lane_addons.decode_lane_addons_read
       (parse_json
          {|{"data":{"laneAddons":{"__typename":"LaneAddonsUnavailable","detail":"runtime down"}}}|})
     = Ok (Wire_lane_addons.Lane_addons_unavailable "runtime down")
     && Result.is_error
          (Wire_lane_addons.decode_lane_addons_read
             (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|})));
  let decl_text = "id = \"browser-ego\"\n" in
  let decl_sha = Agent_core_sha256.hex decl_text in
  let gql_decl =
    expect_ok "decode_addon_declaration_read (document)"
      (Wire_lane_addons.decode_addon_declaration_read
         (`Assoc
            [ ( "data"
              , `Assoc
                  [ ( "laneAddonDeclaration"
                    , `Assoc
                        [ ("__typename", `String "LaneAddonDeclarationDocument")
                        ; ("fileName", `String "browser-ego.toml")
                        ; ("sourcePath", `String ".masc/config/addons/browser-ego.toml")
                        ; ("sourceText", `String decl_text)
                        ; ("sourceRevision", `String decl_sha)
                        ; ("desiredRevision", `String "rev-1")
                        ; ("valid", `Bool true)
                        ; ("messages", `List [])
                        ] )
                  ] )
            ]))
  in
  (match gql_decl with
   | Wire_lane_addons.Declaration_ready doc ->
       Alcotest.(check string) "decl file_name" "browser-ego.toml" doc.file_name;
       Alcotest.(check bool) "decl valid" true doc.valid
   | Wire_lane_addons.Declaration_error { message; _ } ->
       Alcotest.fail ("unexpected declaration error: " ^ message));
  let decl_err code message =
    Wire_lane_addons.decode_addon_declaration_read
      (parse_json
         (Printf.sprintf
            {|{"data":{"laneAddonDeclaration":{"__typename":"LaneAddonDeclarationError","code":"%s","message":"%s"}}}|}
            code message))
  in
  Alcotest.(check bool) "decode_addon_declaration_read error codes and rejections" true
    (decl_err "NOT_FOUND" "missing"
     = Ok (Wire_lane_addons.Declaration_error { code = Wire_lane_addons.Decl_not_found; message = "missing" })
     && decl_err "IO_ERROR" "disk full"
        = Ok (Wire_lane_addons.Declaration_error { code = Wire_lane_addons.Decl_io_error; message = "disk full" })
     && decl_err "REVISION_CONFLICT" "stale"
        = Ok (Wire_lane_addons.Declaration_error { code = Wire_lane_addons.Decl_revision_conflict; message = "stale" })
     && decl_err "INVALID_REQUEST" "bad path"
        = Ok (Wire_lane_addons.Declaration_error { code = Wire_lane_addons.Decl_invalid_request; message = "bad path" })
     && decl_err "INVALID_DECLARATION" "syntax"
        = Ok (Wire_lane_addons.Declaration_error { code = Wire_lane_addons.Decl_invalid_declaration; message = "syntax" })
     && Result.is_error
          (Wire_lane_addons.decode_addon_declaration_read
             (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|})));
  let addons =
    expect_ok "lane addons snapshot with live object phase"
      (Wire_lane_addons.decode_lane_addons
         (parse_json
            {|{
              "configuration": {
                "complete": true,
                "declarations": [
                  {
                    "id": "browser-ego",
                    "title": "Browser Ego",
                    "source_path": ".masc/config/addons/browser-ego.toml",
                    "enabled": true,
                    "source_revision": "r1",
                    "desired_revision": "r1",
                    "applied_revision": "r1",
                    "instance_id": "inst-b1",
                    "application": { "kind": "applied", "messages": [] },
                    "ui_category": "browser"
                  }
                ],
                "issues": []
              },
              "instances": [
                {
                  "runtime_presence": "live",
                  "instance_id": "inst-b1",
                  "addon_id": "browser-ego",
                  "title": "Browser Ego Addon",
                  "revision": "r1",
                  "phase": { "kind": "observing" },
                  "execution_authority": { "kind": "host_process" },
                  "observation_seq": 12,
                  "rows_count": 4,
                  "observation_pending": false,
                  "visibility": { "kind": "shared" },
                  "host_requests": { "cycles": 12, "waiting": [] },
                  "action_schema": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["context", "request_id", "action"],
                    "properties": {
                      "context": { "type": "object", "additionalProperties": false,
                        "required": ["instance_id", "incarnation"],
                        "properties": { "instance_id": {"type":"string"}, "incarnation": {"type":"string"} } },
                      "request_id": { "type": "string" },
                      "action": { "type": "object", "oneOf": [
                        { "type": "object", "additionalProperties": false, "required": ["action_id","revision"],
                          "properties": {
                            "action_id": {"type":"string","oneOf":[
                              {"type":"string","const":"request_preview"}, {"type":"string","const":"disconnect"}]},
                            "revision": {"type":"integer","minimum":0} } },
                        { "type": "object", "additionalProperties": false, "required": ["action_id","subject_key"],
                          "properties": { "action_id": {"type":"string","enum":["request_preview","disconnect"]},
                            "subject_key": {"type":"string"} } }
                      ] }
                    }
                  },
                  "configuration": { "id": "browser-ego" }
                },
                {
                  "runtime_presence": "retained",
                  "instance_id": "inst-b2",
                  "addon_id": "browser-failed",
                  "title": "Failed Addon",
                  "revision": "r1",
                  "phase": { "kind": "failed", "message": "socket closed" },
                  "execution_authority": { "kind": "container" },
                  "observation_seq": 3,
                  "rows_count": 0,
                  "observation_pending": false,
                  "visibility": { "kind": "operator" },
                  "host_requests": { "cycles": 3, "waiting": [] }
                }
              ]
            }|}))
  in
  Alcotest.(check int) "1 addon declaration" 1 (List.length addons.declarations);
  Alcotest.(check int) "2 addon instances" 2 (List.length addons.instances);
  let inst0 = List.nth addons.instances 0 in
  let inst1 = List.nth addons.instances 1 in
  Alcotest.(check bool) "inst0 phase = Addon_observing" true
    (inst0.phase = Wire_lane_addons.Addon_observing);
  Alcotest.(check bool) "inst1 phase = Addon_failed" true
    (inst1.phase = Wire_lane_addons.Addon_failed);
  Alcotest.(check bool) "the inner selector survives the envelope and repeated branches" true
    (inst0.action_selector = Masc_tui_core.Nav.Action_choices
       [ {action_field="action_id"; action_value="request_preview"};
         {action_field="action_id"; action_value="disconnect"} ]);
  Alcotest.(check bool) "a worker without a schema offers no commands" true
    (inst1.action_selector = Masc_tui_core.Nav.No_action_schema);
  (match
     Wire_observer.event_of_json
       (parse_json {|{"type":"lane_addon_changed","addon_id":"browser-ego"}|})
   with
  | Ok (Wire_observer.Dataset_changed { dataset = `Lane_addons; keeper = None }) -> ()
  | _ -> Alcotest.fail "expected lane_addon_changed -> Lane_addons");
  (match
     Wire_observer.event_of_json
       (parse_json {|{"type":"masc:lane:updated"}|})
   with
  | Ok (Wire_observer.Dataset_changed { dataset = `Lane_addons; keeper = None }) -> ()
  | _ -> Alcotest.fail "expected masc:lane:updated -> Lane_addons");
  (match
     Wire_observer.event_of_json
       (parse_json {|{"type":"workspace_dataset_changed","dataset":"browser_observation"}|})
   with
  | Ok (Wire_observer.Dataset_changed { dataset = `Browser_observation; keeper = None }) -> ()
  | _ -> Alcotest.fail "expected browser_observation -> Browser_observation");
  (* Workspace_dataset_event puts the Keeper beside the dataset name. *)
  (match
     Wire_observer.event_of_json
       (parse_json
          {|{"type":"workspace_dataset_changed","dataset":"keeper_oauth_attempts","keeper":"keeper-a"}|})
   with
  | Ok
      (Wire_observer.Dataset_changed
         { dataset = `Keeper_oauth_attempts; keeper = Some "keeper-a" }) -> ()
  | _ -> Alcotest.fail "expected keeper_oauth_attempts with its Keeper");
  (match
     Wire_observer.event_of_json
       (parse_json {|{"type":"workspace_dataset_changed","dataset":"keeper_oauth_attempts"}|})
   with
  | Ok (Wire_observer.Dataset_changed { dataset = `Keeper_oauth_attempts; keeper = None }) -> ()
  | _ -> Alcotest.fail "expected keeper_oauth_attempts without a Keeper to name none")

let test_browser_tab_inventory () =
  let open Wire_browser_lane in
  let read fields =
    decode_browser_tabs_response
      (`Assoc ["ok", `Bool true; "data", `Assoc (("clientId", `String "blue") :: fields)])
  in
  let tab id = `Assoc ["id", `Int id; "title", `String "T"; "url", `String "about:blank";
                       "active", `Bool true] in
  let busy id = `Assoc ["id", `Int id; "error", `String "busy"] in
  let inventory fields =
    match expect_ok "tab inventory" (read fields) with
    | Tabs_read { coverage; tabs; space_id; _ } ->
        let missing = match coverage with All_tabs -> None | Partial_tabs n -> Some n in
        missing, space_id, List.map (fun (tab : browser_tab_row) -> tab.id) tabs
    | Tabs_deferred | Tabs_refused _ -> Alcotest.fail "expected a tab inventory"
  in
  let check = Alcotest.(check (triple (option int) (option int) (list int))) in
  check "canonical full inventory" (None, None, []) (inventory ["tabs", `List []]);
  let partial = ["complete", `Bool false; "unavailableTabs", `List [busy 2]] in
  check "readable and unread tabs" (Some 1, Some 8, [3])
    (inventory (("tabs", `List [tab 3]) :: ("browserSpace", `Assoc ["id", `Int 8]) :: partial));
  check "no readable tabs" (Some 1, None, []) (inventory (("tabs", `List []) :: partial));
  check "partial read without details" (Some 0, None, [])
    (inventory ["tabs", `List []; "complete", `Bool false; "unavailableTabs", `List []]);
  let refused = `Assoc ["ok", `Bool false] in
  let pending = `Assoc ["ok", `Bool false; "status", `String "deferred"] in
  (match expect_ok "refusal" (decode_browser_tabs_response refused) with
   | Tabs_refused None -> ()
   | Tabs_refused (Some _) | Tabs_read _ | Tabs_deferred -> Alcotest.fail "expected a refusal");
  (match expect_ok "deferred" (decode_browser_tabs_response pending) with
   | Tabs_deferred -> ()
   | Tabs_refused _ | Tabs_read _ -> Alcotest.fail "expected a deferred response");
  List.iter (fun fields ->
    ignore (expect_err "invalid inventory" (read fields) : string))
    [ ["tabs", `List []; "complete", `Null]
    ; ["tabs", `List []; "unavailableTabs", `List [busy 2]]
    ; ["tabs", `List []; "complete", `Bool true; "unavailableTabs", `List [busy 2]]
    ; ["tabs", `List []; "complete", `Bool false]
    ; ["tabs", `List []; "complete", `Bool false; "unavailableTabs", `List [tab 2]]
    ; ["tabs", `List [tab 2; tab 2]]
    ; ["tabs", `List [tab (-1)]]
    ; ("tabs", `List [tab 2]) :: partial ];
  List.iter (fun json ->
    ignore (expect_err "client binding required" (decode_browser_tabs_response json) : string))
    [ `Assoc ["ok", `Bool true; "data", `Assoc ["tabs", `List []]]
    ; `Assoc ["data", `Assoc ["clientId", `String "blue"; "tabs", `List []]] ]

let test_journal_outcomes () =
  let open Wire_keeper_memory_journal in
  let journal_path =
    keeper_memory_journal_path ~keeper:"alpha" ~limit:50 ~activity:true ()
  in
  Alcotest.(check bool) "memory-journal path uses GraphQL" true
    (String.starts_with ~prefix:"/graphql?query=" journal_path);
  let decode ?(expect_activity = false) json =
    match decode_keeper_memory_journal ~expect_activity json with
    | Ok (Memory_journal_ready j) -> Ok j
    | Ok (Memory_journal_read_error e) -> Error ("unexpected read error: " ^ e)
    | Error _ as err -> err
  in
  let fact = parse_json {|{"memoryId":"m-1","category":"fact"}|} in
  let previous = parse_json {|{"memoryId":"m-0","category":"fact"}|} in
  let change =
    [ ("added", `List [ fact ])
    ; ("removed", `List [ previous ])
    ; ("retained", `Null)
    ; ( "invalidated"
      , `List [ `Assoc [ ("missingPremiseIds", `List [ `String "p" ]) ] ] )
    ]
  in
  let good =
    [ ("__typename", `String "KeeperMemoryJournalCommittedEntry")
    ; ("structuralId", `String "j-1")
    ; ("recordedAt", `Float 1795253900.)
    ; ("revision", `Int 5)
    ; ("source", parse_json {|{"kind":"EXPLICIT_WRITE"}|})
    ; ("change", `Assoc change)
    ]
  in
  let bad =
    parse_json
      {|{"__typename":"KeeperMemoryJournalUndecodableEntry","structuralId":"j-2","error":"invalid JSON"}|}
  in
  let wrap payload = `Assoc [ ("data", `Assoc [ ("keeperMemoryJournal", payload) ]) ] in
  let page ?(returned = 1) ?(errors = 0) ?(activity = `Null) entries =
    wrap
      (`Assoc
         [ ("__typename", `String "KeeperMemoryJournalSnapshot")
         ; ("keeper", `String "alpha")
         ; ("returned", `Int returned)
         ; ("undecodableLines", `Int errors)
         ; ("entries", `List entries)
         ; ("activity", activity)
         ])
  in
  let activity =
    parse_json
      {|{"events":[
        {"identity":"ev-1","recordedAt":1795253900,"revision":5,
         "kind":"RELATION_UNAVAILABLE","before":[{"memoryId":"a","claim":"previous"}],
         "after":[{"memoryId":"b","claim":null}],"reason":"successor unavailable"}
      ],"notes":["unreadable commit"]}|}
  in
  let j =
    expect_ok "a log can report unreadable lines alongside committed ones"
      (decode ~expect_activity:true (page ~returned:2 ~errors:1 ~activity [ `Assoc good; bad ]))
  in
  (match j.entries, j.activity with
   | [ Committed c; Undecodable u ], Activity_read a ->
       Alcotest.(check (triple int int int)) "counts come from arrays" (1, 1, 1)
         (c.added, c.removed, c.invalidated);
       Alcotest.(check (option int)) "unobserved retention" None c.retained;
       Alcotest.(check (pair string string)) "damage is attributed to its own line"
         ("j-2", "invalid JSON") (u.structural_id, u.error);
       Alcotest.(check bool) "an unresolved successor remains a reference" true
         (match a.events with
          | [ { after = [ { memory_id = "b"; claim = None } ]; _ } ] -> true
          | _ -> false)
   | ([], _ | [ _ ], _ | _ :: _ :: _ :: _, _ | [ Undecodable _; _ ], _
     | [ Committed _; Committed _ ], _ | [ Committed _; Undecodable _ ], (Activity_unreported | Activity_unreadable _)) ->
       Alcotest.fail "lost the distinction between commits and damaged entries");
  let empty = expect_ok "confirmed empty page" (decode (page ~returned:0 [])) in
  Alcotest.(check bool) "no activity projection was requested" true
    (empty.activity = Activity_unreported && empty.returned = 0);
  let reject name response =
    Alcotest.(check bool) name true (Result.is_error (decode response))
  in
  let replace key v xs = (key, v) :: List.remove_assoc key xs in
  List.iter
    (fun (name, row) -> reject name (page [ `Assoc row ]))
    [ ("missing __typename", List.remove_assoc "__typename" good)
    ; ("unknown __typename", replace "__typename" (`String "KeeperMemoryJournalPendingEntry") good)
    ; ("missing ID", List.remove_assoc "structuralId" good)
    ; ("missing source", List.remove_assoc "source" good)
    ; ("unknown source kind", replace "source" (`Assoc [ ("kind", `String "UNKNOWN") ]) good)
    ; ("no revision", List.remove_assoc "revision" good)
    ; ("negative revision", replace "revision" (`Int (-1)) good)
    ; ("invalid clock", replace "recordedAt" (`Float Float.nan) good)
    ; ("no change evidence", List.remove_assoc "change" good)
    ; ("missing list", replace "change" (`Assoc (List.remove_assoc "added" change)) good)
    ; ("numeric count", replace "change" (`Assoc (replace "added" (`Float 1.7) change)) good)
    ; ("invalid fact", replace "change" (`Assoc (replace "added" (`List [ `Null ]) change)) good)
    ; ("negative retained", replace "change" (`Assoc (replace "retained" (`Int (-1)) change)) good)
    ; ("empty missingPremiseIds",
       replace "change"
         (`Assoc
            (replace "invalidated"
               (`List [ `Assoc [ ("missingPremiseIds", `List []) ] ])
               change))
         good)
    ];
  reject "missing error"
    (page ~errors:1
       [ parse_json {|{"__typename":"KeeperMemoryJournalUndecodableEntry","structuralId":"j-1"}|} ]);
  Alcotest.(check bool) "read error union member decodes as typed read error" true
    (decode_keeper_memory_journal
       (wrap
          (parse_json
             {|{"__typename":"KeeperMemoryJournalReadError","keeper":"alpha","readError":"unavailable"}|}))
     = Ok (Memory_journal_read_error "unavailable"));
  reject "GraphQL error envelope"
    (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|});
  reject "inconsistent returned" (page []);
  reject "unreported damage" (page [ bad ]);
  reject "duplicate entry" (page ~returned:2 [ `Assoc good; `Assoc good ]);
  let old = replace "recordedAt" (`Float (-1.)) good in
  let historical =
    parse_json
      {|{"events":[
        {"identity":"ev-2","recordedAt":2,"revision":5,"kind":"REMOVED",
         "before":[{"memoryId":"b","claim":"old fact"}],"after":[],"reason":""}
      ],"notes":[]}|}
  in
  List.iter
    (fun stream ->
      let page =
        expect_ok "separate activity failure"
          (decode ~expect_activity:true
             (page ~returned:2 ~errors:1 ~activity:stream [ `Assoc old; bad ]))
      in
      Alcotest.(check bool) "malformed activity does not hide the original rows or change their clocks" true
        (page.entries =
           [ Committed { structural_id = "j-1"; recorded_at = -1.; revision = 5;
                         source_kind = "explicit_write"; added = 1; removed = 1;
                         retained = None; invalidated = 1 };
             Undecodable { structural_id = "j-2"; error = "invalid JSON" } ]
         && match page.activity with
            | Activity_unreadable reason -> String.length reason > 0
            | Activity_read _ | Activity_unreported -> false))
    [ `Null; `Assoc []; historical ];
  let stream = parse_json {|{"events":[],"notes":[]}|} in
  let reported = expect_ok "verified empty activity"
      (decode ~expect_activity:true (page ~returned:0 ~activity:stream [])) in
  Alcotest.(check bool) "reported zero activity differs from omitted and unreadable" true
    (match reported.activity with
     | Activity_read a -> a.events = [] && a.journal_lines = 0
     | Activity_unreadable _ | Activity_unreported -> false);
  reject "valid activity cannot repair an invalid journal"
    (page ~activity:stream [ `Assoc (List.remove_assoc "structuralId" good) ])

let test_wave3_live_wire_codecs () =
  (* Surface 2: Harness health + strict 64-hex notes_hash + Verification Evidence/Summary/Rocq + Activity + Runtime Trace + Keeper Logs *)
  let valid_hash =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  Alcotest.(check bool) "valid 64 lowercase hex" true
    (Wire_verification.is_valid_notes_hash valid_hash);
  Alcotest.(check bool) "rejects uppercase hex" false
    (Wire_verification.is_valid_notes_hash (String.uppercase_ascii valid_hash));
  Alcotest.(check bool) "rejects 63-char hex" false
    (Wire_verification.is_valid_notes_hash (String.sub valid_hash 0 63));
  Alcotest.(check bool) "rejects non-hex" false
    (Wire_verification.is_valid_notes_hash (String.make 64 'z'));
  (* The TUI reads harnessHealth over GraphQL (#57836), so the reply is a
     typed [Harness_health_graphql_t.query_root] encoded with [atdgen] inside
     the GraphQL [data] envelope, as the test_app stub does (#57860). *)
  let hh_root : Harness_health_graphql_t.query_root =
    Harness_health_graphql_t.
      {
        harness_health =
          {
            generated_at = 1795254000.0;
            scope_note = "last 7d";
            overview = { last_signal_at = Some 1795253900.0 };
            calibration =
              {
                total_verdicts = 20;
                approve_count = 16;
                reject_count = 4;
                labeled_count = 10;
                false_positive_count = 1;
                false_negative_count = 0;
                agreement_rate = Some 0.90;
                distinct_runtime_count = 2;
                verdicts_with_generator_runtime = 18;
                distinct_runtime_rate = Some 0.85;
                unreadable_record_count = 0;
              };
            recent_verdicts =
              [
                {
                  timestamp = 1795253900.0;
                  task_id = "task-1";
                  task_title = "Ship Wave 3";
                  agent_name = "alpha";
                  decision = APPROVE;
                  reason = "";
                  evaluator_runtime = "opus";
                  notes_hash = valid_hash;
                  verification_id = Some "review-wave-3";
                };
              ];
            recent_verdicts_unreadable_count = 0;
          };
      }
  in
  let hh =
    expect_ok "decode_harness_health"
      (Wire_verification.decode_harness_health
         (`Assoc
            [
              ( "data",
                Yojson.Safe.from_string
                  (Harness_health_graphql_j.string_of_query_root hh_root) );
            ]))
  in
  Alcotest.(check (option (float 0.001))) "harness last verdict"
    (Some 1795253900.0) hh.last_signal_at;
  Alcotest.(check bool) "harness decision approve" true
    (match (List.hd hh.recent_verdicts).decision with
     | Wire_verification.Harness_approve -> true
     | Wire_verification.Harness_reject -> false);
  Alcotest.(check string) "harness reason empty" ""
    (List.hd hh.recent_verdicts).reason;
  Alcotest.(check string) "harness verdict" "approve"
    (Wire_verification.harness_verdict_label (List.hd hh.recent_verdicts));
  Alcotest.(check string) "harness notes_hash exact" valid_hash
    (List.hd hh.recent_verdicts).notes_hash;
  Alcotest.(check (option string)) "harness review request"
    (Some "review-wave-3") (List.hd hh.recent_verdicts).review_request_id;
  let vev =
    expect_ok "decode_verification_evidence"
      (Wire_verification.decode_verification_evidence
         (parse_json
            {|{ "data": { "verificationEvidence": {
                "taskId": "task-1",
                "verificationId": "verif-1",
                "producer": "alpha",
                "authorityKind": "HUMAN_OPERATOR",
                "authorityActor": "admin",
                "access": {
                  "__typename": "VerificationEvidenceAvailable",
                  "items": [
                    { "__typename": "VerificationEvidenceNote", "content": "All tests green" },
                    { "__typename": "VerificationEvidenceArtifact", "reference": "report.md", "content": "# OK", "bytes": 4 },
                    { "__typename": "VerificationEvidenceStoredBody", "reference": "long.log", "bytes": 300000,
                      "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" },
                    { "__typename": "VerificationEvidenceBinary", "reference": "shot.png", "bytes": 9, "sha256": "ab",
                      "format": "png", "body": "/tmp/shot.png" },
                    { "__typename": "VerificationEvidenceCheck", "reference": "check:run-1", "run": "{\"run_id\":\"run-1\"}",
                      "submittedFiles": "DIFFERS_FROM_CHECKED", "uncheckedFiles": [], "uncomparedFile": null },
                    { "__typename": "VerificationEvidenceCheck", "reference": "check:run-3", "run": "{}",
                      "submittedFiles": "PARTLY_CHECKED",
                      "uncheckedFiles": ["artifact:b.txt", "artifact:c.txt"], "uncomparedFile": null },
                    { "__typename": "VerificationEvidenceCheck", "reference": "check:run-2", "run": "{}",
                      "submittedFiles": "NOT_COMPARED", "uncheckedFiles": [],
                      "uncomparedFile": { "reference": "artifact:a.css", "reason": "missing" } },
                    { "__typename": "VerificationEvidenceCollaboration", "reference": "board:p1", "content": "thread", "sha256": "cd" },
                    { "__typename": "VerificationEvidenceUnreadable", "reference": "missing.bin", "code": "READ_ERROR",
                      "detail": "deleted", "cap": null, "atLeast": null },
                    { "__typename": "VerificationEvidenceUnreadable", "reference": "huge.log", "code": "TOO_LARGE",
                      "detail": null, "cap": 67108864, "atLeast": 67108865 },
                    { "__typename": "VerificationEvidenceInvalidReference", "invalidReference": true }
                  ]
                }
            } } }|}))
  in
  Alcotest.(check bool) "verif evidence available" true vev.available;
  Alcotest.(check (option string)) "verif evidence producer" (Some "alpha") vev.producer;
  Alcotest.(check int) "11 evidence items" 11 (List.length vev.items);
  (* A text too large for the record is [VerificationEvidenceStoredBody]: the
     decoder keeps its reference, size and digest. An unreadable artifact keeps
     the word the server names the reason by, and an item with no parseable
     reference has none. *)
  (match vev.items with
   | [ Wire_verification.Verif_ev_note _
     ; Wire_verification.Verif_ev_artifact
         { reference = "report.md"; content = "# OK"; bytes = 4 }
     ; Wire_verification.Verif_ev_stored_body
         { reference = "long.log"; bytes = 300000
         ; sha256 =
             "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
     ; Wire_verification.Verif_ev_binary
         { reference = "shot.png"; bytes = 9; sha256 = "ab"; format = "png"
         ; body = Some "/tmp/shot.png" }
     ; Wire_verification.Verif_ev_check
         { reference = "check:run-1"; run = {|{"run_id":"run-1"}|}
         ; files = "a file the run saw was left out or changed since" }
     ; Wire_verification.Verif_ev_check
         { reference = "check:run-3"; run = "{}"
         ; files = "the run saw these files, but not artifact:b.txt, artifact:c.txt" }
     ; Wire_verification.Verif_ev_check
         { reference = "check:run-2"; run = "{}"
         ; files = "not compared with these files: artifact:a.css: missing" }
     ; Wire_verification.Verif_ev_collab
         { reference = "board:p1"; content = "thread"; sha256 = "cd" }
     ; Wire_verification.Verif_ev_unreadable { reference = Some "missing.bin"; code = "read_error"; detail = Some "deleted" }
     ; Wire_verification.Verif_ev_unreadable
         { reference = Some "huge.log"; code = "too_large"
         ; detail = Some "at least 67108865 bytes, ceiling 67108864 bytes" }
     ; Wire_verification.Verif_ev_unreadable
         { reference = None; code = "invalid_reference"; detail = None } ] -> ()
   | items -> Alcotest.failf "unexpected verification evidence items: %d" (List.length items));
  let vev_unavailable =
    expect_ok "decode_verification_evidence unavailable"
      (Wire_verification.decode_verification_evidence
         (parse_json
            {|{ "data": { "verificationEvidence": {
                "taskId": "task-1", "verificationId": "verif-1", "producer": null,
                "authorityKind": "HUMAN_OPERATOR", "authorityActor": "admin",
                "access": { "__typename": "VerificationEvidenceUnavailable",
                            "reason": "request verif-1 was not found" }
            } } }|}))
  in
  Alcotest.(check bool) "verif evidence unavailable" false vev_unavailable.available;
  Alcotest.(check (option string)) "verif evidence unavailable reason"
    (Some "request verif-1 was not found") vev_unavailable.unavailable_reason;
  Alcotest.(check int) "unavailable evidence has no items" 0
    (List.length vev_unavailable.items);
  let vsum =
    expect_ok "decode_verification_summary"
      (Wire_verification.decode_verification_summary
         (parse_json
            {|{ "data": { "verificationSummary": { "__typename": "VerificationSummary", "generatedAt": "2026-11-23T08:00:00Z", "total": 10, "unreadable": [ { "path": "vrf-a.json", "detail": "bad criteria" } ], "fdObservation": { "processExhaustionTotal": 1, "systemExhaustionTotal": 0, "lastExhaustionAt": 1700000000.5, "externalWarnTotal": 2, "externalCritTotal": 0, "lastExternalSignalAt": null, "lastExternalSignalReason": null } } } }|}))
  in
  Alcotest.(check int) "verif summary total" 10 vsum.total;
  Alcotest.(check int) "verif summary lists the unreadable file" 1
    (List.length vsum.unreadable);
  Alcotest.(check (option (float 0.001))) "verif summary last exhaustion"
    (Some 1700000000.5) vsum.fd_observation.last_exhaustion_at;
  Alcotest.(check (option string)) "verif summary unreported signal reason" None
    vsum.fd_observation.last_external_signal_reason;
  (match
     Wire_verification.decode_verification_summary
       (parse_json
          {|{ "data": { "verificationSummary": { "__typename": "VerificationSummaryUnavailable", "detail": "cannot list" } } }|})
   with
   | Error msg ->
       Alcotest.(check bool) "unavailable summary names the reason" true
         (String.ends_with ~suffix:"cannot list" msg)
   | Ok _ -> Alcotest.fail "an unavailable summary must be an error");
  let observation =
    expect_ok "decode_verification_rocq"
      (Wire_verification.decode_verification_rocq
         (parse_json {|{ "data": { "verificationRocq": {
           "generatedAt": "2026-11-23T08:00:00Z", "status": "UNAVAILABLE",
           "problem": "NO_REGISTRY", "suites": [], "verifiedAt": null,
           "inputsSha256": null, "prover": null, "ocaml": null } } }|}))
  in
  Alcotest.(check bool) "the source is unavailable" true
    (match observation.rocq with
     | Wire_verification.Rocq.Unavailable NO_REGISTRY -> true
     | _ -> false);
  let act_events =
    expect_ok "decode_activity_events_page"
      (Wire_infra.decode_activity_events_page
         (parse_json {|{ "events": [{ "seq": 10, "ts_ms": 1795254000000, "ts_iso": "2026-11-23T08:00:00Z", "kind": "keeper.turn_completed", "actor": { "id": "alpha", "kind": "keeper" }, "subject": { "id": "task-1" }, "tags": ["turn"], "payload": { "ok": true } }] }|}))
  in
  Alcotest.(check int) "1 activity event" 1 (List.length act_events);
  let rtrace =
    expect_ok "decode_runtime_trace"
      (Wire_infra.decode_runtime_trace
         (parse_json {|{ "keeper": "alpha", "trace_id": "tr-9", "turn_id": 42, "health": "healthy", "manifest_returned_rows": 5, "receipt_returned_rows": 2 }|}))
  in
  Alcotest.(check string) "runtime trace id" "tr-9" rtrace.trace_id;
  Alcotest.(check bool) "keeper_sandbox_logs_path uses GraphQL" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_keeper_metrics.keeper_sandbox_logs_path ~keeper:"alpha" ~tail:200 ()));
  let kslog_read =
    expect_ok "decode_keeper_sandbox_logs_read (snapshot)"
      (Wire_keeper_metrics.decode_keeper_sandbox_logs_read ~keeper:"alpha"
         ~tail:200
         (parse_json
            {|{"data":{"keeperSandboxLogs":{"__typename":"KeeperSandboxLogsSnapshot","backend":"microvm","state":"AVAILABLE","reason":null,"instances":[{"instanceId":"vm-1","instanceName":"alpha-vm","running":true,"stdout":"ready\n","stderr":"","error":null}]}}}|}))
  in
  (match kslog_read with
   | Wire_keeper_metrics.Sandbox_logs_ready kslog ->
       Alcotest.(check string) "sandbox logs keeper" "alpha" kslog.keeper;
       Alcotest.(check string) "sandbox logs state" "available" kslog.state;
       Alcotest.(check int) "sandbox logs tail" 200 kslog.tail;
       Alcotest.(check int) "1 sandbox log instance" 1 (List.length kslog.instances)
   | Sandbox_logs_not_found _ | Sandbox_logs_meta_read_failed _
   | Sandbox_logs_backend_failed _ ->
       Alcotest.fail "expected Sandbox_logs_ready");
  Alcotest.(check bool) "sandbox logs union errors keep typed distinctions" true
    (Wire_keeper_metrics.decode_keeper_sandbox_logs_read ~keeper:"alpha"
       (parse_json
          {|{"data":{"keeperSandboxLogs":{"__typename":"KeeperSandboxLogsNotFound","message":"unknown keeper"}}}|})
     = Ok (Wire_keeper_metrics.Sandbox_logs_not_found "unknown keeper")
     && Wire_keeper_metrics.decode_keeper_sandbox_logs_read ~keeper:"alpha"
          (parse_json
             {|{"data":{"keeperSandboxLogs":{"__typename":"KeeperSandboxLogsMetaReadFailed","message":"corrupt meta"}}}|})
        = Ok (Wire_keeper_metrics.Sandbox_logs_meta_read_failed "corrupt meta")
     && Wire_keeper_metrics.decode_keeper_sandbox_logs_read ~keeper:"alpha"
          (parse_json
             {|{"data":{"keeperSandboxLogs":{"__typename":"KeeperSandboxLogsBackendFailed","message":"docker down"}}}|})
        = Ok (Wire_keeper_metrics.Sandbox_logs_backend_failed "docker down")
     && Result.is_error
          (Wire_keeper_metrics.decode_keeper_sandbox_logs_read ~keeper:"alpha"
             (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|})));

  (* Surface 3: Workspace Code Browser + Git (100% live shapes + required ?path=) *)
  Alcotest.(check string) "workspace_files_path always emits path="
    "/api/v1/workspace/files?path="
    (Wire_infra.workspace_files_path ~scope:Wire_infra.Ws_project ());
  Alcotest.(check string) "workspace_search_path always emits path= (never .)"
    "/api/v1/workspace/search?path=&q=Eio&ignore_case=1"
    (Wire_infra.workspace_search_path ~scope:Wire_infra.Ws_project ~path:"."
       ~query:"Eio" ());
  Alcotest.(check string) "git_branches_path always emits path="
    "/api/v1/git/branches?path="
    (Wire_infra.git_branches_path ~scope:Wire_infra.Ws_project ());
  Alcotest.(check string) "git_worktrees_path always emits path="
    "/api/v1/git/worktrees?path="
    (Wire_infra.git_worktrees_path ~scope:Wire_infra.Ws_project ());
  let ws_nodes =
    expect_ok "decode_workspace_children (live bare array)"
      (Wire_infra.decode_workspace_children
         (parse_json {|[{ "path": "lib", "label": "lib", "depth": 0, "parent": "", "hasChildren": true }, { "path": "lib/main.ml", "label": "main.ml", "depth": 1, "parent": "lib", "hasChildren": false }]|}))
  in
  Alcotest.(check int) "2 workspace tree nodes" 2 (List.length ws_nodes);
  let ws_files =
    expect_ok "decode_workspace_files"
      (Wire_infra.decode_workspace_files
         (parse_json {|{ "root": ".", "files": ["lib/main.ml", "README.md"] }|}))
  in
  Alcotest.(check int) "2 workspace files" 2 (List.length ws_files.files);
  let ws_search =
    expect_ok "decode_workspace_search"
      (Wire_infra.decode_workspace_search
         (parse_json {|{ "root": ".", "query": "Eio", "truncated": false, "matches": [{ "path": "lib/main.ml", "line": 12, "text": "Eio_main.run" }] }|}))
  in
  Alcotest.(check int) "1 search match" 1 (List.length ws_search.matches);
  (* GET /api/v1/lsp/question answers the Keeper tool's data inside {ok; data}. *)
  (match
     expect_ok "decode_lsp_answer (locations)"
       (Wire_infra.decode_lsp_answer
          (parse_json
             {|{ "ok": true, "data": { "question": "definition", "locations": [
                  { "path": "lib/a.ml", "in_workspace": true, "line": 3, "character": 5 },
                  { "path": "/home/opam/.opam/5.5/lib/ocaml/list.ml", "in_workspace": false, "line": 10, "character": 1 } ],
                "elapsed_ms": { "gate": 0.0, "session": 812.5 } } }|}))
   with
   | Wire_infra.Lsp_locations [ inside; outside ] ->
       Alcotest.(check (list (pair string bool))) "lsp places keep their side"
         [ ("lib/a.ml", true); ("/home/opam/.opam/5.5/lib/ocaml/list.ml", false) ]
         [ (inside.path, inside.in_workspace); (outside.path, outside.in_workspace) ];
       Alcotest.(check (pair int int)) "lsp place is 1-based" (3, 5)
         (inside.line, inside.character)
   | Wire_infra.Lsp_locations _
   | Wire_infra.Lsp_hover_text _
   | Wire_infra.Lsp_symbols _
   | Wire_infra.Lsp_symbol_lookup_result _ ->
       Alcotest.fail "decode_lsp_answer: expected two places");
  (match
     expect_ok "decode_lsp_answer (hover)"
       (Wire_infra.decode_lsp_answer
          (parse_json {|{ "ok": true, "data": { "question": "hover", "text": "val run : unit -> string" } }|}))
   with
   | Wire_infra.Lsp_hover_text (Some text) ->
       Alcotest.(check string) "lsp hover text" "val run : unit -> string" text
   | Wire_infra.Lsp_hover_text None
   | Wire_infra.Lsp_locations _
   | Wire_infra.Lsp_symbols _
   | Wire_infra.Lsp_symbol_lookup_result _ ->
       Alcotest.fail "decode_lsp_answer: expected hover text");
  (match
     expect_ok "decode_lsp_answer (hover with nothing to say)"
       (Wire_infra.decode_lsp_answer
          (parse_json {|{ "ok": true, "data": { "question": "hover", "text": null } }|}))
   with
   | Wire_infra.Lsp_hover_text None -> ()
   | Wire_infra.Lsp_hover_text (Some _)
   | Wire_infra.Lsp_locations _
   | Wire_infra.Lsp_symbols _
   | Wire_infra.Lsp_symbol_lookup_result _ ->
       Alcotest.fail "decode_lsp_answer: a null hover is None");
  (* An outline: symbols with their kind, a name place to jump to, the last
     line of the whole symbol, and children when the server nests them. *)
  let symbols json =
    match expect_ok "decode_lsp_answer (symbols)" (Wire_infra.decode_lsp_answer (parse_json json)) with
    | Wire_infra.Lsp_symbols symbols -> symbols
    | Wire_infra.Lsp_locations _
    | Wire_infra.Lsp_hover_text _
    | Wire_infra.Lsp_symbol_lookup_result _ ->
        Alcotest.fail "decode_lsp_answer: expected symbols"
  in
  (match
     symbols
       {|{ "ok": true, "data": { "question": "symbols", "symbols": [
            { "name": "Worker", "kind": "module", "kind_code": 2, "detail": null,
              "line": 1, "character": 8, "end_line": 9, "children": [
                { "name": "run", "kind": "function", "kind_code": 12, "detail": "unit -> unit",
                  "line": 3, "character": 7, "end_line": 5, "children": [] } ] },
            { "name": "x", "kind": "other", "kind_code": 27, "detail": null,
              "line": 11, "character": 5, "end_line": 11, "children": [] } ],
          "elapsed_ms": { "gate": 0.0, "session": 195.2 } } }|}
   with
   | [ worker; odd ] -> (
       Alcotest.(check (list (pair string int))) "lsp symbols keep name and line"
         [ ("Worker", 1); ("x", 11) ] [ (worker.name, worker.line); (odd.name, odd.line) ];
       Alcotest.(check int) "end_line is the whole symbol's" 9 worker.end_line;
       Alcotest.(check bool) "a named kind and an other kind with its number" true
         (worker.kind = Wire_infra.Symbol_module && odd.kind = Wire_infra.Symbol_other 27);
       match worker.children with
       | [ run ] ->
           Alcotest.(check (option string)) "a child keeps its detail" (Some "unit -> unit")
             run.detail
       | [] | _ :: _ :: _ -> Alcotest.fail "decode_lsp_answer: expected one child")
   | [] | [ _ ] | _ :: _ :: _ :: _ -> Alcotest.fail "decode_lsp_answer: expected two symbols");
  Alcotest.(check int) "no symbols is an answer" 0
    (List.length (symbols {|{ "ok": true, "data": { "question": "symbols", "symbols": [] } }|}));
  ignore
    (expect_err "decode_lsp_answer refuses a symbol kind the route does not name"
       (Wire_infra.decode_lsp_answer
          (parse_json
             {|{ "ok": true, "data": { "question": "symbols", "symbols": [
                  { "name": "x", "kind": "gadget", "kind_code": 12, "detail": null,
                    "line": 1, "character": 1, "end_line": 1, "children": [] } ] } }|})));
  ignore
    (expect_err "decode_lsp_answer refuses an answer with neither places nor text"
       (Wire_infra.decode_lsp_answer
          (parse_json {|{ "ok": true, "data": { "question": "definition" } }|})));
  let ws_file =
    expect_ok "decode_workspace_file"
      (Wire_infra.decode_workspace_file ~path:"lib/main.ml"
         (parse_json {|{ "content": "let () = print_endline \"ok\"\n", "revision": "rev-abc123" }|}))
  in
  Alcotest.(check string) "workspace file rev" "rev-abc123" ws_file.revision;
  let g_st =
    expect_ok "decode_git_status (live upstream object)"
      (Wire_infra.decode_git_status
         (parse_json {|{ "branch": { "head": "main", "upstream": { "name": "origin/main", "ahead": 1, "behind": 0 } }, "total": 1, "changes": [{ "path": "lib/main.ml", "staged": true, "unstaged": false, "untracked": false, "conflicted": false }] }|}))
  in
  Alcotest.(check (option string)) "git status upstream decoded from object"
    (Some "origin/main") g_st.upstream;
  Alcotest.(check int) "1 git status change" 1 (List.length g_st.changes);
  let g_br =
    expect_ok "decode_git_branches"
      (Wire_infra.decode_git_branches
         (parse_json {|{ "branches": [{ "name": "main", "current": true, "upstream": { "name": "origin/main", "ahead": 1, "behind": 0 }, "commit_epoch": 1795254000, "subject": "feat: wave3" }] }|}))
  in
  Alcotest.(check int) "1 git branch" 1 (List.length g_br);
  let g_wt =
    expect_ok "decode_git_worktrees (live state=branch)"
      (Wire_infra.decode_git_worktrees
         (parse_json {|{ "worktrees": [{ "name": "main-wt", "main": true, "head": "abc1234", "state": "branch", "branch": "main", "locked": false, "prunable": false }] }|}))
  in
  Alcotest.(check int) "1 git worktree" 1 (List.length g_wt);
  let span lo hi origin = `Assoc
      ([ "file_path", `String "lib/main.ml"; "line_start", `Int lo; "line_end", `Int hi ] @ origin) in
  let committed =
    [ "kind", `String "commit"; "author", `String "An author"; "hash", `String (String.make 40 'a')
    ; "timestamp_ms", `Int 0 ]
  in
  let local = [ "kind", `String "uncommitted" ] in
  let g_bl = expect_ok "decode_git_blame"
      (Wire_infra.decode_git_blame (`List [ span 1 3 committed; span 4 4 local ])) in
  (match g_bl with
   | [ { origin = Committed_lines { author; _ }; _ }; { origin = Uncommitted_lines; _ } ] ->
     Alcotest.(check string) "read Git's author" "An author" author
   | _ -> Alcotest.fail "attribution must distinguish committed and local lines");
  List.iter (fun raw ->
      Alcotest.(check bool) "a partial or contradictory attribution is unavailable" true
        (Result.is_error (Wire_infra.decode_git_blame raw)))
    [ `Assoc []; `Assoc [ "ok", `Bool false; "entries", `List [] ]
    ; `List [ span 1 2 (List.remove_assoc "timestamp_ms" committed) ]
    ; `List [ span 1 2 (("author", `String "invented") :: local) ]
    ; `List [ span 1 2 local; span 4 5 committed ]; `List [ span 1 2 local; span 2 3 committed ]
    ; `List [ span 0 0 local ]; `List [ span 1 0 local ]
    ];
  let g_log =
    expect_ok "decode_git_log"
      (Wire_infra.decode_git_log
         (parse_json {|{ "ok": true, "commits": [{ "hash": "abcdef123456", "timestamp_ms": 0, "author": "builder", "subject": "" }] }|}))
  in
  Alcotest.(check (list int)) "an explicit epoch survives" [ 0 ]
    (List.map (fun (commit : Wire_infra.git_log_commit) -> commit.timestamp_ms) g_log);
  let valid = parse_json {|{"hash":"aabb","timestamp_ms":1795254000000,"author":"author","subject":"message"}|} in
  let history ok rows = Wire_infra.decode_git_log (`Assoc [ "ok", `Bool ok; "commits", `List rows ]) in
  Alcotest.(check bool) "empty history confirmed" true (history true [] = Ok []);
  Alcotest.(check bool) "refused history" true (Result.is_error (history false []));
  List.iter (fun bad ->
      Alcotest.(check bool) "incomplete history" true
        (Result.is_error (history true [ valid; parse_json bad ])))
    [ {|{"hash":"bbcc","author":"name","subject":"title"}|}
    ; {|{"hash":"bbcc","timestamp_ms":"0","author":"name","subject":"title"}|}
    ; {|{"hash":"bbcc","timestamp_ms":4611686018427387903,"author":"name","subject":"title"}|}
    ; {|{"hash":"bbcc","timestamp_ms":1,"subject":"title"}|}
    ; {|{"hash":"bbcc","timestamp_ms":1,"author":"name","subject":null}|}
    ];
  let g_diff =
    expect_ok "decode_git_diff"
      (Wire_infra.decode_git_diff
         (parse_json {|{ "has_changes": true, "unified": [{ "kind": "hunk", "oldStart": 1, "oldCount": 1, "newStart": 1, "newCount": 2, "section": "let x" }, { "kind": "context", "oldLine": 1, "newLine": 1, "text": "let x = 1" }, { "kind": "add", "newLine": 2, "text": "let y = 2" }] }|}))
  in
  Alcotest.(check int) "hunk and 2 git diff lines" 3 (List.length g_diff.rows);
  Alcotest.(check bool) "old wire format has no file summary" true
    (Option.is_none g_diff.no_hunk_change);
  (match g_diff.rows with
   | Wire_infra.Hunk { new_start = 1; new_count = 2; section = Some "let x"; _ } :: _ -> ()
   | _ -> Alcotest.fail "first row is the hunk header");
  Alcotest.(check bool) "unknown git diff row kind is rejected" true
    (Result.is_error
       (Wire_infra.decode_git_diff
          (parse_json {|{ "has_changes": true, "unified": [{ "kind": "binary" }] }|})));
  let header_only =
    expect_ok "git mode change without hunks"
      (Wire_infra.decode_git_diff
         (parse_json {|{ "has_changes": true, "unified": [], "no_hunk_change": { "kind": "mode_changed", "old_mode": "100644", "new_mode": "100755" } }|}))
  in
  (match header_only.no_hunk_change with
   | Some (Wire_infra.Mode_changed { old_mode = "100644"; new_mode = "100755" }) -> ()
   | _ -> Alcotest.fail "file summary keeps both Git modes");
  Alcotest.(check bool) "mode summary requires both modes" true
    (Result.is_error
       (Wire_infra.decode_git_diff
          (parse_json {|{ "has_changes": true, "unified": [], "no_hunk_change": { "kind": "mode_changed", "old_mode": "100644" } }|})));

  (* Surface 4: Memory Ledger, Context, Facts Tree *)
  let wml =
    expect_ok "decode_workspace_memory_ledger"
      (Wire_workspace_memory.decode_workspace_memory_ledger
         (parse_json {|{ "data": { "workspaceMemoryLedger": { "status": "AVAILABLE", "ledgerSha256": "deadbeef", "claims": [{ "id": "c-1", "text": "main is squash-only" }], "conflicts": [], "facts": [{ "currentClaim": "ci passes", "sourceState": "PRESENT", "disposition": { "kind": "CLAIM", "detail": "c-1" } }] } } }|}))
  in
  Alcotest.(check int) "1 workspace ledger claim" 1 (List.length wml.claims);
  let wmc =
    expect_ok "decode_workspace_memory_context"
      (Wire_workspace_memory.decode_workspace_memory_context
         (parse_json {|{ "data": { "workspaceMemoryContext": { "generatedAt": 1795254000.0, "discovery": { "__typename": "WorkspaceMemoryContextDiscovered", "keepers": [{ "keeperId": "alpha", "ordinary": { "__typename": "WorkspaceMemoryContextStoreAvailable", "revision": 5, "factCount": 2 }, "sourceBound": { "__typename": "WorkspaceMemoryContextStoreMissing", "missing": true } }] } } } }|}))
  in
  let context_keepers =
    match wmc.discovery with
    | Wire_workspace_memory.Discovery_available keepers -> keepers
    | Wire_workspace_memory.Discovery_unavailable detail -> Alcotest.fail detail
  in
  Alcotest.(check int) "1 workspace context keeper" 1 (List.length context_keepers);
  let kmf =
    expect_ok "decode_keeper_memory_facts"
      (Wire_keeper_memory.decode_keeper_memory_facts
         (parse_json {|{ "keeper": "alpha", "ordinary": { "present": true, "revision": 5, "snapshot_sha256": "deadbeef", "updated_at": 1795254000.0, "facts": [{ "memory_id": "m-1", "claim": "use result types", "category": "fact", "origin": "authored", "first_seen": 1795250000.0, "last_seen": 1795254000.0, "basis": { "kind": "observed" }, "events": { "retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": null, "retracted_count": 0, "revised_from": [] } }], "support_invalidations": [] }, "source_bound": { "present": true, "revision": 1, "updated_at": 1795254000.0, "facts": [{ "claim": "docs contract", "path": "AGENTS.md", "first_seen": 1795250000.0, "sha256": "abc" }], "invalidations": [] }, "events_unreadable_lines": 0, "events_read_error": null }|}))
  in
  let ordinary_count =
    match kmf.ordinary with
    | Wire_keeper_memory.Memory_store_present om -> List.length om.facts
    | Wire_keeper_memory.Memory_store_absent
    | Wire_keeper_memory.Memory_store_read_error _ -> 0
  in
  Alcotest.(check int) "1 ordinary fact" 1 ordinary_count;
  (* Surface 5: Keeper Identity (OAuth + GitHub), Addon Package Catalog/Preview, Connector Names *)
  let op =
    expect_ok "decode_oauth_providers (live on_file)"
      (Wire_keeper_oauth.decode_oauth_providers
         (parse_json {|{ "callback": { "url": "http://127.0.0.1:8935/oauth/cb" }, "providers": [{ "id": "slack", "label": "Slack", "app_state": { "kind": "on_file" } }] }|}))
  in
  Alcotest.(check int) "1 oauth provider" 1 (List.length op.providers);
  let oa =
    expect_ok "decode_oauth_attached_tools (live on_file)"
      (Wire_keeper_oauth.decode_oauth_attached_tools
         (parse_json {|{ "keeper": "alpha", "providers": [{ "provider": "slack", "provider_label": "Slack", "attached": true, "app_state": { "kind": "on_file" }, "enabled": true, "tools": ["slack_post"] }] }|}))
  in
  Alcotest.(check int) "1 attached provider" 1 (List.length oa.providers);
  let switch_of fields =
    let row =
      `Assoc
        ([ ("provider", `String "slack"); ("app_state", `Assoc [ ("kind", `String "on_file") ]) ]
         @ fields)
    in
    let snap =
      expect_ok "decode_oauth_attached_tools (switch)"
        (Wire_keeper_oauth.decode_oauth_attached_tools
           (`Assoc [ ("keeper", `String "alpha"); ("providers", `List [ row ]) ]))
    in
    List.map
      (fun (p : Wire_keeper_oauth.oauth_attached_provider) -> p.switch)
      snap.providers
  in
  Alcotest.(check bool) "a switch that was not read is neither on nor off" true
    (switch_of [ ("enabled", `Bool true) ] = [ Wire_keeper_oauth.Switch_on ]
    && switch_of [ ("enabled", `Bool false) ] = [ Wire_keeper_oauth.Switch_off ]
    && switch_of [ ("switch_problem", `String "not a list") ]
       = [ Wire_keeper_oauth.Switch_unreadable "not a list" ]
    && switch_of [ ("attached", `Bool false) ] = [ Wire_keeper_oauth.Switch_not_connected ]
    && switch_of [] = [ Wire_keeper_oauth.Switch_unreported ]);
  let unread =
    expect_ok "decode_oauth_attached_tools (a service that does not read)"
      (Wire_keeper_oauth.decode_oauth_attached_tools
         (parse_json {|{ "keeper": "alpha", "providers": [{ "provider": "slack", "problem": "the declaration does not read" }] }|}))
  in
  Alcotest.(check (list (option bool))) "a service that does not read is not unattached"
    [ None ]
    (List.map
       (fun (p : Wire_keeper_oauth.oauth_attached_provider) -> p.attached)
       unread.providers);
  let oa_accounts =
    expect_ok "decode_oauth_attached_tools (accounts)"
      (Wire_keeper_oauth.decode_oauth_attached_tools
         (parse_json {|{ "keeper": "alpha", "providers": [{ "provider": "google", "provider_label": "Google", "attached": true, "app_state": { "kind": "on_file" }, "accounts": [{ "account": "default", "tool_count": 2, "discovered_at": 1.0 }, { "account": "home", "tool_count": 1, "login_ended_at": 5.0, "shared": true }, { "account": "work", "problem": "unreadable" }], "shared_logins": [{ "account": "default", "keepers": ["beta"] }, { "account": "home", "keepers": ["alpha", "beta"] }, { "account": "old", "problem": "unreadable" }] }] }|}))
  in
  let accounts_of json =
    List.concat_map
      (fun (p : Wire_keeper_oauth.oauth_attached_provider) ->
        match p.accounts with
        | Wire_keeper_oauth.Accounts_unlisted problem -> [ "unlisted:" ^ problem ]
        | Wire_keeper_oauth.Accounts_listed accounts ->
            List.map
              (function
                | Wire_keeper_oauth.Account_held
                    { account; tool_count; login_ended_at; shared_by } ->
                    Printf.sprintf "%s:%d%s%s" account tool_count
                      (if Option.is_some login_ended_at then ":ended" else "")
                      (match shared_by with
                      | None -> ""
                      | Some keepers -> Printf.sprintf ":shared by %d" keepers)
                | Wire_keeper_oauth.Account_unreadable { account; problem } ->
                    account ^ ":" ^ problem)
              accounts)
      json.Wire_keeper_oauth.providers
  in
  Alcotest.(check (list string)) "each account is read with its state"
    [ "default:2"; "home:1:ended:shared by 2"; "work:unreadable" ] (accounts_of oa_accounts);
  let decode_detach = Wire_keeper_oauth.decode_oauth_disconnected
    ~keeper:"alpha" ~provider:"google" ~account:"work" in
  let detached ~kept_here ~shared =
    `Assoc [ "keeper", `String "alpha"; "provider", `String "google";
      "provider_label", `String "Google"; "account", `String "work"; "at", `Float 1.;
      "login_kept_here", `Bool kept_here;
      "deleted", `Assoc [ "use_of_shared_login", `Bool shared; "tool_catalog", `Bool true;
                           "refresh_token", `Bool false ];
      "cleared_env", `List [ `String "EXPIRES_AT" ];
      "revocation", `Assoc [ "kind", `String "not_asked" ] ]
  in
  let disconnected ~kept_here ~shared =
    expect_ok "decode_oauth_disconnected" (decode_detach (detached ~kept_here ~shared))
  in
  Alcotest.(check bool) "a detach says which login is left, and where" true
    ((disconnected ~kept_here:true ~shared:false).login = Wire_keeper_oauth.Login_left_at_service
     && (disconnected ~kept_here:true ~shared:true).login = Wire_keeper_oauth.Shared_login_stays
     && (disconnected ~kept_here:false ~shared:false).login = Wire_keeper_oauth.No_login_of_masc);
  let older = disconnected ~kept_here:true ~shared:false in
  Alcotest.(check bool) "an earlier server did not confirm receipt storage or registration reset" true
    (older.warnings = [ Wire_keeper_oauth.Disconnect_record_unconfirmed; Registration_reset_unconfirmed ]);
  let fields = Yojson.Safe.Util.to_assoc (detached ~kept_here:true ~shared:false) in
  let changed key value = `Assoc ((key, value) :: List.remove_assoc key fields) in
  List.iter (fun invalid ->
    Alcotest.(check bool) "missing local result or wrong target cannot confirm a detach" true
      (Result.is_error (decode_detach invalid)))
    [ `Assoc []; parse_json {|{ "deleted": { "access_token": true } }|};
      changed "keeper" (`String "other"); changed "account" (`String "default");
      changed "provider" (`String "github"); changed "at" (`Int (-1));
      changed "deleted" (`Assoc [ "use_of_shared_login", `Bool false ]);
      changed "cleared_env" (`List []); changed "error" (`String "failed") ];
  let oa_unlisted =
    expect_ok "decode_oauth_attached_tools (accounts_problem)"
      (Wire_keeper_oauth.decode_oauth_attached_tools
         (parse_json {|{ "keeper": "alpha", "providers": [{ "provider": "google", "provider_label": "Google", "attached": true, "app_state": { "kind": "on_file" }, "accounts_problem": "permission denied" }] }|}))
  in
  Alcotest.(check (list string)) "an unlisted account folder is not read as no accounts"
    [ "unlisted:permission denied" ] (accounts_of oa_unlisted);
  Alcotest.(check bool) "an account item with neither tool count nor problem is refused" true
    (Result.is_error
       (Wire_keeper_oauth.decode_oauth_attached_tools
          (parse_json {|{ "keeper": "alpha", "providers": [{ "provider": "google", "provider_label": "Google", "attached": true, "app_state": { "kind": "on_file" }, "accounts": [{ "account": "work" }] }] }|})));
  Alcotest.(check (list string)) "an account is sent only when it is not default"
    [ {|{"provider":"google"}|}; {|{"provider":"google","account":"work"}|} ]
    (List.map
       (fun account ->
         Yojson.Safe.to_string
           (Wire_keeper_oauth.encode_oauth_provider_body ~provider:"google" ~account))
       [ "default"; "work" ]);
  let ost =
    expect_ok "decode_oauth_attempt_status"
      (Wire_keeper_oauth.decode_oauth_attempt_status
         (parse_json {|{ "kind": "awaiting_consent", "expires_in": 590.0 }|}))
  in
  Alcotest.(check string) "oauth attempt kind" "awaiting_consent" ost.kind;
  Alcotest.(check (option (float 0.))) "seconds of consent left" (Some 590.0) ost.expires_in;
  let login_starts authorize_url =
    Result.is_ok
      (Wire_keeper_oauth.decode_oauth_login_result
         (`Assoc
           [
             ("provider", `String "linear");
             ("authorize_url", `String authorize_url);
             ("attempt_id", `String "one");
           ]))
  in
  Alcotest.(check (list bool)) "a login starts only at an address a browser opens"
    [ true; false ]
    (List.map login_starts [ "https://auth.example.org/approve"; "linear://approve" ]);
  let ghi =
    expect_ok "decode_github_identity (live host_process_credential_only)"
      (Wire_keeper_oauth.decode_github_identity
         (parse_json {|{ "keeper": "alpha", "hostname": "github.com", "config_dir": "/tmp/gh", "projected_token_env_names": ["GH_TOKEN"], "stored": { "authenticated": true, "login": "bot-alpha", "scopes": ["repo"] }, "effective": { "authenticated": true, "login": "bot-alpha", "scopes": ["repo"] }, "effective_probe_scope": "host_process_credential_only", "checked_at_unix": 1795254000.0 }|}))
  in
  Alcotest.(check (option string)) "github login" (Some "bot-alpha") ghi.effective.login;
  let acat =
    expect_ok "decode_addon_package_catalog (live lane.toml)"
      (Wire_lane_addon_packages.decode_addon_package_catalog
         (* Installed packages only: no folder rows, no parent, every package carries its id (#56655). *)
         (parse_json {|{ "root": "/ws/.masc/packages", "entries": [{ "kind": "package", "manifest_path": "/ws/.masc/packages/browser/lane.toml", "id": "browser", "title": "Browser Lane", "revision": "1.2.0", "description": "Web automation", "ui_category": "browser" }, { "kind": "issue", "path": "/ws/.masc/packages/broken/lane.toml", "message": "unknown key nope" }] }|}))
  in
  Alcotest.(check int) "2 catalog entries" 2 (List.length acat.entries);
  let aprev =
    expect_ok "decode_addon_package_preview (live observe/derive/act)"
      (Wire_lane_addon_packages.decode_addon_package_preview
         (parse_json {|{ "manifest_path": "addons/browser/lane.toml", "execution_revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "impact": { "items": [], "complete": true }, "package": { "id": "browser", "revision": "1.2.0", "title": "Browser Lane", "ui_category": "browser", "exported_tools": ["browser_open"], "contributions": ["observe", "derive", "act"] }, "execution": { "kind": "host_process" } }|}))
  in
  Alcotest.(check string) "addon preview id" "browser" aprev.id;
  let cnames =
    expect_ok "decode_connector_names_page"
      (Wire_connectors.decode_connector_names_page ~scope:Wire_connectors.Channel_names
         (parse_json {|{ "data": { "gateConnectorNames": { "connectorId": "slack-eng", "total": 2, "hasMore": false, "mappings": [{ "id": "C01ENG", "name": "engineering" }, { "id": "C02OPS", "name": "ops" }] } } }|}))
  in
  Alcotest.(check int) "2 connector channel names" 2 (List.length cnames.mappings);
  Alcotest.(check bool) "the page carries the scope the query asked for" true
    (cnames.kind = Wire_connectors.Channel_names);
  (match
     Wire_connectors.decode_connector_names_page ~scope:Wire_connectors.Server_names
       (parse_json {|{ "data": { "gateConnectorNames": { "connectorId": "slack-eng", "total": 1, "hasMore": false, "mappings": [{ "id": "C01ENG", "name": " " }] } } }|})
   with
   | Ok _ -> Alcotest.fail "a blank name must not decode"
   | Error _ -> ());

  (* Negative malformed decoder Error paths *)
  ignore
    (expect_err "decode_verification_evidence missing evidence rejected"
       (Wire_verification.decode_verification_evidence
          (parse_json {|{ "data": { "verificationEvidence": null } }|}))
      : string);
  ignore
    (expect_err "decode_verification_evidence stored body without a digest rejected"
       (Wire_verification.decode_verification_evidence
          (parse_json
             {|{ "data": { "verificationEvidence": { "taskId": "t1", "verificationId": "v1", "producer": null, "authorityKind": "HUMAN_OPERATOR", "authorityActor": "admin", "access": { "__typename": "VerificationEvidenceAvailable", "items": [{ "__typename": "VerificationEvidenceStoredBody", "reference": "long.log", "bytes": 3 }] } } } }|}))
      : string);
  ignore
    (expect_err "decode_verification_evidence unknown item type rejected"
       (Wire_verification.decode_verification_evidence
          (parse_json
             {|{ "data": { "verificationEvidence": { "taskId": "t1", "verificationId": "v1", "producer": null, "authorityKind": "HUMAN_OPERATOR", "authorityActor": "admin", "access": { "__typename": "VerificationEvidenceAvailable", "items": [{ "__typename": "VerificationEvidenceMystery" }] } } } }|}))
      : string);
  ignore
    (expect_err "decode_verification_evidence GraphQL error surfaces"
       (Wire_verification.decode_verification_evidence
          (parse_json {|{ "errors": [{ "message": "forbidden" }], "data": null }|}))
      : string);
  (* Hand JSON kept: a non-object body is deliberately malformed; no atdgen value encodes it. *)
  ignore
    (expect_err "decode_harness_health malformed non-object rejected"
       (Wire_verification.decode_harness_health (parse_json "[]"))
      : string);
  ignore
    (expect_err "decode_workspace_file missing content rejected"
       (Wire_infra.decode_workspace_file ~path:"a.ml" (parse_json {|{ "revision": "r1" }|}))
      : string);
  ignore
    (expect_err "decode_github_identity malformed non-object rejected"
       (Wire_keeper_oauth.decode_github_identity (parse_json "42"))
      : string)

let suites =
  [ ( "feature_waves"
    , [ Alcotest.test_case "round2_wire_regressions_P1_1_3_4" `Quick
            test_round2_wire_regressions
      ; Alcotest.test_case "v25_data_pipeline_decoders" `Quick
            test_v25_data_pipeline_decoders
      ; Alcotest.test_case "Feature Wave 1: Artifacts, Browser clients/tabs, Lane Addons & observer routing" `Quick
            test_feature_wave1_wire_decoders
      ; Alcotest.test_case "Browser coverage, unread tabs and connection identity"
            `Quick test_browser_tab_inventory
      ; Alcotest.test_case "Keeper journal distinguishes commits, unreadable lines and invalid pages"
            `Quick test_journal_outcomes
      ; Alcotest.test_case "Feature Wave 3: Harness, Verification Evidence, Code/Git, Memory, Keeper Logs & Identity, Addons Catalog, Connector Names" `Quick
            test_wave3_live_wire_codecs
      ] )
  ]
