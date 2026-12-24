open Masc_tui_core
open Masc_tui_protocol
open Test_protocol_net_fixture

(* 5. Runtime reads: $0 Sub/$0 Exhausted/? Unreported, real paths, browser-lane, clients *)
let test_wire_runtime () =
  Alcotest.(check bool) "efficiency read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_keeper_efficiency.keeper_efficiency_path);
  Alcotest.(check string) "browser lane path"
    "/api/v1/dashboard/browser-lane/clients" Wire_browser_lane.browser_lane_path;
  let usage_json =
    parse_json
      {|{ "data": { "runtimeAccounts": [
          {
            "label": "account", "scopeId": "codex-pro",
            "credentialSource": { "__typename": "RuntimeAccountCredentialProviderRow", "provider": "openai" },
            "runtimeIds": [], "credentialState": "CONFIGURED",
            "providers": [ { "providerId": "openai", "displayName": "OpenAI Codex" } ],
            "usage": { "__typename": "RuntimeAccountUsageReported", "windows": [
              { "limitId": "5h", "window": { "__typename": "UsageWindowKindNamed", "name": "FIVE_HOUR" },
                "role": "GATES_MODEL_CALLS", "source": "CODEX_ACCOUNT_RATE_LIMITS_READ",
                "utilization": { "__typename": "UsageUtilizationPercent", "percent": 34 },
                "resetsAt": 1795260000.0, "observedAt": 1795252000.0 } ] },
            "standing": null
          },
          {
            "label": "account", "scopeId": "openrouter-empty",
            "credentialSource": { "__typename": "RuntimeAccountCredentialProviderRow", "provider": "openrouter" },
            "runtimeIds": [], "credentialState": "CONFIGURED",
            "providers": [ { "providerId": "openrouter", "displayName": "OpenRouter" } ],
            "usage": { "__typename": "RuntimeAccountUsageReported", "windows": [
              { "limitId": "credits", "window": { "__typename": "UsageWindowKindLabel", "label": "balance", "limit": null },
                "role": "GATES_MODEL_CALLS", "source": "OPENROUTER_CREDITS_READ",
                "utilization": { "__typename": "UsageUtilizationCreditBalance", "currency": "USD", "total": 50.0, "remaining": 0.0 },
                "resetsAt": null, "observedAt": 1795252000.0 } ] },
            "standing": null
          },
          {
            "label": "account", "scopeId": "local-ollama",
            "credentialSource": { "__typename": "RuntimeAccountCredentialProviderRow", "provider": "ollama" },
            "runtimeIds": [], "credentialState": "NOT_REQUIRED",
            "providers": [ { "providerId": "ollama", "displayName": "Ollama" } ],
            "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1795200000.0 },
            "standing": null
          }
        ] } }|}
  in
  let u = expect_ok "provider usage windows" (Wire_account_usage.decode_provider_usage_windows usage_json) in
  (match u.accounts with
  | [ sub; exh; unrep ] ->
      Alcotest.(check string) "$0 Sub" "$0 Sub" (Format_val.format_cost sub.cost_state ~lang:Say.Lang_en);
      Alcotest.(check string) "$0 Exhausted" "$0 Exhausted" (Format_val.format_cost exh.cost_state ~lang:Say.Lang_en);
      Alcotest.(check string) "? Unreported" "? Unreported" (Format_val.format_cost unrep.cost_state ~lang:Say.Lang_en)
  | _ -> Alcotest.fail "expected 3 usage accounts");
  (* Real /api/v1/dashboard/browser-lane/clients & GraphQL Query.mcpClients *)
  let bl =
    expect_ok "browser lane"
      (Wire_browser_lane.decode_browser_lane
         (parse_json
            {|{
              "ok": true,
              "data": {
                "clients": [{ "clientId": "chrome-1" }],
                "inventoryIssues": [],
                "inventoryComplete": true,
                "automatic": { "browse": { "ok": true, "data": {} } }
              }
            }|}))
  in
  Alcotest.(check bool) "browser available" true bl.available;
  Alcotest.(check int) "browser client count" 1 bl.client_count;
  Alcotest.(check bool)
    "mcp_clients_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_mcp_clients.mcp_clients_path);
  (* Normal mcpClients replies are typed [Mcp_clients_graphql_t.query_root]
     values encoded with [atdgen] inside the GraphQL [data] envelope. *)
  let mcp_clients_reply (root : Mcp_clients_graphql_t.query_root) =
    `Assoc
      [
        ( "data",
          Yojson.Safe.from_string (Mcp_clients_graphql_j.string_of_query_root root)
        );
      ]
  in
  let snap =
    expect_ok "graphql mcpClients"
      (Wire_mcp_clients.decode_mcp_clients
         (mcp_clients_reply
            Mcp_clients_graphql_t.
              {
                mcp_clients =
                  {
                    read_failures = [];
                    clients =
                      [
                        {
                          name = "claude-desktop";
                          agent_type = "mcp_client";
                          keeper_name = None;
                          keeper_id = None;
                          status = ACTIVE;
                          current_task = None;
                          session_bound_at = Some "2026-11-21T18:00:00Z";
                          last_seen = Some "2026-11-21T18:04:00Z";
                          capabilities = [ "tools" ];
                        };
                      ];
                  };
              }))
  in
  Alcotest.(check (list string)) "no readFailures" [] snap.read_failures;
  let first_client = List.hd snap.clients in
  Alcotest.(check string) "client name" "claude-desktop" first_client.name;
  Alcotest.(check string) "client status" "active" first_client.status;
  let partial_snap =
    expect_ok "graphql mcpClients partial readFailures"
      (Wire_mcp_clients.decode_mcp_clients
         (mcp_clients_reply
            Mcp_clients_graphql_t.
              {
                mcp_clients =
                  {
                    read_failures = [ "  keeper_registry: timeout  "; ""; "   " ];
                    clients = [];
                  };
              }))
  in
  Alcotest.(check int) "partial empty clients" 0
    (List.length partial_snap.clients);
  Alcotest.(check (list string)) "readFailures trimmed and non-blank"
    [ "keeper_registry: timeout" ] partial_snap.read_failures;
  (* Hand JSON kept: an errors-only envelope has no [data], so there is no query_root to encode. *)
  (match
     Wire_mcp_clients.decode_mcp_clients
       (parse_json {|{ "errors": [{ "message": "forbidden" }] }|})
   with
   | Error msg -> Alcotest.(check string) "graphql error message" "forbidden" msg
   | Ok _ -> Alcotest.fail "expected GraphQL errors envelope to fail closed");
  (* Hand JSON kept: lastSeen is deliberately not a timestamp, the malformed input under test. *)
  (match
     Wire_mcp_clients.decode_mcp_clients
       (parse_json
          {|{
            "data": {
              "mcpClients": {
                "readFailures": [],
                "clients": [{
                  "name": "bad-ts",
                  "agentType": "mcp",
                  "keeperName": null,
                  "keeperId": null,
                  "status": "ACTIVE",
                  "currentTask": null,
                  "sessionBoundAt": null,
                  "lastSeen": "not-a-timestamp",
                  "capabilities": []
                }]
              }
            }
          }|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "expected malformed lastSeen timestamp to fail closed")

(* 6. Wire_infra: GraphQL Query.sandboxes & Query.keeperSandbox *)
let test_wire_infra () =
  Alcotest.(check bool) "infra_sandboxes_path uses GraphQL GET" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_infra.infra_sandboxes_path
    && String.length Wire_infra.infra_sandboxes_path <= 7500);
  let keeper_path = Wire_infra.infra_sandbox_keeper_path ~keeper:"dock-1" in
  Alcotest.(check bool) "infra_sandbox_keeper_path uses GraphQL GET" true
    (String.starts_with ~prefix:"/graphql?query=" keeper_path
    && String.length keeper_path <= 7500);
  let sandboxes_json =
    parse_json
      {|{
        "data": {
          "sandboxes": {
            "__typename": "SandboxFleetSnapshot",
            "probeState": { "kind": "WARMING", "measuredAtUnix": 1795252085.10, "error": null },
            "summary": {
              "microvmDeclared": 1, "microvmRunning": 1, "microvmSocketsPresent": 1,
              "microvmShimMismatch": 0, "sshPools": 1, "sshKeepers": 1,
              "sshUnboundKeepers": 1, "sshActiveSessions": null, "sshMaxSessions": 8,
              "dockerKeepers": 1
            },
            "microvmGuests": [
              {
                "keeper": "music-sensei",
                "backend": "apple_container",
                "guestName": "masc-music-sensei",
                "presence": "PRESENT",
                "agentSocket": { "__typename": "SandboxSocketPresent", "pathBasename": "agent.sock" },
                "shimParity": { "__typename": "SandboxShimMatched", "buildIdentity": "84bc6b04" },
                "networkMode": "POLICY",
                "guestSize": { "cpus": null, "memoryMib": 2048 },
                "volume": { "__typename": "SandboxWorkVolumeDeclared", "name": "masc-vol-music-sensei" },
                "toolMetrics24h": {
                  "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                  "stats": {
                    "callCount": 1842, "failureCount": 27, "deferredCount": 3, "failureUnclassifiedCount": 0,
                    "p50Ms": 120.0, "p95Ms": 4120.0, "maxMs": 9000.0,
                    "failureClasses": {"dependencyUnavailable": 19, "runtimeFailure": 3, "policyRejection": 4, "workflowRejection": 1, "operatorCancelled": 0}
                  }
                }
              }
            ],
            "sshPools": [
              {
                "poolName": "masc-ssh-review-team",
                "host": "127.0.0.1", "port": 22268,
                "unixUser": "ops-user", "remoteRoot": "/srv", "privateHome": true,
                "maxSessions": 8, "activeSessions": null,
                "reachability": { "__typename": "SandboxSshProbePending", "pending": true },
                "accounts": [
                  { "unixUser": "ops-user", "activeSessions": null, "maxSessions": 8, "keepers": ["code-reviewer"] }
                ],
                "keeperSessions": [
                  {
                    "keeper": "code-reviewer", "lastDispatch": null,
                    "toolMetrics24h": {
                      "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                      "stats": {
                        "callCount": 100, "failureCount": 1, "deferredCount": 3, "failureUnclassifiedCount": 0,
                        "p50Ms": 120.0, "p95Ms": 500.0, "maxMs": 9000.0,
                        "failureClasses": {"dependencyUnavailable": 0, "runtimeFailure": 1, "policyRejection": 0, "workflowRejection": 0, "operatorCancelled": 0}
                      }
                    }
                  }
                ],
                "toolMetrics24h": {
                  "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                  "stats": {
                    "callCount": 100, "failureCount": 1, "deferredCount": 3, "failureUnclassifiedCount": 0,
                    "p50Ms": 120.0, "p95Ms": 500.0, "maxMs": 9000.0,
                    "failureClasses": {"dependencyUnavailable": 0, "runtimeFailure": 1, "policyRejection": 0, "workflowRejection": 0, "operatorCancelled": 0}
                  }
                }
              }
            ],
            "sshUnboundKeepers": [
              {
                "keeper": "drifter", "backend": "remote_ssh", "bindingState": "UNBOUND", "remoteEndpoint": null,
                "toolMetrics24h": { "__typename": "SandboxToolUnobserved", "reason": "CALLER_OMITTED" }
              }
            ],
            "dockerKeepers": [
              {
                "keeper": "dock-1", "backend": "docker", "networkMode": "NONE",
                "toolMetrics24h": {
                  "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
                  "stats": {
                    "callCount": 0, "failureCount": 0, "deferredCount": 0, "failureUnclassifiedCount": 0,
                    "p50Ms": null, "p95Ms": null, "maxMs": null,
                    "failureClasses": {"dependencyUnavailable": 0, "runtimeFailure": 0, "policyRejection": 0, "workflowRejection": 0, "operatorCancelled": 0}
                  }
                }
              }
            ],
            "volumeGcReportJson": null,
            "hostStorageJson": "{\"free_mib\":50000}",
            "toolMetrics24h": {
              "__typename": "SandboxToolMeasurement", "coverage": "ALL_RECORDED",
              "stats": {
                "callCount": 1942, "failureCount": 28, "deferredCount": 3, "failureUnclassifiedCount": 0,
                "p50Ms": 120.0, "p95Ms": 4120.0, "maxMs": 9000.0,
                "failureClasses": {"dependencyUnavailable": 19, "runtimeFailure": 4, "policyRejection": 4, "workflowRejection": 1, "operatorCancelled": 0}
              }
            },
            "unobservedReasons": [{ "scope": "remote_ssh_sessions", "reason": "ssh_active_sessions_unreported" }]
          },
          "keeperCleanup": {
            "pass": {
              "stillRunning": ["slow"],
              "unreadable": [{ "keeper": "broken", "reason": "toml: line 3" }]
            },
            "results": [
              {
                "keeper": "drifter", "step": "REMOTE_WORKSPACE", "outcome": "FAILED",
                "reason": "ssh: timeout", "needsLook": true, "removed": null, "notRemoved": null,
                "finishedAt": 10.5
              },
              {
                "keeper": "dock-1", "step": "GUEST_BUILDS", "outcome": "RECLAIMED",
                "reason": null, "needsLook": false, "removed": 2, "notRemoved": 0,
                "finishedAt": 11.0
              }
            ]
          }
        }
      }|}
  in
  let sb = expect_ok "sandboxes" (Wire_infra.decode_sandboxes_snapshot ~observed_at:t0 sandboxes_json) in
  Alcotest.(check bool) "ssh_active_sessions null -> Unreported" true
    (Observed.equal Int.equal sb.ssh_active_sessions Observed.unreported);
  let pool = List.hd sb.ssh_pools in
  Alcotest.(check bool) "pool active_sessions null -> Unreported" true
    (Observed.equal Int.equal pool.active_sessions Observed.unreported);
  Alcotest.(check bool) "account active_sessions null -> Unreported" true
    (Observed.equal Int.equal (List.hd pool.accounts).active_sessions
       Observed.unreported);
  Alcotest.(check int) "1 unobserved reason object" 1 (List.length sb.unobserved_reasons);
  (match (List.hd sb.ssh_unbound_keepers).metrics_24h with
  | Wire_infra.Tools_unobserved Caller_omitted -> ()
  | _ -> Alcotest.fail "omitted caller became a measurement");
  let idle = (List.hd sb.docker_keepers).metrics_24h in
  (match idle with
  | Wire_infra.Tools_measured ({ calls = 0; _ } as m) ->
    Alcotest.(check bool) "an attributed-only zero remains uncertain" true
      (Wire_infra.tool_metrics_need_notice (Tools_measured { m with coverage = Attributed_only }))
  | _ -> Alcotest.fail "idle caller was lost");
  Alcotest.(check bool) "a measured idle caller needs no notice" false
    (Wire_infra.tool_metrics_need_notice idle);
  Alcotest.(check bool) "a read failure needs attention" true
    (Wire_infra.tool_metrics_need_notice (Tools_unobserved Read_failed));
  (match sb.cleanup with
   | { cleanup_pass =
         Some
           { cleanup_still_running = [ "slow" ]
           ; cleanup_unreadable = [ { cu_keeper = "broken"; cu_reason = "toml: line 3" } ] }
     ; cleanup_results =
         [ { cr_keeper = "drifter"; cr_step = Cs_remote_workspace; cr_outcome = Co_failed
           ; cr_reason = Some "ssh: timeout"; cr_needs_look = true; cr_removed = None; _ }
         ; { cr_keeper = "dock-1"; cr_step = Cs_guest_builds; cr_outcome = Co_reclaimed
           ; cr_reason = None; cr_needs_look = false; cr_removed = Some 2; _ } ] } -> ()
   | _ -> Alcotest.fail "the storage cleanup was not read with the fleet");
  let guest = List.hd sb.microvm_guests in
  Alcotest.(check bool) "network_mode policy" true (guest.network_mode = Wire_infra.Net_policy);
  Alcotest.(check bool) "nullable cpus -> Absent" true
    (Observed.equal Int.equal guest.cpus Observed.absent);
  Alcotest.(check bool) "observed failures need attention" true
    (Wire_infra.tool_metrics_need_notice guest.metrics_24h);
  (match guest.metrics_24h with
   | Wire_infra.Tools_measured m ->
       Alcotest.(check int) "deferred" 3 m.deferred;
       Alcotest.(check int) "failure_classes dependency_unavailable" 19
         m.failure_classes.dependency_unavailable
   | Tools_unobserved _ -> Alcotest.fail "guest measurements were lost");
  (match
     expect_ok "sandboxes pending"
       (Wire_infra.decode_sandboxes_fleet_read ~observed_at:t0
          (parse_json
             {|{"data":{"sandboxes":{"__typename":"SandboxFleetPending","pending":true},"keeperCleanup":{"pass":null,"results":[]}}}|}))
   with
  | Wire_infra.Sandboxes_fleet_pending -> ()
  | Wire_infra.Sandboxes_fleet_ready _ | Wire_infra.Sandboxes_fleet_unavailable _ ->
      Alcotest.fail "expected Sandboxes_fleet_pending");
  (match
     expect_ok "sandboxes unavailable"
       (Wire_infra.decode_sandboxes_fleet_read ~observed_at:t0
          (parse_json
             {|{"data":{"sandboxes":{"__typename":"SandboxFleetUnavailable","message":"probe failed"},"keeperCleanup":{"pass":null,"results":[]}}}|}))
   with
  | Wire_infra.Sandboxes_fleet_unavailable { message = "probe failed" } -> ()
  | Wire_infra.Sandboxes_fleet_pending | Wire_infra.Sandboxes_fleet_ready _
  | Wire_infra.Sandboxes_fleet_unavailable _ ->
      Alcotest.fail "expected Sandboxes_fleet_unavailable");
  (* Query.keeperSandbox *)
  let per_keeper =
    expect_ok "keeper sandbox detail"
      (Wire_infra.decode_keeper_sandbox ~observed_at:t0
         (parse_json
            {|{
              "data": {
                "keeperSandbox": {
                  "__typename": "KeeperSandboxFound",
                  "keeper": "dock-1",
                  "probeState": { "kind": "FRESH", "measuredAtUnix": 1795252090.0, "error": null },
                  "sandbox": {
                    "__typename": "SandboxDockerKeeper",
                    "keeper": "dock-1",
                    "backend": "docker",
                    "networkMode": "NONE",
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
            }|}))
  in
  (match per_keeper.sandbox with
  | Wire_infra.Sandbox_docker { keeper = "dock-1"; network_mode = Wire_infra.Net_none; _ } -> ()
  | Wire_infra.Sandbox_microvm _ | Wire_infra.Sandbox_ssh_keeper _
  | Wire_infra.Sandbox_ssh_unbound _ | Wire_infra.Sandbox_docker _ ->
      Alcotest.fail "expected Sandbox_docker");
  (match
     expect_ok "keeper sandbox not found"
       (Wire_infra.decode_keeper_sandbox_read ~observed_at:t0
          (parse_json
             {|{"data":{"keeperSandbox":{"__typename":"KeeperSandboxNotFound","keeper":"ghost","message":"not found"}}}|}))
   with
  | Wire_infra.Keeper_sandbox_not_found { keeper = "ghost"; _ } -> ()
  | Wire_infra.Keeper_sandbox_found _ | Wire_infra.Keeper_sandbox_pending _
  | Wire_infra.Keeper_sandbox_not_found _ | Wire_infra.Keeper_sandbox_invalid_name _
  | Wire_infra.Keeper_sandbox_unavailable _ ->
      Alcotest.fail "expected Keeper_sandbox_not_found")

(* A quota window that still has room plus a $0 credit window is a live
   subscription ($0 Sub). Credit alone, or a spent quota window, is exhausted. *)
let test_account_cost_state_credit_and_quota () =
  let window utilization =
    {
      Wire_account_usage.limit_id = None;
      source = None;
      kind = Wire_account_usage.Window_five_hour;
      role = Wire_account_usage.Role_gates_model_calls;
      utilization;
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  let credit_zero =
    window
      (Wire_account_usage.Util_credit_balance
         { currency = "USD"; total = Some 10.0; remaining = 0.0 })
  in
  let cost windows =
    Format_val.format_cost
      (Wire_account_usage.classify_account_cost_state
         (Wire_account_usage.Account_reported windows))
      ~lang:Say.Lang_en
  in
  Alcotest.(check string) "7 percent used quota + $0 credit" "$0 Sub"
    (cost [ window (Wire_account_usage.Util_percent 7); credit_zero ]);
  Alcotest.(check string) "fraction 0.07 quota + $0 credit" "$0 Sub"
    (cost [ window (Wire_account_usage.Util_fraction 0.07); credit_zero ]);
  Alcotest.(check string) "unlimited quota + $0 credit" "$0 Sub"
    (cost [ window Wire_account_usage.Util_credit_unlimited; credit_zero ]);
  Alcotest.(check string) "$0 credit alone" "$0 Exhausted" (cost [ credit_zero ]);
  Alcotest.(check string) "100 percent used quota + $0 credit" "$0 Exhausted"
    (cost [ window (Wire_account_usage.Util_percent 100); credit_zero ]);
  Alcotest.(check string) "fraction 1.0 quota + $0 credit" "$0 Exhausted"
    (cost [ window (Wire_account_usage.Util_fraction 1.0); credit_zero ]);
  Alcotest.(check string) "NaN fraction quota + $0 credit" "$0 Exhausted"
    (cost [ window (Wire_account_usage.Util_fraction Float.nan); credit_zero ]);
  (* Multi-currency balance: positive CNY beats $0 USD; USD preferred when both positive *)
  let credit_cny =
    window
      (Wire_account_usage.Util_credit_balance
         { currency = "CNY"; total = None; remaining = 50.0 })
  in
  let credit_usd =
    window
      (Wire_account_usage.Util_credit_balance
         { currency = "USD"; total = None; remaining = 10.0 })
  in
  Alcotest.(check string) "DeepSeek $0 USD + CNY 50 -> CNY 50.00" "CNY 50.00"
    (cost [ credit_zero; credit_cny ]);
  Alcotest.(check string) "DeepSeek CNY 50 + USD 10 -> $10.00" "$10.00"
    (cost [ credit_cny; credit_usd ]);
  (* Spent 5h plan window overridden by positive credit or active overage *)
  Alcotest.(check string) "100% 5h + positive USD credit -> credit balance"
    "$10.00" (cost [ window (Wire_account_usage.Util_percent 100); credit_usd ]);
  Alcotest.(check string) "100% 5h + overage in_use -> Overage active"
    "Overage active"
    (cost
       [
         window (Wire_account_usage.Util_percent 100);
         window (Wire_account_usage.Util_credit_overage { in_use = true });
       ]);
  (* OpenRouter $0 credit + counts_other_use free_model_daily_requests stays $0 Exhausted *)
  let other_use_free =
    {
      Wire_account_usage.limit_id = Some "free_model_daily_requests";
      source = None;
      kind = Wire_account_usage.Window_provider_label "free_model_daily_requests";
      role = Wire_account_usage.Role_counts_other_use;
      utilization = Wire_account_usage.Util_fraction 0.1;
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  Alcotest.(check string) "$0 credit + counts_other_use -> $0 Exhausted"
    "$0 Exhausted" (cost [ credit_zero; other_use_free ]);
  (* Kimi 5h 100% + display-only booster credit stays Subscription_zero (saturated), NOT Credit_amount *)
  let kimi_booster =
    {
      Wire_account_usage.limit_id = None;
      source = None;
      kind = Wire_account_usage.Window_provider_label "booster credit balance";
      role = Wire_account_usage.Role_display_only_credit;
      utilization =
        Wire_account_usage.Util_credit_balance
          { currency = "CNY"; total = Some 100.0; remaining = 50.0 };
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  Alcotest.(check string) "Kimi 100% 5h + display-only booster -> $0 Sub (not CNY 50)"
    "$0 Sub" (cost [ window (Wire_account_usage.Util_percent 100); kimi_booster ]);
  Alcotest.(check string) "Role_display_only_credit classification is label-independent"
    "$0 Sub"
    (cost
       [
         window (Wire_account_usage.Util_percent 100);
         { kimi_booster with kind = Wire_account_usage.Window_provider_label "renamed promo wallet" };
       ]);
  Alcotest.(check string) "Role_counts_other_use is not demoted by booster label text"
    "CNY 50.00"
    (cost
       [
         window (Wire_account_usage.Util_percent 100);
         { kimi_booster with role = Wire_account_usage.Role_counts_other_use };
       ]);
  (* Claude 5h 0%, 7d 100% + overage ready -> Overage ready *)
  let win_7d_spent =
    {
      Wire_account_usage.limit_id = Some "7d";
      source = None;
      kind = Wire_account_usage.Window_seven_day;
      role = Wire_account_usage.Role_gates_model_calls;
      utilization = Wire_account_usage.Util_percent 100;
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  Alcotest.(check string) "5h 0% + 7d 100% + overage ready -> Overage ready"
    "Overage ready"
    (cost
       [
         window (Wire_account_usage.Util_percent 0);
         win_7d_spent;
         window (Wire_account_usage.Util_credit_overage { in_use = false });
       ]);
  (* Ollama Cloud credit plan: included $12 + purchased $5 -> $17.00 *)
  let ollama_inc =
    window
      (Wire_account_usage.Util_credit_balance
         { currency = "USD"; total = Some 20.0; remaining = 12.0 })
  in
  let ollama_pur =
    window
      (Wire_account_usage.Util_credit_balance
         { currency = "USD"; total = None; remaining = 5.0 })
  in
  Alcotest.(check string) "Ollama included $12 + purchased $5 -> $17.00" "$17.00"
    (cost [ ollama_inc; ollama_pur ]);
  (* OpenRouter org $50 + tighter /key cap $2/$10 ($8 remaining) -> $8.00 *)
  let or_org =
    window
      (Wire_account_usage.Util_credit_balance
         { currency = "USD"; total = Some 100.0; remaining = 50.0 })
  in
  let or_key_cap =
    window (Wire_account_usage.Util_usd { used = 2.0; limit = Some 10.0 })
  in
  Alcotest.(check string) "OpenRouter org $50 + key cap $8 rem -> $8.00" "$8.00"
    (cost [ or_org; or_key_cap ]);
  Alcotest.(check string) "OpenRouter key cap $2/$10 alone -> $8.00" "$8.00"
    (cost [ or_key_cap ]);
  (* Elapsed reset windows stop claiming stale exhaustion once resets_at <= now_unix. *)
  let cost_at ~now_unix windows =
    Format_val.format_cost
      (Wire_account_usage.classify_account_cost_state ~now_unix
         (Wire_account_usage.Account_reported windows))
      ~lang:Say.Lang_en
  in
  let expired_usd_cap =
    {
      (window (Wire_account_usage.Util_usd { used = 10.0; limit = Some 10.0 })) with
      observed_at_unix = 1000.0;
      resets_at_unix = Some 2000.0;
    }
  in
  Alcotest.(check string) "spent USD cap before reset is exhausted" "$0 Exhausted"
    (cost_at ~now_unix:1500.0 [ expired_usd_cap ]);
  Alcotest.(check string) "spent USD cap past reset becomes unreported"
    "? Unreported"
    (cost_at ~now_unix:2500.0 [ expired_usd_cap ]);
  let expired_spent_plan =
    {
      (window (Wire_account_usage.Util_percent 100)) with
      observed_at_unix = 1000.0;
      resets_at_unix = Some 2000.0;
    }
  in
  Alcotest.(check string) "spent plan + $0 credit before reset is exhausted"
    "$0 Exhausted"
    (cost_at ~now_unix:1500.0 [ expired_spent_plan; credit_zero ]);
  Alcotest.(check string) "spent plan + $0 credit past reset recovers to $0 Sub"
    "$0 Sub"
    (cost_at ~now_unix:2500.0 [ expired_spent_plan; credit_zero ]);
  (* An Ollama Cloud credit plan: the included credit resets with the period,
     the purchased credit never does. *)
  let included ~remaining =
    {
      (window
         (Wire_account_usage.Util_credit_balance
            { currency = "USD"; total = Some 20.0; remaining }))
      with
      observed_at_unix = 1000.0;
      resets_at_unix = Some 2000.0;
    }
  in
  Alcotest.(check string) "included credit before its reset is the amount left"
    "$12.00"
    (cost_at ~now_unix:1500.0 [ included ~remaining:12.0; credit_zero ]);
  Alcotest.(check string) "spent included credit before its reset is exhausted"
    "$0 Exhausted"
    (cost_at ~now_unix:1500.0 [ included ~remaining:0.0; credit_zero ]);
  List.iter
    (fun remaining ->
      Alcotest.(check string)
        (Printf.sprintf "included credit $%.0f past its reset is a refilled plan"
           remaining)
        "$0 Sub"
        (cost_at ~now_unix:2500.0 [ included ~remaining; credit_zero ]))
    [ 0.0; 12.0 ];
  Alcotest.(check string) "purchased credit outlives the included credit's reset"
    "$5.00"
    (cost_at ~now_unix:2500.0 [ included ~remaining:12.0; ollama_pur ]);
  let ag_spent_future =
    {
      (window (Wire_account_usage.Util_percent 100)) with
      source = Some Wire_account_usage.Antigravity_usage;
      observed_at_unix = 1000.0;
      resets_at_unix = Some 3000.0;
    }
  in
  let ag_open_elapsed =
    {
      (window (Wire_account_usage.Util_percent 20)) with
      source = Some Wire_account_usage.Antigravity_usage;
      observed_at_unix = 1000.0;
      resets_at_unix = Some 2000.0;
    }
  in
  Alcotest.(check string)
    "Antigravity mixed future-spent + elapsed-open stays $0 Sub" "$0 Sub"
    (cost_at ~now_unix:2500.0 [ ag_spent_future; ag_open_elapsed; credit_zero ]);
  (* Credential_state wire decoding (real server schema + strict unknown rejection) *)
  let decoded =
    expect_ok "decode_provider_usage_windows credential_state & credit_overage"
      (Wire_account_usage.decode_provider_usage_windows
         (parse_json
            {|{ "data": { "runtimeAccounts": [
                {
                  "label": "provider:openai",
                  "scopeId": "openai",
                  "credentialSource": { "__typename": "RuntimeAccountCredentialEnv", "name": "OPENAI_API_KEY" },
                  "runtimeIds": ["openai.gpt5"],
                  "credentialState": "CONFIGURED",
                  "providers": [{ "providerId": "openai", "displayName": "OpenAI" }],
                  "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1700000000.0 },
                  "standing": { "state": "VERIFIED", "cause": null, "until": null }
                },
                {
                  "label": "provider:xai",
                  "scopeId": "xai",
                  "credentialSource": { "__typename": "RuntimeAccountCredentialFile", "path": "/srv/masc/keys/xai.key" },
                  "runtimeIds": [],
                  "credentialState": "MISSING",
                  "providers": [{ "providerId": "xai", "displayName": "xAI" }],
                  "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1700000000.0 },
                  "standing": null
                },
                {
                  "label": "provider:claude_code",
                  "scopeId": "claude_code",
                  "credentialSource": { "__typename": "RuntimeAccountCredentialOfficialClientHome", "client": "claude_code", "home": "/home/op/.claude" },
                  "runtimeIds": ["claude_code.sonnet", "claude_code.opus"],
                  "credentialState": "CLIENT_MANAGED",
                  "providers": [{ "providerId": "claude_code", "displayName": "Claude Code" }],
                  "usage": { "__typename": "RuntimeAccountUsageReported", "windows": [
                    {
                      "limitId": null,
                      "window": { "__typename": "UsageWindowKindNamed", "name": "FIVE_HOUR" },
                      "role": "GATES_MODEL_CALLS",
                      "source": "CLAUDE_CODE_RATE_LIMIT_EVENT",
                      "utilization": { "__typename": "UsageUtilizationPercent", "percent": 100 },
                      "resetsAt": null,
                      "observedAt": 1700000100.0
                    },
                    {
                      "limitId": "extra_usage",
                      "window": { "__typename": "UsageWindowKindLabel", "label": "extra_usage", "limit": null },
                      "role": "COUNTS_OTHER_USE",
                      "source": "CLAUDE_CODE_RATE_LIMIT_EVENT",
                      "utilization": { "__typename": "UsageUtilizationCreditOverage", "inUse": true },
                      "resetsAt": null,
                      "observedAt": 1700000100.0
                    } ] },
                  "standing": { "state": "DEFERRED", "cause": "WINDOW", "until": { "at": 1700018000.0, "by": "PROVIDER" } }
                }
              ] } }|}))
  in
  Alcotest.(check int) "decoded 3 accounts" 3 (List.length decoded.accounts);
  let a0 = List.nth decoded.accounts 0 in
  let a1 = List.nth decoded.accounts 1 in
  let a2 = List.nth decoded.accounts 2 in
  Alcotest.(check bool) "openai credential_state = configured" true
    (a0.credential_state = Some Wire_account_usage.Credential_configured);
  Alcotest.(check bool) "xai credential_state = missing" true
    (a1.credential_state = Some Wire_account_usage.Credential_missing);
  Alcotest.(check bool) "claude_code credential_state = client_managed" true
    (a2.credential_state = Some Wire_account_usage.Credential_client_managed);
  Alcotest.(check string) "claude_code 100% + overage cost_state"
    "Overage active" (Format_val.format_cost a2.cost_state ~lang:Say.Lang_en);
  (* Each account names where its credential lives and which runtimes use
     it. *)
  Alcotest.(check bool) "openai names its environment variable" true
    (a0.credential_source = Wire_account_usage.Source_env "OPENAI_API_KEY");
  Alcotest.(check bool) "xai names its key file" true
    (a1.credential_source = Wire_account_usage.Source_file "/srv/masc/keys/xai.key");
  Alcotest.(check bool) "claude_code names its client home" true
    (a2.credential_source
     = Wire_account_usage.Source_official_client_home
         { client = "claude_code"; home = "/home/op/.claude" });
  Alcotest.(check (list string)) "claude_code lists the runtimes that use it"
    [ "claude_code.sonnet"; "claude_code.opus" ] a2.runtime_ids;
  let account ~credential_source ~credential_state =
    Printf.sprintf
      {|{ "data": { "runtimeAccounts": [
          { "label": "account:1", "scopeId": "x", %s "runtimeIds": [], %s
            "providers": [],
            "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1.0 },
            "standing": null } ] } }|}
      credential_source credential_state
  in
  let env_source =
    {|"credentialSource": { "__typename": "RuntimeAccountCredentialEnv", "name": "K" },|}
  in
  let configured = {|"credentialState": "CONFIGURED",|} in
  let read ~credential_source ~credential_state =
    Wire_account_usage.decode_provider_usage_windows
      (parse_json (account ~credential_source ~credential_state))
  in
  Alcotest.(check bool) "an account that names a source and a state is read" true
    (Result.is_ok
       (read ~credential_source:env_source ~credential_state:configured));
  Alcotest.(check bool) "an account without credentialSource is refused" true
    (Result.is_error (read ~credential_source:"" ~credential_state:configured));
  Alcotest.(check bool) "an account without credentialState is refused" true
    (Result.is_error (read ~credential_source:env_source ~credential_state:""));
  Alcotest.(check bool) "an unknown credentialSource member is refused" true
    (Result.is_error
       (read
          ~credential_source:
            {|"credentialSource": { "__typename": "RuntimeAccountCredentialSecret", "value": "K" },|}
          ~credential_state:configured));
  (match
     read ~credential_source:env_source
       ~credential_state:{|"credentialState": "BOGUS_STATE",|}
   with
   | Error msg ->
       let needle = "BOGUS_STATE" in
       let nlen = String.length needle in
       let slen = String.length msg in
       let rec has_sub i =
         if i + nlen > slen then false
         else if String.equal (String.sub msg i nlen) needle then true
         else has_sub (i + 1)
       in
       Alcotest.(check bool) "error names the unknown credentialState value"
         true (has_sub 0)
   | Ok _ -> Alcotest.fail "expected unknown credentialState to be rejected");
  (* decode_runtime_resolved decodes runtime_option credential_state & is_local *)
  let resolved_dec =
    expect_ok "decode_runtime_resolved credential_state & is_local"
      (Wire_runtime_resolved.decode_runtime_resolved
         (runtime_resolved_answer
            ~runtimes:
              [ resolved_runtime_json ~id:"ollama.qwen" ~provider_id:"ollama"
                  ~provider:"Ollama" ~model:"qwen3" ~is_local:true ()
              ; resolved_runtime_json ~id:"custom.model"
                  ~provider_id:"custom_remote" ~provider:"Custom Remote"
                  ~model:"m1" ~credential_state:"NOT_REQUIRED" ()
              ]
            ()))
  in
  Alcotest.(check int) "decoded 2 runtimes" 2 (List.length resolved_dec.runtimes);
  let r0 = List.nth resolved_dec.runtimes 0 in
  let r1 = List.nth resolved_dec.runtimes 1 in
  Alcotest.(check bool) "ollama.qwen is_local = true" true r0.is_local;
  Alcotest.(check bool) "ollama.qwen credential_state = configured" true
    (r0.credential_state = Some Wire_account_usage.Credential_configured);
  Alcotest.(check bool) "custom.model is_local = false" false r1.is_local;
  Alcotest.(check bool) "custom.model credential_state = not_required" true
    (r1.credential_state = Some Wire_account_usage.Credential_not_required);
  let refused label answer =
    Alcotest.(check bool) label true
      (Result.is_error (Wire_runtime_resolved.decode_runtime_resolved answer))
  in
  refused "a credential state this client cannot read"
    (runtime_resolved_answer
       ~runtimes:
         [ resolved_runtime_json ~credential_state:"BOGUS" ~id:"rt-a"
             ~provider_id:"p" ~provider:"P" ~model:"m" ()
         ]
       ());
  refused "a lane without candidates"
    (runtime_resolved_answer ~lanes:[ resolved_lane_json ~id:"empty" [] ]
       ~runtimes:[] ())

let test_layer3_repos_pulls_observation_and_board_meta () =
  (* 1. Repository open PRs decoder *)
  let pulls_json =
    parse_json
      {|{
        "data": {
          "repositoryPulls": {
            "reader": { "__typename": "PullsReaderReady", "ready": true },
            "repositoriesError": null,
            "repositories": [
              {
                "repositoryId": "repo-masc",
                "slug": "jeong-sik/masc",
                "pulls": {
                  "__typename": "PullsRead",
                  "undecodable": 0,
                  "pulls": [
                    {
                      "repoSlug": "jeong-sik/masc",
                      "number": 54666,
                      "draft": false,
                      "checks": "PASSING",
                      "review": "APPROVED",
                      "mergeable": "MERGEABLE",
                      "author": "jeong-sik",
                      "keeper": "code-reviewer",
                      "title": "Dashboard visibility wave",
                      "headReview": "REVIEWED_ON_HEAD"
                    }
                  ]
                }
              }
            ]
          }
        }
      }|}
  in
  let snap =
    expect_ok "decode_repository_pulls"
      (Wire_infra.decode_repository_pulls pulls_json)
  in
  Alcotest.(check (option string)) "a ready reader has no problem" None
    snap.reader_problem;
  (* A token file that fails its check names the check, and the screen shows it. *)
  let unreadable =
    expect_ok "decode_repository_pulls token_unreadable"
      (Wire_infra.decode_repository_pulls
         (parse_json
            {|{"data":{"repositoryPulls":{
                 "reader":{"__typename":"PullsReaderTokenUnreadable","error":"NOT_PRIVATE"},
                 "repositoriesError":null,"repositories":[
                   {"repositoryId":"repo-gone","slug":null,"pulls":{
                      "__typename":"PullsFailed",
                      "failure":{"__typename":"PullsHttpStatus","status":502}}}]}}}|}))
  in
  Alcotest.(check (option string)) "the reader names the failed check"
    (Some "token_unreadable (not_private)") unreadable.reader_problem;
  Alcotest.(check bool) "a failed read shows its one line" true
    ((List.hd unreadable.entries).state = Wire_infra.Pulls_failed "GitHub HTTP 502");
  Alcotest.(check int) "1 repo entry" 1 (List.length snap.entries);
  (match (List.hd snap.entries).state with
  | Wire_infra.Pulls_read
      {
        pulls =
          [
            {
              number = 54666;
              checks = PASSING;
              review = APPROVED;
              mergeable = MERGEABLE;
              head_review = REVIEWED_ON_HEAD;
              _;
            };
          ];
        undecodable = 0;
      } ->
      ()
  | Wire_infra.Pulls_read _ | Wire_infra.Pulls_failed _
  | Wire_infra.Pulls_not_read | Wire_infra.Pulls_not_github ->
      Alcotest.fail "expected PR #54666 with the states in the answer");

  (* 2. Per-repo observation (git_status + sync_currency) *)
  let obs_json =
    parse_json
      {|{
        "id": "repo-masc",
        "git_status": {
          "state": "available",
          "dirty": true,
          "changed_files": 3,
          "conflicted_files": 1
        },
        "sync_currency": {
          "state": "available",
          "target_ref": "origin/main",
          "behind": 2,
          "ahead": 1
        }
      }|}
  in
  let obs =
    expect_ok "decode_repository_observation"
      (Wire_infra.decode_repository_observation obs_json)
  in
  Alcotest.(check bool) "git_status dirty & conflicted" true
    (match obs.git_status with
     | Some gs -> gs.available && gs.dirty && gs.conflicted_files = 1
     | None -> false);
  Alcotest.(check bool) "sync_currency behind=2 ahead=1" true
    (match obs.sync_currency with
     | Some sc -> sc.available && sc.behind = 2 && sc.ahead = 1
     | None -> false);

  (* 3. Board feed & thread sidecar metadata (GraphQL Query.boardPosts / Query.boardPost) *)
  let feed_json =
    parse_json
      {|{
        "data": {
          "boardPosts": {
            "hasMore": true,
            "filteredOutCount": 7,
            "signalScanTruncated": true,
            "count": 1,
            "sortBy": "RECENT",
            "signalOnly": true,
            "posts": [
              {
                "postId": "p-1",
                "author": "leader",
                "authorKarma": 5,
                "title": "Decision",
                "body": "Body",
                "postKind": "HUMAN",
                "visibility": "PUBLIC",
                "audience": { "__typename": "BoardAudienceTargets", "targets": ["alpha", "beta"] },
                "isSignal": true,
                "hearth": "ops",
                "pinned": false,
                "votes": 2,
                "replyCount": 0,
                "createdAt": 1795252000.0,
                "updatedAt": 1795253000.0,
                "closed": { "closedBy": "leader", "successorId": "p-2" },
                "flair": { "name": "decision", "emoji": "📌", "label": "Decision" },
                "reactions": [{ "emoji": "👍", "count": 3 }, { "emoji": "🚀", "count": 1 }],
                "attachments": [],
                "metaJson": null,
                "successionChainRootId": null,
                "chainDepth": 0
              }
            ]
          }
        }
      }|}
  in
  let fm =
    expect_ok "decode_board_feed_meta"
      (Wire_board.decode_board_feed_meta feed_json)
  in
  Alcotest.(check bool) "feed has_more" true fm.has_more;
  Alcotest.(check int) "feed filtered_out_count" 7 fm.filtered_out_count;
  Alcotest.(check bool) "feed signal_scan_truncated" true
    fm.signal_scan_truncated;
  let ex = List.assoc "p-1" fm.post_extras in
  Alcotest.(check (option string)) "audience targets" (Some "@alpha, @beta")
    ex.audience_label;
  Alcotest.(check (option string)) "closed_by" (Some "leader") ex.closed_by;
  Alcotest.(check (option string)) "closed_successor_id" (Some "p-2")
    ex.closed_successor_id;
  Alcotest.(check (option string)) "flair_label" (Some "Decision")
    ex.flair_label;
  Alcotest.(check (option string)) "reactions mapped safely without raw wide emojis"
    (Some "+1:3 ship:1") ex.reaction_summary;

  let thread_json =
    parse_json
      {|{
        "data": {
          "boardPost": {
            "__typename": "BoardPostFound",
            "post": {
              "postId": "p-1",
              "author": "leader",
              "authorKarma": 5,
              "title": "Decision",
              "body": "Body",
              "postKind": "HUMAN",
              "visibility": "PUBLIC",
              "audience": null,
              "isSignal": true,
              "hearth": "ops",
              "pinned": false,
              "votes": 2,
              "replyCount": 95,
              "createdAt": 1795252000.0,
              "updatedAt": 1795253000.0,
              "closed": null,
              "flair": null,
              "reactions": [],
              "attachments": [],
              "metaJson": null,
              "successionChainRootId": null,
              "chainDepth": 0
            },
            "commentPage": { "offset": 0, "returned": 40, "total": 95, "nextOffset": 40 },
            "comments": [
              {
                "commentId": "c-1",
                "postId": "p-1",
                "parentId": null,
                "author": "alice",
                "content": "ping",
                "audience": { "__typename": "BoardAudienceBroadcast", "broadcast": true },
                "createdAt": 1795252100.0,
                "votes": 1,
                "attachments": []
              }
            ]
          }
        }
      }|}
  in
  let tm =
    expect_ok "decode_board_thread_meta"
      (Wire_board.decode_board_thread_meta thread_json)
  in
  Alcotest.(check bool) "comment_page 40/95 next=40" true
    (match tm.comment_page with
     | Some cp -> cp.offset = 0 && cp.returned = 40 && cp.total = 95 && cp.next_offset = Some 40
     | None -> false);
  Alcotest.(check (option string)) "comment audience = @all" (Some "@all")
    (List.assoc_opt "c-1" tm.comment_audiences)

(* Query.dashboardTools reads [visibility] and [requiredPermission] on
   each inventory row. A null field is not reported; a string the TUI does not
   know is unreadable on that row only so the catalog still decodes every row;
   a non-string JSON kind fails ATD decode cleanly. The exact permission each
   server string reads as is checked against the server in
   test_server_wire_roundtrip. *)
let test_tools_dashboard_access_fields () =
  let tools_path = Wire_tool_catalog.dashboard_tools_path () in
  Alcotest.(check bool) "dashboard_tools_path uses GraphQL GET" true
    (String.starts_with ~prefix:"/graphql?query=" tools_path
    && String.length tools_path <= 7500);
  let mk_tool ~name ~visibility ~permission =
    `Assoc
      [ "name", `String name
      ; "backendToolName", `String name
      ; "usage", `Null
      ; "description", `String ""
      ; "directCallAllowed", `Null
      ; "visibility", visibility
      ; "requiredPermission", permission
      ; "domain", `String "operation"
      ; "family", `Null
      ; "surfaces", `List []
      ; "docRefs", `List []
      ]
  in
  let wrap_ready ?(calls = 0) tools =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "dashboardTools"
              , `Assoc
                  [ "totalCalls", `Int calls
                  ; "distinctToolsCalled", `Int (if calls = 0 then 0 else 1)
                  ; "registeredCount", `Int (List.length tools)
                  ; "tools", `List tools
                  ; "effectiveKeeperSurface", `Null
                  ] )
            ] )
      ]
  in
  let tool name measured p95 =
    let row = mk_tool ~name ~visibility:`Null ~permission:`Null |> Yojson.Safe.Util.to_assoc in
    let usage = `Assoc ["publicNames", `List []; "callCount", `Int 3; "failureCount", `Int 1;
                        "deferredCount", `Int 1; "durationObservedCount", `Int measured; "p95Ms", p95] in
    `Assoc (("usage", usage) :: ("backendToolName", `String "owner")
      :: List.remove_assoc "usage" (List.remove_assoc "backendToolName" row))
  in
  let read rows = Wire_tool_catalog.decode_tools_dashboard ~observed_at:t0 (wrap_ready ~calls:3 rows) in
  let zero = tool "alias" 1 (`Float 0.) and unknown = tool "owner" 0 `Null in
  let alias = List.hd (expect_ok "measured" (read [zero])).entries in
  Alcotest.(check (option (float 0.))) "a real zero p95" (Some 0.)
    (Observed.to_option (Wire_tool_catalog.tool_p95 alias));
  Alcotest.(check (option (float 0.))) "a deferred call leaves the denominator" (Some 50.)
    (Observed.to_option (Wire_tool_catalog.tool_failure_percent alias));
  let owner = List.hd (expect_ok "untimed" (read [unknown])).entries in
  Alcotest.(check bool) "calls remain known without a percentile" true
    (Observed.to_option (Wire_tool_catalog.tool_calls owner) = Some 3
     && Wire_tool_catalog.tool_p95 owner = Observed.absent);
  List.iter (fun rows -> ignore (expect_err "contradictory usage" (read rows)))
    [[zero; zero]; [zero; unknown]; [tool "alias" 4 (`Float 1.)]; [tool "alias" 0 (`Float 1.)];
     [tool "alias" 1 `Null]; [tool "alias" 1 (`Float (-1.))]];
  let dash =
    expect_ok "decode_tools_dashboard with per-tool access fields"
      (Wire_tool_catalog.decode_tools_dashboard
         ~observed_at:(Clock.Mono.of_ns 10_000_000_000L)
         (wrap_ready
            [ mk_tool ~name:"listed" ~visibility:(`String "default")
                ~permission:(`String "CanReadState")
            ; mk_tool ~name:"hidden" ~visibility:(`String "hidden")
                ~permission:(`String "CanAdmin")
            ; mk_tool ~name:"masc_board_probe" ~visibility:`Null ~permission:`Null
            ; mk_tool ~name:"unknown" ~visibility:(`String "public")
                ~permission:(`String "canreadstate")
            ]))
  in
  Alcotest.(check int) "an unreadable field keeps its row" 4
    (List.length dash.entries);
  let row name =
    match
      List.find_opt
        (fun (e : Wire_tool_catalog.tool_catalog_entry) -> String.equal e.name name)
        dash.entries
    with
    | Some e -> e
    | None -> Alcotest.failf "row %s missing" name
  in
  let state = function
    | Wire_tool_catalog.Field_reported _ -> "reported"
    | Wire_tool_catalog.Field_not_reported -> "not reported"
    | Wire_tool_catalog.Field_unreadable _ -> "unreadable"
  in
  let check_states name ~visibility ~permission =
    let e = row name in
    Alcotest.(check string) (name ^ " visibility") visibility
      (state e.visibility);
    Alcotest.(check string) (name ^ " requiredPermission") permission
      (state e.required_permission)
  in
  check_states "listed" ~visibility:"reported" ~permission:"reported";
  check_states "hidden" ~visibility:"reported" ~permission:"reported";
  Alcotest.(check (option string)) "a name prefix cannot supply a missing family" None
    (row "masc_board_probe").family;
  check_states "masc_board_probe" ~visibility:"not reported" ~permission:"not reported";
  check_states "unknown" ~visibility:"unreadable" ~permission:"unreadable";
  Alcotest.(check bool) "default reads as Visibility_default" true
    ((row "listed").visibility
    = Wire_tool_catalog.Field_reported Wire_tool_catalog.Visibility_default);
  Alcotest.(check bool) "hidden reads as Visibility_hidden" true
    ((row "hidden").visibility
    = Wire_tool_catalog.Field_reported Wire_tool_catalog.Visibility_hidden);
  (match
     Wire_tool_catalog.decode_tools_dashboard
       ~observed_at:(Clock.Mono.of_ns 10_000_000_000L)
       (wrap_ready
          [ mk_tool ~name:"wrong_kind" ~visibility:(`Bool true)
              ~permission:(`Int 3)
          ])
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "non-string visibility/permission must fail ATD decode")

let suites =
  [ ( "accounts_and_infra"
    , [ Alcotest.test_case "account usage, probe, browser lane and MCP client wires" `Quick test_wire_runtime
      ; Alcotest.test_case "account cost state: credit and quota windows" `Quick
            test_account_cost_state_credit_and_quota
      ; Alcotest.test_case "wire_infra" `Quick test_wire_infra
      ; Alcotest.test_case "layer3_repos_pulls_observation_and_board_meta" `Quick
            test_layer3_repos_pulls_observation_and_board_meta
      ; Alcotest.test_case "tools dashboard: visibility and requiredPermission per row" `Quick
            test_tools_dashboard_access_fields
      ] )
  ]
