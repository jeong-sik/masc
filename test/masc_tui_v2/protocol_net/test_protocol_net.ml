open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_net

let t0 = Clock.Mono.of_ns 1_000_000_000L

let parse_json s = Yojson.Safe.from_string s

let expect_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: expected Ok, got Error %S" label msg

let expect_err label = function
  | Error msg -> msg
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label

(* A [Query.runtimeResolved] answer as the server sends it. [omit] drops a key
   from a runtime so a test can show the read refuses a runtime without it. *)
let resolved_standing_json ?(cause = `Null) ?(until = `Null) state =
  `Assoc [ "state", `String state; "cause", cause; "until", until ]

let resolved_runtime_json ?(omit = []) ?effort ?(transport = "HTTP")
    ?(is_local = false) ?(credential_state = "CONFIGURED")
    ?(image_input = false) ?(image_output = false)
    ?(standing = resolved_standing_json "VERIFIED") ?(admission = `Null) ~id
    ~provider_id ~provider ~model () : Yojson.Safe.t =
  let fields =
    [ "runtimeId", `String id
    ; "provider", `String provider
    ; "providerId", `String provider_id
    ; "model", `String model
    ; ( "declaredReasoningEffort"
      , match effort with Some e -> `String e | None -> `Null )
    ; "transport", `String transport
    ; "isLocal", `Bool is_local
    ; "credentialState", `String credential_state
    ; "supportsImageInput", `Bool image_input
    ; "supportsImageOutput", `Bool image_output
    ; "standing", standing
    ; "admission", admission
    ]
  in
  `Assoc (List.filter (fun (k, _) -> not (List.mem k omit)) fields)

let resolved_lane_json ~id ~declared runtime_ids : Yojson.Safe.t =
  `Assoc
    [ "laneId", `String id
    ; "runtimeIds", `List (List.map (fun r -> `String r) runtime_ids)
    ; "declared", `Bool declared
    ]

let runtime_resolved_answer ?(config_path = `Null) ?(default_route = `Null)
    ?(default_runtime = `Null) ?(lanes = [])
    ?(media = `Assoc [ "visionReader", `Null; "imageGenerator", `Null ])
    ~runtimes () : Yojson.Safe.t =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "runtimeResolved"
            , `Assoc
                [ "generatedAt", `String "2026-11-22T12:00:00Z"
                ; "configPath", config_path
                ; "defaultRoute", default_route
                ; "defaultRuntime", default_runtime
                ; "runtimes", `List runtimes
                ; "lanes", `List lanes
                ; "media", media
                ] )
          ] )
    ]

let assoc_keys = function
  | `Assoc fields -> List.sort String.compare (List.map fst fields)
  | _ -> Alcotest.fail "expected JSON object"

let json_field key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some v -> v
      | None -> Alcotest.failf "missing JSON key %S" key)
  | _ -> Alcotest.failf "expected JSON object for key %S" key

(* 1. Wire_common: envelopes, Observed.t, RFC3339, public & full /health, api_error *)
let test_wire_common () =
  let env_json =
    parse_json
      {|{
        "schema_version": 1,
        "instance_id": "srv-abc123",
        "generated_at_unix": 1795252092.5,
        "data": { "x": 42, "y": null }
      }|}
  in
  let meta, data = expect_ok "envelope" (Wire_common.unwrap_v2_envelope env_json) in
  Alcotest.(check int) "schema_version" 1 meta.schema_version;
  Alcotest.(check string) "instance_id" "srv-abc123" meta.instance_id;
  let ox = expect_ok "obs x" (Wire_common.observed_int ~observed_at:t0 data "x") in
  let oy = expect_ok "obs y" (Wire_common.observed_int ~observed_at:t0 data "y") in
  let oz = expect_ok "obs z" (Wire_common.observed_int ~observed_at:t0 data "z") in
  Alcotest.(check bool) "present -> Value" true (Observed.is_value ox);
  Alcotest.(check bool) "null -> Absent" true (Observed.equal Int.equal oy Observed.absent);
  Alcotest.(check bool) "missing -> Unreported" true (Observed.equal Int.equal oz Observed.unreported);
  (* RFC3339 roundtrip *)
  let ts = expect_ok "rfc3339" (Wire_common.parse_rfc3339_unix "2026-11-21T18:04:28Z") in
  Alcotest.(check string) "rfc3339 format" "2026-11-21T18:04:28Z"
    (Wire_common.format_unix_rfc3339 ts);
  let ts_tz = expect_ok "rfc3339 +09:00" (Wire_common.parse_rfc3339_unix "2026-11-22T03:04:28+09:00") in
  Alcotest.(check (float 0.001)) "tz matches UTC" ts ts_tz;
  (* Public unauthenticated /health — NO paths, NO fabricated workspace identity *)
  let public_health_json =
    parse_json
      {|{
        "server": "masc",
        "version": "0.78.0",
        "account_mode": "Multi_account",
        "live": true,
        "ready": true,
        "phase": "ready"
      }|}
  in
  let ph = expect_ok "public health" (Wire_common.decode_server_health public_health_json) in
  Alcotest.(check string) "public version" "0.78.0" ph.version;
  Alcotest.(check bool) "public ok" true ph.ok;
  (match ph.scope with
  | Wire_common.Public_health -> ()
  | Wire_common.Full_health _ -> Alcotest.fail "expected Public_health");
  (* Authenticated full /health with real paths.effective_base_path & string uptime *)
  let full_health_json =
    parse_json
      {|{
        "server": "masc",
        "version": "0.78.0",
        "account_mode": "Multi_account",
        "release_version": "0.78.0",
        "build": { "release_version": "0.78.0", "git_commit": "b8a5dbeb", "runtime_instance_id": "srv-84bc6b04" },
        "health_detail": "full",
        "paths": {
          "effective_base_path": "/srv/masc",
          "effective_masc_root": "/srv/masc/.masc",
          "workspace_sha256": "deadbeef"
        },
        "uptime": "1h 12m 4s",
        "startup": { "phase": "ready", "live": true, "ready": true },
        "gc": { "live_words": 1000, "heap_words": 4000, "major_collections": 5, "minor_collections": 50 }
      }|}
  in
  let fh = expect_ok "full health" (Wire_common.decode_server_health full_health_json) in
  Alcotest.(check (option string)) "uptime_display" (Some "1h 12m 4s") fh.uptime_display;
  (match fh.scope with
  | Wire_common.Full_health id ->
      Alcotest.(check string) "base_path" "/srv/masc" id.base_path;
      Alcotest.(check string) "masc_root" "/srv/masc/.masc" id.masc_root;
      Alcotest.(check (option string)) "instance_id" (Some "srv-84bc6b04") id.instance_id
  | Wire_common.Public_health -> Alcotest.fail "expected Full_health");
  (* Reject full /health that omits effective_masc_root rather than fabricating *)
  let missing_root =
    parse_json
      {|{ "version": "0.78.0", "account_mode": "Multi_account",
          "paths": { "effective_base_path": "/srv/masc" } }|}
  in
  ignore (expect_err "reject missing masc_root" (Wire_common.decode_server_health missing_root) : string);
  (* Health declares the identity API. The host public response omits account_mode. *)
  let absent_mode_health =
    parse_json
      {|{
        "version": "0.78.0",
        "live": true,
        "ready": true,
        "auth_methods": { "google": false, "github": true, "local_operator": true }
      }|}
  in
  ignore
    (expect_err "health without account_mode is refused"
       (Wire_common.decode_server_health absent_mode_health) : string);
  let ma_health_json =
    parse_json
      {|{
        "version": "0.78.0",
        "live": true,
        "ready": true,
        "account_mode": "Multi_account",
        "auth_methods": { "google": true, "github": false, "local_operator": true }
      }|}
  in
  let ma_health =
    expect_ok "multi-account health" (Wire_common.decode_server_health ma_health_json)
  in
  Alcotest.(check string) "ma health version" "0.78.0" ma_health.version;
  Alcotest.(check bool) "health auth_methods.google" true ma_health.auth_methods.google;
  Alcotest.(check bool) "health auth_methods.github" false ma_health.auth_methods.github;
  Alcotest.(check bool) "health auth_methods.local_operator" true ma_health.auth_methods.local_operator;
  let bad_methods =
    parse_json
      {|{ "version": "0.78.0", "account_mode": "Multi_account", "auth_methods": "broken" }|}
  in
  ignore (expect_err "reject malformed auth_methods" (Wire_common.decode_server_health bad_methods) : string);
  let health_with account_mode =
    Wire_common.decode_server_health
      (`Assoc ["server", `String "masc"; "version", `String "0.78.0";
               "account_mode", account_mode])
  in
  List.iter
    (fun (label, account_mode) ->
      ignore (expect_ok label (health_with account_mode) : Wire_common.server_health))
    [ "lowercase multi_account", `String "multi_account";
      "mixed-case Multi_account with whitespace", `String "\tMuLtI_AccOunT  " ];
  List.iter
    (fun (label, account_mode) ->
      ignore (expect_err label (health_with account_mode) : string))
    [ "Single_user is refused", `String "Single_user";
      "null is refused", `Null ];
  ignore
    (expect_err "unknown account_mode fails closed"
       (Wire_common.decode_server_health
          (parse_json {|{"server":"masc","version":"0.78.0","account_mode":" Unknown "}|})) : string);
  (* /api/v1/auth/whoami strict decoder *)
  let whoami_pat_json =
    parse_json
      {|{
        "principal": { "kind": "human", "id": "usr-42" },
        "role": "admin",
        "binding": { "kind": "pat", "id": "pat-99" }
      }|}
  in
  let whoami_pat =
    expect_ok "whoami pat" (Wire_common.decode_auth_whoami whoami_pat_json)
  in
  Alcotest.(check bool) "whoami principal kind human" true
    (Rbac.equal_principal_kind whoami_pat.principal.kind Rbac.Human);
  Alcotest.(check string) "whoami principal id" "usr-42" whoami_pat.principal.id;
  Alcotest.(check bool) "whoami role admin" true
    (Rbac.equal_role whoami_pat.role Rbac.Admin);
  Alcotest.(check bool) "whoami binding kind pat" true
    (Rbac.equal_binding_kind whoami_pat.binding.kind Rbac.Pat);
  Alcotest.(check string) "whoami binding id" "pat-99" whoami_pat.binding.id;
  let whoami_svc_json =
    parse_json
      {|{
        "principal": { "kind": "service", "id": "svc-ci" },
        "role": "worker",
        "binding": { "kind": "service_credential", "id": "sc-1" }
      }|}
  in
  let whoami_svc =
    expect_ok "whoami service" (Wire_common.decode_auth_whoami whoami_svc_json)
  in
  Alcotest.(check bool) "whoami service kind" true
    (Rbac.equal_principal_kind whoami_svc.principal.kind Rbac.Service);
  Alcotest.(check bool) "whoami service binding" true
    (Rbac.equal_binding_kind whoami_svc.binding.kind Rbac.Service_credential);
  let whoami_player_json =
    parse_json
      {|{
        "principal": { "kind": "human", "id": "usr-play" },
        "role": "player",
        "binding": { "kind": "session", "id": "ses-play" }
      }|}
  in
  let whoami_player =
    expect_ok "whoami player" (Wire_common.decode_auth_whoami whoami_player_json)
  in
  Alcotest.(check bool) "whoami player role" true
    (Rbac.equal_role whoami_player.role Rbac.Player);
  List.iter
    (fun (label, raw) ->
      ignore (expect_err label (Wire_common.decode_auth_whoami (parse_json raw)) : string))
    [
      ("whoami unknown role", {|{"principal":{"kind":"human","id":"u1"},"role":"root","binding":{"kind":"pat","id":"p1"}}|});
      ("whoami rejected reader role", {|{"principal":{"kind":"human","id":"u1"},"role":"reader","binding":{"kind":"pat","id":"p1"}}|});
      ("whoami unknown principal kind", {|{"principal":{"kind":"bot","id":"u1"},"role":"worker","binding":{"kind":"pat","id":"p1"}}|});
      ("whoami rejects a host agent", {|{"principal":{"kind":"host_agent","id":"u1"},"role":"admin","binding":{"kind":"session","id":"s1"}}|});
      ("whoami rejects a host bearer", {|{"principal":{"kind":"human","id":"u1"},"role":"admin","binding":{"kind":"host_bearer","id":"s1"}}|});
      ("whoami unknown binding kind", {|{"principal":{"kind":"human","id":"u1"},"role":"worker","binding":{"kind":"cookie","id":"p1"}}|});
      ("whoami missing principal", {|{"role":"admin","binding":{"kind":"session","id":"s1"}}|});
      ("whoami empty principal id", {|{"principal":{"kind":"human","id":""},"role":"admin","binding":{"kind":"session","id":"s1"}}|});
      ("whoami non-object", {|["oops"]|});
    ];
  (* The dashboard shell display has an independent GraphQL decoder. *)
  let shell_json =
    parse_json
      {|{
        "data": {
          "dashboardShell": {
            "generatedAt": "2026-11-26T12:00:00Z",
            "status": { "project": "masc-mcp", "version": null },
            "counts": {
              "agents": 1,
              "tasks": 2,
              "tasksDone24h": 0,
              "keepers": 3,
              "persistedKeepers": null,
              "configuredKeepers": 3,
              "totalRuntimes": 4
            },
            "scorecard24h": null,
            "groups": []
          }
        }
      }|}
  in
  let shell_w =
    expect_ok "dashboard shell without legacy auth"
      (Wire_fleet.decode_dashboard_shell ~observed_at:t0 shell_json)
  in
  Alcotest.(check int) "shell counts.agents" 1 shell_w.counts.agents;
  Alcotest.(check int) "shell counts.keepers" 3 shell_w.counts.keepers;
  Alcotest.(check int) "shell counts.total_runtimes" 4 shell_w.counts.total_runtimes;
  (* api_error with observed_workspace_sha256 *)
  let err_json =
    parse_json
      {|{
        "error": "workspace_mismatch",
        "code": "workspace_mismatch",
        "message": "workspace changed",
        "expected_instance": "srv-a",
        "observed_instance": "srv-b",
        "observed_workspace_sha256": "sha256-xyz"
      }|}
  in
  let api_err = expect_ok "api error" (Wire_common.decode_api_error err_json) in
  Alcotest.(check (option string)) "observed_workspace_sha256"
    (Some "sha256-xyz") api_err.observed_workspace_sha256

(* 2. Wire_fleet: Query.dashboardShell, Fleet_stream, turns, chat allowlist & history *)
let test_wire_fleet () =
  let shell_json =
    parse_json
      {|{
        "data": {
          "dashboardShell": {
            "generatedAt": "2026-11-21T18:04:28Z",
            "status": { "project": "masc-mcp", "version": "0.78.0" },
            "counts": {
              "agents": 2,
              "tasks": 18,
              "tasksDone24h": 14,
              "keepers": 4,
              "persistedKeepers": 4,
              "configuredKeepers": 5,
              "totalRuntimes": 6
            },
            "scorecard24h": {
              "tasksDone24h": 14,
              "tasksDoneTotal": 120,
              "tasksInProgress": 3,
              "tasksClaimed": 1,
              "tasksAwaitingVerification": 2,
              "tasksTodo": 5,
              "tasksCancelled": 0,
              "goalsCompleted24h": null,
              "verificationsPassed24h": null,
              "verificationsRejected24h": null,
              "boardPosts24h": null,
              "turns24h": null,
              "cost24hUsd": null
            },
            "groups": [
              { "group": "review", "keeperCount": 2, "keepers": ["review-alpha", "review-beta"] },
              { "group": "wkbl", "keeperCount": 1, "keepers": ["wkbl-growth"] },
              { "group": null, "keeperCount": 1, "keepers": ["unassigned"] }
            ]
          }
        }
      }|}
  in
  let shell = expect_ok "dashboard shell" (Wire_fleet.decode_dashboard_shell ~observed_at:t0 shell_json) in
  Alcotest.(check int) "shell counts.keepers" 4 shell.counts.keepers;
  Alcotest.(check (option int)) "scorecard tasks_done_24h" (Some 14)
    (Observed.to_option shell.scorecard_24h.tasks_done_24h);
  Alcotest.(check (list (option string))) "shell group identities"
    [ Some "review"; Some "wkbl"; None ]
    (List.map (fun (row : Wire_fleet.shell_group) -> row.group) shell.groups);
  (* Roster + company grouping *)
  let mk_gql_keeper ?(group = `Null) ~name ~health ~paused ~keepalive_running ~activation_mode ~runtime_id () =
    `Assoc
      [ "name", `String name
      ; ( "observation"
        , `Assoc
            [ "__typename", `String "KeeperRosterReady"
            ; "group", group
            ; "meta", `Assoc [ "sandboxProfile", `String "docker" ]
            ; "phase", `String ""
            ; "health", `String health
            ; "paused", `Bool paused
            ; "nextAction", `Null
            ; "lastFailure", `Null
            ; "runtimeBlockerSummary", `Null
            ; "runtimeBlockerSignature", `Null
            ; "attention", `Assoc [ "state", `String "CLEAR" ]
            ; "runtimeLaneObservationJson", `Null
            ; ( "runtimePathRest"
              , `Assoc
                  [ "status", `String "SERVING"
                  ; "runtimeId", `String ""
                  ; "releaseAt", `Null
                  ; "releaseBasis", `Null
                  ] )
            ; "operatorDisposition", `Null
            ; "operatorDispositionReason", `Null
            ; "failingSince", `Null
            ; "turnFailureStreak", `Null
            ; "recentTurns", `Null
            ; "keepaliveRunning", `Bool keepalive_running
            ; "activationMode", `String activation_mode
            ; "runtimeId", `String runtime_id
            ; ( "context"
              , `Assoc
                  [ "contextRatio", `Null
                  ; "contextTokens", `Null
                  ; "contextMax", `Null
                  ; "provenance", `String "UNAVAILABLE"
                  ; "estimatedContextRatio", `Null
                  ; "metricsUnavailableReason", `String "context_measurement_missing"
                  ; "observedAt", `Null
                  ; "absoluteTurn", `Null
                  ] )
            ; "candleBalanceMilli", `Null
            ] )
      ]
  in
  let roster_json =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keepers"
              , `Assoc
                  [ "observerInstanceId", `String "obs-1"
                  ; ( "members"
                    , `List
                        [ mk_gql_keeper ~group:(`String "wkbl-startup")
                            ~name:"wkbl-growth" ~health:"working" ~paused:false
                            ~keepalive_running:true ~activation_mode:"autonomous"
                            ~runtime_id:"codex-pro" ()
                        ; mk_gql_keeper ~name:"review-alpha" ~health:"healthy"
                            ~paused:false ~keepalive_running:true
                            ~activation_mode:"on_demand" ~runtime_id:"claude-max" ()
                        ; mk_gql_keeper ~name:"review-beta" ~health:"paused"
                            ~paused:true ~keepalive_running:false
                            ~activation_mode:"manual" ~runtime_id:"claude-max" ()
                        ; mk_gql_keeper ~name:"solo-scout" ~health:"idle"
                            ~paused:false ~keepalive_running:true
                            ~activation_mode:"autonomous" ~runtime_id:"ollama-local" ()
                        ] )
                  ; "total", `Int 4
                  ; "truncated", `Bool false
                  ; "name", `Null
                  ; "candle", `Null
                  ] )
            ] )
      ]
  in
  let keepers =
    (expect_ok "roster" (Wire_fleet.decode_keepers_roster ~observed_at:t0 roster_json))
      .keepers
  in
  let companies = Wire_fleet.group_by_company keepers in
  Alcotest.(check (list string)) "company grouping"
    [ "review"; "wkbl-startup"; "Other" ]
    (List.map (fun (c : Wire_fleet.company_group) -> c.company) companies);
  (* Real Fleet_stream events: snapshot, changed, unavailable_snapshot, degraded *)
  let fleet_snap =
    expect_ok "fleet snapshot"
      (Wire_fleet.decode_fleet_stream_event
         (parse_json
            {|{
              "event": "snapshot",
              "schema": 1,
              "revision": 3,
              "measured_at": 1795252090.0,
              "fleet": {
                "status": "ok",
                "operator_action_required": false,
                "bootable_count": 4,
                "running_count": 3,
                "executable_count": 3,
                "failing_count": 0,
                "recovering_count": 0,
                "paused_count": 1,
                "proactive_interval_sec": 300
              },
              "degraded": null
            }|}))
  in
  (match fleet_snap with
  | Wire_fleet.Fleet_snapshot { revision = 3; degraded = None; _ } -> ()
  | Wire_fleet.Fleet_snapshot _ | Wire_fleet.Fleet_changed _
  | Wire_fleet.Fleet_unavailable_snapshot _ | Wire_fleet.Fleet_degraded _ ->
      Alcotest.fail "expected Fleet_snapshot");
  let fleet_unavail =
    expect_ok "fleet unavailable_snapshot"
      (Wire_fleet.decode_fleet_stream_event
         (parse_json
            {|{
              "event": "unavailable_snapshot",
              "schema": 1,
              "revision": 4,
              "since": 1795252095.0,
              "reason": "store_unreadable"
            }|}))
  in
  (match fleet_unavail with
  | Wire_fleet.Fleet_unavailable_snapshot
      { revision = 4; degradation = { reason = "store_unreadable"; _ }; _ } ->
      ()
  | Wire_fleet.Fleet_snapshot _ | Wire_fleet.Fleet_changed _
  | Wire_fleet.Fleet_unavailable_snapshot _ | Wire_fleet.Fleet_degraded _ ->
      Alcotest.fail "expected Fleet_unavailable_snapshot");
  (* Query.keeperTurns with real CHAT_OPERATION and MAINTENANCE lanes *)
  let turns_json =
    parse_json
      {|{
        "data": {
          "keeperTurns": {
            "observerInstanceId": "obs-1",
            "keepers": [
              {
                "__typename": "KeeperTurnReady",
                "keeperName": "k1",
                "chatControlToken": "",
                "turn": {
                  "lane": "CHAT_OPERATION",
                  "turnRef": null,
                  "startedAtUnix": 1795252000.0,
                  "interruptToken": "itok-1",
                  "previewObservedThrough": 0,
                  "preview": null
                }
              },
              {
                "__typename": "KeeperTurnReady",
                "keeperName": "k2",
                "chatControlToken": "",
                "turn": {
                  "lane": "MAINTENANCE",
                  "turnRef": null,
                  "startedAtUnix": 1795252010.0,
                  "interruptToken": "itok-2",
                  "previewObservedThrough": 0,
                  "preview": null
                }
              }
            ]
          }
        }
      }|}
  in
  let turns = expect_ok "keeper turns" (Wire_fleet.decode_keeper_turns turns_json) in
  Alcotest.(check int) "2 turn rows" 2 (List.length turns);
  Alcotest.(check (option string)) "keeperTurns observerInstanceId" (Some "obs-1")
    (Wire_fleet.keeper_turns_observer_instance_id turns_json);
  (* Query.keeperTurns with live server turn.preview & turnRef *)
  let turns_with_preview_json =
    parse_json
      {|{
        "data": {
          "keeperTurns": {
            "observerInstanceId": "obs-2",
            "keepers": [
              {
                "__typename": "KeeperTurnReady",
                "keeperName": "e-masc-the-leader",
                "chatControlToken": "ctrl-9",
                "turn": {
                  "lane": "AUTONOMOUS",
                  "turnRef": "trace-1#15206",
                  "startedAtUnix": 1795503055.0,
                  "interruptToken": "itok-auto-1",
                  "previewObservedThrough": 3,
                  "preview": {
                    "statusText": "ollama · waiting for provider response · last observed tool: Execute",
                    "activity": "AWAITING_RESPONSE",
                    "openActivities": [],
                    "textTail": "Checking test fixtures\nnext line",
                    "lastTool": "Execute",
                    "lastFailure": null,
                    "updatedAtUnix": 1795503086.0,
                    "revision": 3,
                    "preparation": {
                      "phase": "PROMPT",
                      "startedAtUnix": 1795503056.0,
                      "state": "ACTIVE"
                    },
                    "workContext": null
                  }
                }
              }
            ]
          }
        }
      }|}
  in
  (match
     expect_ok "keeper turns with preview"
       (Wire_fleet.decode_keeper_turns turns_with_preview_json)
   with
  | [
      {
        keeper_name = "e-masc-the-leader";
        chat_control_token = Some "ctrl-9";
        state = Wire_fleet.Turn_active turn;
      };
    ] -> (
      Alcotest.(check bool) "autonomous lane decoded" true
        (Wire_fleet.equal_turn_lane turn.lane Wire_fleet.Lane_proactive);
      Alcotest.(check (option string)) "turn_ref decoded" (Some "trace-1#15206")
        turn.turn_ref;
      match turn.preview with
      | Some prev -> (
          Alcotest.(check bool) "preview activity decoded" true
            (Wire_fleet.equal_turn_preview_activity prev.activity
               Wire_fleet.Preview_waiting);
          Alcotest.(check (option string)) "preview last_tool decoded"
            (Some "Execute") prev.last_tool;
          Alcotest.(check string) "preview text_tail decoded"
            "Checking test fixtures\nnext line" prev.text_tail;
          match prev.preparation with
          | Some prep ->
              Alcotest.(check bool) "preparation phase decoded" true
                (Wire_fleet.equal_turn_preparation_phase prep.phase
                   Wire_fleet.Prep_prompt);
              Alcotest.(check bool) "preparation state decoded" true
                (Wire_fleet.equal_turn_preparation_state prep.state
                   Wire_fleet.Prep_active)
          | None -> Alcotest.fail "expected decoded preview preparation")
      | None -> Alcotest.fail "expected decoded turn.preview")
  | _ -> Alcotest.fail "expected single active turn row with preview");
  (* Strict rejection of unknown preview activity / preparation enums *)
  let bad_activity_json =
    parse_json
      {|{
        "data": {
          "keeperTurns": {
            "observerInstanceId": "obs-bad",
            "keepers": [
              {
                "__typename": "KeeperTurnReady",
                "keeperName": "k-bad",
                "chatControlToken": "",
                "turn": {
                  "lane": "AUTONOMOUS",
                  "turnRef": null,
                  "startedAtUnix": 1795503055.0,
                  "interruptToken": "itok-bad",
                  "previewObservedThrough": 1,
                  "preview": {
                    "statusText": "bad",
                    "activity": "INVENTED_ACTIVITY",
                    "openActivities": [],
                    "textTail": "",
                    "lastTool": null,
                    "lastFailure": null,
                    "updatedAtUnix": 1795503086.0,
                    "revision": 1,
                    "preparation": null,
                    "workContext": null
                  }
                }
              }
            ]
          }
        }
      }|}
  in
  Alcotest.(check bool) "unknown preview activity fails decode" true
    (Result.is_error (Wire_fleet.decode_keeper_turns bad_activity_json));
  let bad_prep_json =
    parse_json
      {|{
        "data": {
          "keeperTurns": {
            "observerInstanceId": "obs-bad-prep",
            "keepers": [
              {
                "__typename": "KeeperTurnReady",
                "keeperName": "k-bad-prep",
                "chatControlToken": "",
                "turn": {
                  "lane": "AUTONOMOUS",
                  "turnRef": null,
                  "startedAtUnix": 1795503055.0,
                  "interruptToken": "itok-bad-prep",
                  "previewObservedThrough": 1,
                  "preview": {
                    "statusText": "bad",
                    "activity": "PREPARING",
                    "openActivities": [],
                    "textTail": "",
                    "lastTool": null,
                    "lastFailure": null,
                    "updatedAtUnix": 1795503086.0,
                    "revision": 1,
                    "preparation": {
                      "phase": "UNKNOWN_PHASE",
                      "startedAtUnix": 1795503056.0,
                      "state": "ACTIVE"
                    },
                    "workContext": null
                  }
                }
              }
            ]
          }
        }
      }|}
  in
  Alcotest.(check bool) "unknown preparation phase fails decode" true
    (Result.is_error (Wire_fleet.decode_keeper_turns bad_prep_json));
  (* Strict allowlist on POST /api/v1/keepers/chat/stream *)
  let steer_json =
    Wire_fleet.encode_chat_submit_request
      {
        request_id = "op-123";
        keeper_name = "wkbl-growth";
        message = "Focus on Q4 launch";
        origin = Wire_fleet.Origin_bare;
        mode =
          Wire_fleet.Steer
            { control_token = "ctrl-42"; operation_id = "op-122" };
        turn_instructions = None;
        since_seq = None;
        attachments = [];
      }
  in
  Alcotest.(check (list string)) "steer exact allowlisted keys"
    [ "admission_intent"; "message"; "name"; "request_id" ]
    (assoc_keys steer_json);
  let ai = json_field "admission_intent" steer_json in
  Alcotest.(check (list string)) "admission_intent exact 4 keys"
    [ "control_token"; "interrupt_token"; "kind"; "operation_id" ]
    (assoc_keys ai);
  Alcotest.(check bool) "steer names its own operation, never a turn token"
    true
    (json_field "operation_id" ai = `String "op-122"
    && json_field "interrupt_token" ai = `Null);
  let followup_json =
    Wire_fleet.encode_chat_submit_request
      {
        request_id = "op-124";
        keeper_name = "wkbl-growth";
        message = "Queue me";
        origin = Wire_fleet.Origin_bare;
        mode = Wire_fleet.Follow_up;
        turn_instructions = None;
        since_seq = None;
        attachments = [];
      }
  in
  Alcotest.(check (list string)) "follow_up omits admission_intent"
    [ "message"; "name"; "request_id" ]
    (assoc_keys followup_json);
  (* Bare JSON array /chat/history + paginated /chat/history/page *)
  let hist =
    expect_ok "bare chat history"
      (Wire_fleet.decode_chat_history
         (parse_json
            {|[{"id":"m-1","role":"user","content":"hi","ts":1795252000.0}]|}))
  in
  Alcotest.(check int) "1 chat msg" 1 (List.length hist);
  let page =
    expect_ok "chat history page"
      (Wire_fleet.decode_chat_history_page
         (parse_json
            {|{
              "schema": "masc.keeper_chat_history.page.v2",
              "messages": [{"id":"m-1","role":"assistant","content":"hello","ts":1795252001.0}],
              "has_more": true,
              "next_cursor": "cur-99"
            }|}))
  in
  Alcotest.(check bool) "page has_more" true page.has_more;
  Alcotest.(check (option string)) "page next_cursor" (Some "cur-99") page.next_cursor

(* One verification request as [Query.verificationRequests] answers it. *)
let verification_graphql_row ?(evidence = []) ?evidence_error ?aggregate state =
  let nullable = function None -> `Null | Some text -> `String text in
  `Assoc
    [ "requestId", `String "v"
    ; "taskId", `String "t"
    ; "taskTitle", `String "Change tempo"
    ; "createdAt", `String "2026-11-21T18:30:00Z"
    ; "submittedBy", `String "composer"
    ; "completionContract", `List []
    ; "requiredArtifacts", `List []
    ; "submittedEvidence", `List (List.map (fun line -> `String line) evidence)
    ; "submittedEvidenceError", nullable evidence_error
    ; "evidenceProjectionError", nullable aggregate
    ; "review",
      `Assoc [ "state", `String state; "detail", `String ""; "actor", `String "reviewer" ]
    ]

let verification_graphql_page
    ?(requests = []) ?backlog_error ?backlog_recovery ?awaiting_unresolved_total
    ?(unreadable_total = 0) ?(truncated = false) () =
  let nullable = function None -> `Null | Some text -> `String text in
  `Assoc
    [ "data",
      `Assoc
        [ "verificationRequests",
          `Assoc
            [ "truncated", `Bool truncated
            ; "requests", `List requests
            ; "backlogError", nullable backlog_error
            ; "backlogRecovery", nullable backlog_recovery
            ; "awaitingUnresolvedTotal",
              (match awaiting_unresolved_total with None -> `Null | Some n -> `Int n)
            ; "unreadableTotal", `Int unreadable_total
            ]
        ]
    ]

(* 3. Goal phase, Task strict priority, Verification, Schedules, Asks, Approvals, 15 Candle events *)
let test_verification_outcome_and_evidence () =
  let open Wire_verification in
  let request ?evidence ?evidence_error ?aggregate state =
    match
      (expect_ok "verification snapshot"
         (decode_verification_snapshot
            (verification_graphql_page
               ~requests:[ verification_graphql_row ?evidence ?evidence_error ?aggregate state ]
               ()))).requests
    with
    | [ request ] -> request
    | other -> Alcotest.failf "expected one request, got %d" (List.length other)
  in
  let aggregate = "required artifacts unreadable" in
  let known = request ~aggregate "APPROVED" in
  Alcotest.(check bool) "other field failed, submission still known empty" true
    (known.submitted_evidence = Submitted []);
  Alcotest.(check bool) "approval survives the evidence warning" true
    (verification_outcome known = Verification_passed);
  Alcotest.(check bool) "a running review remains pending" true
    (verification_outcome (request ~aggregate "RUNNING") = Verification_pending);
  let rejected = request ~evidence_error:"cannot read" "REJECTED" in
  Alcotest.(check bool) "explicit rejection and unreadable evidence coexist" true
    (verification_outcome rejected = Verification_rejected
     && rejected.submitted_evidence = Submission_gap (Submission_unavailable "cannot read"));
  List.iter (fun state ->
    Alcotest.(check bool) state true
      (verification_outcome (request ~aggregate state) = Verification_without_verdict))
    ["FAILED"; "COMMIT_FAILED"; "EXECUTION_REPAIR_REQUIRED"; "UNAVAILABLE"; "NOT_REVIEWED";
     "CANCELLED"];
  Alcotest.(check bool) "a verdict that came after the Task was closed is not a stopped review" true
    (verification_outcome (request ~aggregate "SUPERSEDED") = Verification_superseded)

let test_wire_work () =
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let valid_goal_graphql =
    parse_json
      {|{
        "data": {
          "planning": {
            "__typename": "PlanningSnapshot",
            "goals": [
              {
                "goalId": "goal-1",
                "criterionRevision": "rev-3",
                "title": "Ship MASC TUI v2",
                "measure": { "__typename": "GoalDoneWhenMeasure", "condition": "All 6 workspaces pass visual gate" },
                "procedure": "Run capture_tui.py",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": "PAUSED", "resumePhase": "VERIFYING" },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewViable", "reason": "explicit" }
              }
            ],
            "taskBacklog": { "todo": 0, "claimed": 0, "inProgress": 0, "awaitingVerification": 0, "done": 0, "cancelled": 0 }
          }
        }
      }|}
  in
  let valid_snap, _ =
    expect_ok "valid goal via GraphQL"
      (Wire_planning.decode_planning_graphql ~observed_at:t0 valid_goal_graphql)
  in
  let g = List.hd valid_snap.goals in
  Alcotest.(check bool) "paused resume verifying" true
    (g.phase = Wire_goals.Paused Wire_goals.Resume_verifying);
  (* Suspended PAUSED goal without resumePhase MUST be rejected *)
  (* Hand JSON kept: resumePhase is deliberately null, and the payload is in [__typename] wire shape. *)
  let bad_paused_graphql =
    parse_json
      {|{
        "data": {
          "planning": {
            "__typename": "PlanningSnapshot",
            "goals": [
              {
                "goalId": "g-bad",
                "criterionRevision": "rev-1",
                "title": "Bad",
                "measure": { "__typename": "GoalDoneWhenMeasure", "condition": "m" },
                "procedure": "p",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": "PAUSED", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewUnchecked", "unchecked": true }
              }
            ],
            "taskBacklog": { "todo": 0, "claimed": 0, "inProgress": 0, "awaitingVerification": 0, "done": 0, "cancelled": 0 }
          }
        }
      }|}
  in
  ignore
    (expect_err "reject paused goal missing resumePhase"
       (Wire_planning.decode_planning_graphql ~observed_at:t0 bad_paused_graphql)
      : string);
  (* POST /api/v1/goals/confirmation exact 7-key allowlist *)
  let confirm_json =
    Wire_goals.encode_goal_confirmation
      {
        goal_id = "goal-1";
        criterion_revision = "rev-3";
        request_id = "req-1";
        verification_run_id = "vrun-1";
        expected_workspace = { base_path = "/srv/masc"; masc_root = "/srv/masc/.masc" };
        expected_operator_id = "dancer";
        expected_runtime_instance_id = "srv-84bc6b04";
      }
  in
  Alcotest.(check (list string)) "goal confirmation exact allowlist"
    [
      "criterion_revision"; "expected_operator_id";
      "expected_runtime_instance_id"; "expected_workspace";
      "goal_id"; "request_id"; "verification_run_id";
    ]
    (assoc_keys confirm_json);
  (* Task missing priority MUST fail (zero silent default) *)
  ignore
    (expect_err "reject task missing priority"
       (Wire_tasks.decode_task (parse_json {|{ "id": "t-1", "title": "No prio", "status": "todo" }|}))
      : string);
  let task_linked =
    expect_ok "linked task"
      (Wire_tasks.decode_task
         (parse_json
            {|{
              "id": "task-10", "title": "Verify", "priority": 2, "goal_id": "goal-1",
              "status": "awaiting_verification", "assignee": "m2", "started_at": "2026-11-21T18:00:00Z", "submitted_at": "2026-11-21T18:30:00Z", "verification_id": "ver-99"
            }|}))
  in
  ignore (expect_err "already linked refused" (Wire_tasks.check_goal_link_assignable task_linked) : string);
  (* A row's unanswered rejection. Absent and null are none; the commit time
     and the delivery are read; any other shape does not decode. *)
  Alcotest.(check bool) "a row without the field carries no rejection" true
    (Option.is_none task_linked.Wire_tasks.unanswered_rejection);
  let row_with rejection =
    Wire_tasks.decode_task
      (parse_json
         (Printf.sprintf
            {|{ "id": "task-11", "title": "Sent back", "priority": 2,
                "status": "in_progress", "assignee": "m2",
                "started_at": "2026-11-21T18:00:00Z",
                "unanswered_rejection": %s }|}
            rejection))
  in
  let rejection_of label rejection =
    (expect_ok label (row_with rejection)).Wire_tasks.unanswered_rejection
  in
  Alcotest.(check bool) "null is no rejection" true
    (Option.is_none (rejection_of "null rejection" "null"));
  Alcotest.(check bool) "a delivered rejection" true
    (rejection_of "delivered rejection"
       {|{ "verification_id": "vrf-1",
           "authority": { "kind": "system_llm_agent", "actor": "run-1" },
           "committed_at": "2026-11-22T00:00:00Z", "delivery": "delivered" }|}
     = Some
         { Wire_tasks.committed_at = "2026-11-22T00:00:00Z"
         ; delivery = Wire_tasks.Delivered
         });
  Alcotest.(check bool) "a rejection still to be delivered" true
    (rejection_of "waiting rejection"
       {|{ "committed_at": "2026-11-22T00:00:00Z", "delivery": "awaiting_delivery" }|}
     = Some
         { Wire_tasks.committed_at = "2026-11-22T00:00:00Z"
         ; delivery = Wire_tasks.Awaiting_delivery
         });
  List.iter
    (fun (label, rejection) ->
      ignore (expect_err label (row_with rejection) : string))
    [ ( "reject an unknown delivery"
      , {|{ "committed_at": "2026-11-22T00:00:00Z", "delivery": "read" }|} )
    ; "reject a rejection without a delivery", {|{ "committed_at": "2026-11-22T00:00:00Z" }|}
    ; "reject a rejection without a commit time", {|{ "delivery": "delivered" }|}
    ; "reject a blank commit time", {|{ "committed_at": " ", "delivery": "delivered" }|}
    ; "reject a rejection that is not an object", {|"delivered"|}
    ];
  (* Verification requests with review state + strict verdict allowlist *)
  let ver_reqs =
    expect_ok "verification requests"
      (Wire_verification.decode_verification_snapshot
         (verification_graphql_page
            ~requests:[ verification_graphql_row ~evidence:[ "test.log" ] "RUNNING" ]
            ()))
  in
  Alcotest.(check int) "1 verification req" 1 (List.length ver_reqs.requests);
  Alcotest.(check (option int)) "no unreadable record is a count of zero" (Some 0)
    ver_reqs.coverage.unreadable_total;
  let recovered =
    expect_ok "recovered verification backlog"
      (Wire_verification.decode_verification_snapshot
         (verification_graphql_page ~backlog_recovery:"last durable backlog"
            ~awaiting_unresolved_total:7 ~unreadable_total:2 ~truncated:true ()))
  in
  Alcotest.(check bool) "recovery provenance" true
    (recovered.coverage.backlog_issue = Some (Wire_verification.Backlog_recovered "last durable backlog"));
  Alcotest.(check (option int)) "exact unresolved total outside the current page"
    (Some 7) recovered.coverage.awaiting_unresolved_total;
  Alcotest.(check (option int)) "unreadable records" (Some 2) recovered.coverage.unreadable_total;
  Alcotest.(check bool) "additional rows exist" true recovered.coverage.truncated;
  let verdict_json =
    Wire_verification.encode_verification_verdict ~task_id:"task-10"
      ~verification_id:"ver-99"
      ~verdict:(Wire_verification.Verdict_reject { reason = "missing test" })
      ~notes:(Some "please add")
  in
  Alcotest.(check (list string)) "verdict allowlist"
    [ "notes"; "reason"; "task_id"; "verdict"; "verification_id" ]
    (assoc_keys verdict_json);
  Alcotest.(check string) "verdict reject" "reject"
    (expect_ok "verdict" (Wire_common.required_nonblank_string verdict_json "verdict"));
  (* Schedules via GraphQL Query.scheduledAutomation page *)
  let scheds, next_cur =
    expect_ok "schedules"
      (Wire_schedules.decode_schedules_snapshot
         (parse_json
            {|{
              "data": {
                "scheduledAutomation": {
                  "__typename": "ScheduledAutomationPage",
                  "requestCount": 2,
                  "nextCursor": "cur-2",
                  "counts": { "due": 0 },
                  "wakeCounts": { "succeeded": 1, "failed": 0 },
                  "fsm": { "activeCount": 2 },
                  "requests": [
                    {
                      "scheduleInstanceId": "si-1",
                      "scheduleId": "sched-daily",
                      "status": "SCHEDULED",
                      "source": "OPERATOR_REQUEST",
                      "scheduledBy": { "actorId": "op-1" },
                      "requestedAt": 1795173500.0,
                      "createdAt": 1795173500.0,
                      "editedAt": null,
                      "dueAt": 1795260000.0,
                      "nextDueAt": 1795260000.0,
                      "recurrenceKind": "cron",
                      "recurrenceSummary": "0 9 * * *",
                      "payloadKind": "masc.keeper_wake",
                      "payloadSupport": "SUPPORTED",
                      "payloadTarget": "wkbl-growth",
                      "payloadKeeperName": "wkbl-growth",
                      "payloadSummary": "Daily standup",
                      "definition": {
                        "__typename": "ScheduleKeeperWakeDefinition",
                        "message": "Run the daily standup"
                      },
                      "lastWake": {
                        "dueAt": 1795173600.0,
                        "startedAt": 1795173600.0,
                        "finishedAt": 1795173605.0,
                        "status": "SUCCEEDED",
                        "error": null,
                        "keeperReactionEvidence": null
                      },
                      "keeperQueueEvidence": null,
                      "runnerHold": null
                    },
                    {
                      "scheduleInstanceId": "si-2",
                      "scheduleId": "sched-no-preview",
                      "status": "SCHEDULED",
                      "source": "OPERATOR_REQUEST",
                      "scheduledBy": { "actorId": "op-1" },
                      "requestedAt": 1795173500.0,
                      "createdAt": null,
                      "editedAt": null,
                      "dueAt": 1795260000.0,
                      "nextDueAt": null,
                      "recurrenceKind": "one_shot",
                      "recurrenceSummary": "once",
                      "payloadKind": "masc.keeper_wake",
                      "payloadSupport": "SUPPORTED",
                      "payloadTarget": null,
                      "payloadKeeperName": null,
                      "payloadSummary": null,
                      "definition": {
                        "__typename": "ScheduleOpaquePayloadDefinition",
                        "kind": "masc.keeper_wake"
                      },
                      "lastWake": null,
                      "keeperQueueEvidence": null,
                      "runnerHold": null
                    }
                  ]
                }
              }
            }|}))
  in
  Alcotest.(check (list string)) "both schedule identities survive an opaque payload definition"
    [ "sched-daily"; "sched-no-preview" ]
    (List.map (fun (row : Wire_schedules.schedule_row) -> row.schedule_id) scheds);
  let previews =
    List.map
      (fun (row : Wire_schedules.schedule_row) ->
        Option.bind row.observation (fun observation -> observation.payload_text))
      scheds
  in
  Alcotest.(check bool) "only KeeperWakeDefinition payloads have a prompt preview" true
    (previews = [ Some (Wire_schedules.Schedule_prompt "Run the daily standup"); None ]);
  Alcotest.(check (option string)) "next cursor" (Some "cur-2") next_cur;
  (* GraphQL ScheduledAutomationUnavailable is a failed read, not "no schedules". *)
  Alcotest.(check string) "unreadable schedule store is an error"
    "schedule store read failed: lock timeout"
    (expect_err "schedule store unavailable"
       (Wire_schedules.decode_schedules_snapshot
          (parse_json
             {|{
               "data": {
                 "scheduledAutomation": {
                   "__typename": "ScheduledAutomationUnavailable",
                   "detail": "schedule store read failed: lock timeout"
                 }
               }
             }|})));
  let unreadable =
    expect_ok "unreadable backlog receipt"
      (Wire_verification.decode_verification_snapshot
         (verification_graphql_page ~backlog_error:"backlog file corrupt"
            ~awaiting_unresolved_total:0 ~unreadable_total:2 ()))
  in
  Alcotest.(check bool) "unreadable backlog keeps the reason and independent scan count" true
    (unreadable.coverage.backlog_issue = Some (Wire_verification.Backlog_unreadable "backlog file corrupt")
     && unreadable.coverage.unreadable_total = Some 2);
  (* Ask answer uses "name" and tagged response *)
  let ask_ans =
    Wire_approvals.encode_ask_answer ~keeper:"wkbl-growth" ~ask_id:"ask-1"
      ~answers:[ ("q1", Wire_approvals.Ask_chose [ "c1" ]); ("q2", Wire_approvals.Ask_wrote "yes") ]
      ()
  in
  Alcotest.(check string) "ask answer name" "wkbl-growth"
    (expect_ok "name" (Wire_common.required_nonblank_string ask_ans "name"));
  (* Tool approvals GET reads the GraphQL answer, POST uses name + tool_call_id + approval_id + decision *)
  let approvals =
    expect_ok "tool approvals"
      (Wire_approvals.decode_tool_approvals
         (parse_json
            {|{
              "data": { "keeperToolApprovals": [
                { "keeperName": "k1", "toolCallId": "tc-1", "approvalId": "ap-1", "tool": "bash", "args": "{}", "question": "ok?", "because": "shell", "askedAt": 1795252000.0, "timeoutSec": 60.0 }
              ] }
            }|}))
  in
  Alcotest.(check int) "1 pending approval" 1 (List.length approvals);
  let ap_dec =
    Wire_approvals.encode_tool_approval_decision ~keeper:"k1" ~tool_call_id:"tc-1"
      ~approval_id:"ap-1" ~decision:Wire_approvals.Tool_deny ()
  in
  Alcotest.(check string) "decision deny" "deny"
    (expect_ok "decision" (Wire_common.required_nonblank_string ap_dec "decision"));
  (* The tool-approval answer, with the fields the route writes in
     server_routes_http_keeper_control.ml. *)
  let approval_answer ~settled ~remembered =
    Wire_approvals.decode_tool_approval_outcome
      (`Assoc
        [
          ("settled", `Bool settled);
          ("remembered", `Bool remembered);
          ("decision", `String "approve");
          ("actor", `String "operator");
        ])
  in
  Alcotest.(check bool) "settled answer" true
    (match
       expect_ok "settled" (approval_answer ~settled:true ~remembered:false)
     with
    | Wire_approvals.Tool_approval_settled -> true
    | Wire_approvals.Tool_approval_remembered | Wire_approvals.Tool_approval_no_waiting_call
      ->
        false);
  Alcotest.(check bool) "remembered answer" true
    (match
       expect_ok "remembered" (approval_answer ~settled:false ~remembered:true)
     with
    | Wire_approvals.Tool_approval_remembered -> true
    | Wire_approvals.Tool_approval_settled | Wire_approvals.Tool_approval_no_waiting_call
      ->
        false);
  Alcotest.(check bool) "answer no call took" true
    (match
       expect_ok "no waiting call"
         (approval_answer ~settled:false ~remembered:false)
     with
    | Wire_approvals.Tool_approval_no_waiting_call -> true
    | Wire_approvals.Tool_approval_settled | Wire_approvals.Tool_approval_remembered ->
        false);
  ignore
    (expect_err "settled and remembered"
       (approval_answer ~settled:true ~remembered:true));
  (* Real Candle Ledger (GraphQL Query.candleLedger): MISSING, nullable halfLifeSec, all 15 event kinds *)
  let candle_path = Wire_candle.candle_ledger_path ~limit:50 () in
  Alcotest.(check bool) "candle_ledger_path uses GET /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" candle_path);
  Alcotest.(check bool) "candle_ledger_path <= 7500B" true
    (String.length candle_path <= 7500);
  let mk_candle_ev ~seq ~at_unix ~kind ?(goal_id = "null") ?(title = "null")
      ?(keeper = "null") ?(from_keeper = "null") ?(to_keeper = "null")
      ?(item = "null") ?(slot = "null") ?(choice = "null")
      ?(equipped = "null") ?(amount_milli = "null") ?(total_milli = "null")
      ?(reason = "null") ?(unattributed_reason = "null") ?(due_date = "null")
      ?(observation = "null") ?(diagnostic_hint = "null")
      ?(linked_task_count = "null") ?(candidate_task_count = "null")
      ?(candidate_keeper_count = "null") ?(task_count = "null")
      ?(half_life = "null") ?(allocations = "[]") () =
    Printf.sprintf
      {|{
        "seq": %d, "atUnix": %.1f, "kind": %S,
        "goalId": %s, "title": %s, "keeper": %s,
        "fromKeeper": %s, "toKeeper": %s, "item": %s,
        "slot": %s, "choice": %s, "equipped": %s,
        "amountMilli": %s, "totalMilli": %s, "reason": %s,
        "unattributedReason": %s, "dueDate": %s, "observation": %s,
        "diagnosticHint": %s, "linkedTaskCount": %s,
        "candidateTaskCount": %s, "candidateKeeperCount": %s,
        "taskCount": %s, "halfLife": %s, "allocations": %s
      }|}
      seq at_unix kind goal_id title keeper from_keeper to_keeper item slot
      choice equipped amount_milli total_milli reason unattributed_reason
      due_date observation diagnostic_hint linked_task_count
      candidate_task_count candidate_keeper_count task_count half_life
      allocations
  in
  let candle_events_json =
    String.concat ","
      [ mk_candle_ev ~seq:1 ~at_unix:1.0 ~kind:"PAID" ~goal_id:{|"g1"|}
          ~total_milli:{|"500"|}
          ~allocations:
            {|[{"keeper":"k1","amountMilli":"500","weight":1}]|} ()
      ; mk_candle_ev ~seq:2 ~at_unix:2.0 ~kind:"PURCHASED" ~keeper:{|"k1"|}
          ~item:{|"hat"|} ~amount_milli:{|"100"|} ~equipped:"true" ()
      ; mk_candle_ev ~seq:3 ~at_unix:3.0 ~kind:"GRANTED" ~keeper:{|"k1"|}
          ~amount_milli:{|"500"|} ~reason:{|"bonus"|} ()
      ; mk_candle_ev ~seq:4 ~at_unix:4.0 ~kind:"GIFTED" ~from_keeper:{|"k1"|}
          ~to_keeper:{|"k2"|} ~amount_milli:{|"50"|} ~reason:{|"thanks"|} ()
      ; mk_candle_ev ~seq:5 ~at_unix:5.0 ~kind:"GIFTED_ITEM"
          ~from_keeper:{|"k1"|} ~to_keeper:{|"k2"|} ~item:{|"hat"|} ()
      ; mk_candle_ev ~seq:6 ~at_unix:6.0 ~kind:"EQUIPPED" ~keeper:{|"k2"|}
          ~slot:{|"head"|} ~choice:{|"hat"|} ()
      ; mk_candle_ev ~seq:7 ~at_unix:7.0 ~kind:"HALF_LIFE_SET"
          ~half_life:
            {|{"mode":"DECAY","halfLifeHours":168,"halfLifeSec":604800.0}|} ()
      ; mk_candle_ev ~seq:8 ~at_unix:8.0 ~kind:"SNAPSHOT" ~goal_id:{|"g1"|}
          ~title:{|"Goal 1"|} ~linked_task_count:"2" ()
      ; mk_candle_ev ~seq:9 ~at_unix:9.0 ~kind:"PAYOUT_OWED" ~goal_id:{|"g1"|}
          ()
      ; mk_candle_ev ~seq:10 ~at_unix:10.0 ~kind:"CANDIDATES" ~goal_id:{|"g1"|}
          ~observation:{|"candidates"|} ~candidate_task_count:"2"
          ~candidate_keeper_count:"1" ()
      ; mk_candle_ev ~seq:11 ~at_unix:11.0 ~kind:"CANDIDATES_FENCED"
          ~goal_id:{|"g2"|} ~observation:{|"backlog_fenced"|}
          ~candidate_task_count:"0" ~candidate_keeper_count:"0" ()
      ; mk_candle_ev ~seq:12 ~at_unix:12.0 ~kind:"CANDIDATE_WINDOW_HELD"
          ~goal_id:{|"g1"|} ~task_count:"1" ()
      ; mk_candle_ev ~seq:13 ~at_unix:13.0 ~kind:"CANDIDATE_WINDOW_RELEASED"
          ~goal_id:{|"g1"|} ()
      ; mk_candle_ev ~seq:14 ~at_unix:14.0 ~kind:"UNATTRIBUTED"
          ~goal_id:{|"g2"|} ~unattributed_reason:{|"NO_CANDIDATES"|}
          ~observation:{|"backlog_fenced"|}
          ~diagnostic_hint:{|"0 tasks linked"|} ()
      ; mk_candle_ev ~seq:15 ~at_unix:15.0 ~kind:"PAYOUT_FAILED"
          ~goal_id:{|"g2"|} ~due_date:{|"2026-11-22"|} ()
      ]
  in
  let candle_json =
    parse_json
      (Printf.sprintf
         {|{
           "data": {
             "candleLedger": {
               "__typename": "CandleLedgerReady",
               "ledgerState": "MISSING",
               "totalEvents": 15,
               "balanceError": null,
               "policy": {
                 "configuration": "ENABLED",
                 "disabledReason": null,
                 "pricingMode": "FIXED",
                 "halfLife": { "mode": "OFF", "halfLifeHours": null, "halfLifeSec": null }
               },
               "supply": {
                 "issuedMilli": "1000",
                 "burnedMilli": "200",
                 "circulatingMilli": "800",
                 "totalSupplyMilli": "800",
                 "activeKeepers": 1
               },
               "diagnostics": {
                 "unattributedCount": 1,
                 "backlogFencedCount": 1,
                 "zeroLinkedTasksGoals": 1,
                 "heldWindowsCount": 0
               },
               "balances": [
                 { "keeper": "k1", "balanceMilli": "800", "decayedMilli": "800", "lastEventUnix": null, "ownedItems": [] }
               ],
               "recentEvents": [%s]
             }
           }
         }|}
         candle_events_json)
  in
  let cl = expect_ok "candle ledger 15 events" (Wire_candle.decode_candle_ledger candle_json) in
  Alcotest.(check bool) "ledger_state missing" true (cl.ledger_state = Wire_candle.Ledger_missing);
  Alcotest.(check (option (float 0.001))) "nullable half_life_sec" None cl.half_life_sec;
  Alcotest.(check int) "all 15 candle event kinds decoded" 15 (List.length cl.recent_events);
  let unavail_candle_json =
    parse_json
      {|{ "data": { "candleLedger": { "__typename": "CandleLedgerUnavailable", "reason": "ledger corrupt" } } }|}
  in
  (match
     expect_ok "candle ledger unavailable union"
       (Wire_candle.decode_candle_ledger_read unavail_candle_json)
   with
   | Wire_candle.Candle_ledger_unavailable { reason } ->
       Alcotest.(check string) "unavailable reason" "ledger corrupt" reason
   | Wire_candle.Candle_ledger_ready _ ->
       Alcotest.fail "expected Candle_ledger_unavailable")

(* 4. Board, Wiki (all 5 endpoints), World Memory, Keeper+World Memory Diff, Act_skip_line *)
let test_wire_knowledge () =
  let board_json =
    parse_json
      {|{
        "data": {
          "boardPosts": {
            "posts": [
              {
                "postId": "p-2", "title": "Release check", "body": "All pass", "author": "k1",
                "authorKarma": 42, "postKind": "HUMAN", "visibility": "PUBLIC", "audience": null,
                "isSignal": true, "hearth": "ops", "pinned": false, "votes": 4, "replyCount": 3,
                "createdAt": 1795252000.0, "updatedAt": 1795252010.0,
                "closed": null, "flair": null, "reactions": [], "attachments": [],
                "metaJson": null, "successionChainRootId": "p-root-1", "chainDepth": 3
              }
            ],
            "count": 1, "hasMore": false, "sortBy": "RECENT", "signalOnly": true,
            "filteredOutCount": 0, "signalScanTruncated": false
          }
        }
      }|}
  in
  let feed = expect_ok "board feed" (Wire_board.decode_board_feed ~observed_at:t0 board_json) in
  let p = List.hd feed.posts in
  Alcotest.(check bool) "board_list_path uses GET /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (Wire_board.board_list_path ()));
  Alcotest.(check bool) "board_post_path uses GET /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (Wire_board.board_post_path ~post_id:"p-2" ()));
  Alcotest.(check bool) "HUMAN postKind -> Human_post" true
    (p.post_kind = Some Wire_board.Human_post);
  Alcotest.(check bool) "PUBLIC visibility -> Vis_public" true
    (p.visibility = Some Wire_board.Vis_public);
  Alcotest.(check int) "replyCount -> comment_count" 3 p.comment_count;
  Alcotest.(check (option int)) "chain_depth" (Some 3) p.chain_depth;
  (* The index as the GraphQL field answers: a count row for every lint kind *)
  let wiki_index_json ?(pages_total = 2) ?(first_kind = "BROKEN_LINK") () =
    let counts =
      String.concat ","
        (List.map
           (fun k ->
             Printf.sprintf {|{ "kind": %S, "count": %d }|} k
               (if String.equal k "UNREADABLE_PAGE" then 1 else 0))
           [ first_kind; "UNSUPPORTED_LINK"; "BROKEN_MEDIA_EMBED"; "BROKEN_WIKI_EMBED"
           ; "BROKEN_ARTIFACT_EMBED"; "INVALID_EMBED"; "UNSUPPORTED_EMBED"; "ORPHAN"
           ; "ORPHAN_UNCONFIRMED"; "MISSING_SOURCES"; "HEARSAY_ONLY"; "UNREADABLE_PAGE"
           ; "REVISION_LOG_GAP"; "REVISION_LOG_HOLE" ])
    in
    parse_json
      (Printf.sprintf
         {|{ "data": { "wikiIndex": {
           "pagesTotal": %d,
           "pages": {
             "edges": [
               { "cursor": "V2lraVBhZ2U6b3BzLXJ1bmJvb2s=", "node": {
                 "slug": "ops-runbook", "file": "ops-runbook.md", "title": "Ops Runbook",
                 "summary": "Steps", "source": "DIRECT_EXPERIENCE", "author": "k1",
                 "created": "2026-11-01", "updated": "2026-11-21", "revision": 3,
                 "tags": ["ops"], "backlinkCount": 2, "outgoingLinkCount": 1,
                 "sourcesCount": 1, "hearsayCount": 0, "sha256": "abc123"
               } }
             ]
           },
           "lint": {
             "counts": [%s],
             "orphans": ["lonely"],
             "duplicateTitleCandidates": []
           }
         } } }|}
         pages_total counts)
  in
  let wi = expect_ok "wiki index" (Wire_wiki.decode_wiki_index (wiki_index_json ())) in
  Alcotest.(check string) "wiki slug" "ops-runbook" (List.hd wi.pages).slug;
  Alcotest.(check bool) "the source reads as its constructor" true
    ((List.hd wi.pages).source = Wire_wiki.Source_direct_experience);
  Alcotest.(check int) "unreadable finding count" 1 wi.lint.counts.unreadable_page;
  Alcotest.(check int) "zero row stays zero" 0 wi.lint.counts.broken_link;
  Alcotest.(check (list string)) "orphans" [ "lonely" ] wi.lint.orphans;
  Alcotest.(check bool) "a negative page total is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_index (wiki_index_json ~pages_total:(-1) ())));
  Alcotest.(check bool) "a lint kind the TUI does not know is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_index
          (wiki_index_json ~first_kind:"KIND_FROM_A_NEWER_SERVER" ())));
  Alcotest.(check bool) "index read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_wiki.wiki_index_path);
  (* Wiki page detail as the GraphQL field answers it: an external link and an
     unchecked embed carry a null [exists] *)
  let wiki_page_json ?(link_kind = "EXTERNAL") ?(link_exists = "null")
      ?(link_shape = "null") () =
    parse_json
      (Printf.sprintf
         {|{ "data": { "wikiPage": {
           "slug": "ops-runbook", "file": "ops-runbook.md", "title": "Ops Runbook",
           "summary": "Steps", "source": "DIRECT_EXPERIENCE", "author": "k1",
           "created": "2026-11-01", "updated": "2026-11-21", "revision": 3,
           "tags": ["ops"], "sha256": "abc123",
           "detail": { "bodyMarkdown": "# Ops",
           "outgoingLinks": [
             { "text": "Docs", "kind": %S, "target": "https://example.com",
               "raw": "[Docs](https://example.com)", "line": 4,
               "exists": %s, "shape": %s }
           ],
           "embeds": [
             { "kind": "ARTIFACT", "target": "artifact-0123456789abcdef0123456789abcdef", "label": null, "syntax": "OBSIDIAN", "raw": "![[artifact:artifact-0123456789abcdef0123456789abcdef]]", "exists": null, "path": null },
             { "kind": "UNSUPPORTED", "target": "x", "label": null, "syntax": "OBSIDIAN", "raw": "![[nope:x]]", "exists": null, "path": null },
             { "kind": "MEDIA", "target": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "label": null, "syntax": "OBSIDIAN", "raw": "![[media:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa]]", "exists": null, "path": null }
           ],
           "backlinks": ["home"],
           "lintFindings": [
             { "kind": "BROKEN_LINK", "subject": "ops-runbook", "page": "ops-runbook",
               "file": null, "line": 4, "target": "gone.md", "form": null, "reason": null,
               "logRevision": null, "pageRevision": null, "missingRevision": null }
           ] }
         } } }|}
         link_kind link_exists link_shape)
  in
  let wp =
    expect_ok "wiki page"
      (Wire_wiki.decode_wiki_page_detail (wiki_page_json ()))
  in
  Alcotest.(check string) "the page name is the slug" "ops-runbook" wp.page;
  Alcotest.(check (list string)) "backlinks" [ "home" ] wp.backlinks;
  (match wp.lint_findings with
  | [ f ] ->
      Alcotest.(check bool) "a finding's kind reads as its constructor" true
        (f.kind = Wire_wiki.Broken_link)
  | findings -> Alcotest.failf "expected 1 finding, got %d" (List.length findings));
  (match List.map (fun (e : Wire_wiki.wiki_embed) -> e.target) wp.embeds with
  | [ artifact; unsupported; media ] ->
      (match artifact with
      | Wire_wiki.Embed_artifact { exists; _ } ->
          Alcotest.(check (option bool))
            "an artifact embed the server could not check keeps exists unknown" None exists
      | Wire_wiki.Embed_media _ | Wire_wiki.Embed_wiki _
      | Wire_wiki.Embed_invalid | Wire_wiki.Embed_unsupported ->
          Alcotest.fail "the first embed decodes as an artifact");
      (match unsupported with
      | Wire_wiki.Embed_unsupported -> ()
      | Wire_wiki.Embed_media _ | Wire_wiki.Embed_wiki _
      | Wire_wiki.Embed_artifact _ | Wire_wiki.Embed_invalid ->
          Alcotest.fail "an unknown scheme decodes as unsupported");
      (match media with
      | Wire_wiki.Embed_media { media = Media_unavailable; _ } -> ()
      | Wire_wiki.Embed_media _ ->
          Alcotest.fail "an unchecked media embed stays unavailable"
      | Wire_wiki.Embed_wiki _ | Wire_wiki.Embed_artifact _
      | Wire_wiki.Embed_invalid | Wire_wiki.Embed_unsupported ->
          Alcotest.fail "the third embed decodes as media")
  | targets -> Alcotest.failf "expected 3 embeds, got %d" (List.length targets));
  (match (List.hd wp.outgoing_links).target with
  | Wire_wiki.Link_external url ->
      Alcotest.(check string) "external link keeps its url" "https://example.com" url
  | Wire_wiki.Link_page _ | Wire_wiki.Link_own_file _
  | Wire_wiki.Link_invalid_name _ | Wire_wiki.Link_unsupported _ ->
      Alcotest.fail "an external link decodes as Link_external");
  Alcotest.(check bool) "a page link with no [exists] is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_page_detail (wiki_page_json ~link_kind:"PAGE" ())));
  Alcotest.(check bool) "an unsupported link of an unknown shape is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_page_detail
          (wiki_page_json ~link_kind:"UNSUPPORTED" ~link_shape:{|"banana"|} ())));
  (match
     Wire_wiki.decode_wiki_page_detail
       (wiki_page_json ~link_kind:"UNSUPPORTED" ~link_shape:{|"anchor"|} ())
   with
  | Ok page ->
      (match (List.hd page.outgoing_links).target with
      | Wire_wiki.Link_unsupported Wire_wiki.Unsupported_anchor -> ()
      | Wire_wiki.Link_unsupported _ | Wire_wiki.Link_page _
      | Wire_wiki.Link_own_file _ | Wire_wiki.Link_external _
      | Wire_wiki.Link_invalid_name _ ->
          Alcotest.fail "the anchor shape reads as Unsupported_anchor")
  | Error e -> Alcotest.fail ("an unsupported anchor link was refused: " ^ e));
  Alcotest.(check bool) "page read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_wiki.wiki_page_path ~page:"ops-runbook"));
  Alcotest.(check string) "the write stays on the REST route"
    "/api/v1/wiki/ops-runbook" (Wire_wiki.wiki_put_path ~page:"ops-runbook");
  (* Wiki log, search, put *)
  let wl =
    expect_ok "wiki log"
      (Wire_wiki.decode_wiki_log
         (parse_json
            {|{ "data": { "wikiLog": {
              "totalLines": 1, "unknownAction": 0, "unreadableLine": 0, "limit": 50,
              "entries": [{ "idx": 0, "writtenAt": 1795252000.0, "action": "create", "revision": 1, "page": "ops-runbook", "author": null, "note": "  " }]
            } } }|}))
  in
  Alcotest.(check (option string)) "log nullable author" None (List.hd wl.entries).author;
  Alcotest.(check (option string)) "log blank note reads as absent" None (List.hd wl.entries).note;
  Alcotest.(check (float 0.0)) "log written_at" 1795252000.0
    (List.hd wl.entries).written_at_unix;
  Alcotest.(check bool) "log with a negative revision is refused" true
    (Result.is_error
       (Wire_wiki.decode_wiki_log
          (parse_json
             {|{ "data": { "wikiLog": {
               "totalLines": 1, "unknownAction": 0, "unreadableLine": 0, "limit": 50,
               "entries": [{ "idx": 0, "writtenAt": 1.0, "action": "create", "revision": -1, "page": "p", "author": null, "note": null }]
             } } }|})));
  Alcotest.(check bool) "wiki log read names its limit as a variable" true
    (String.ends_with ~suffix:"&variables=%7B%22limit%22%3A30%7D"
       (Wire_wiki.wiki_log_path ~limit:30));
  let ws =
    expect_ok "wiki search"
      (Wire_wiki.decode_wiki_search
         (parse_json
            {|{ "data": { "wikiSearch": {
              "query": "ops", "limit": 30,
              "results": [{
                "page": {
                  "slug": "ops-runbook", "title": "Ops Runbook", "summary": "Steps", "source": "DIRECT_EXPERIENCE",
                  "updated": "2026-11-21", "revision": 3, "tags": ["ops"]
                },
                "score": 1.5, "matchTier": "WHOLE_QUERY",
                "snippets": [{ "line": 1, "text": "# Ops" }]
              }]
            } } }|}))
  in
  Alcotest.(check int) "search results" 1 (List.length ws.results);
  Alcotest.(check bool) "search source and tier are read from the enums" true
    (match ws.results with
     | [ r ] ->
         r.source = Wire_wiki.Source_direct_experience
         && r.match_tier = Wire_wiki.Tier_whole_query
     | _ -> false);
  Alcotest.(check bool) "search refuses a negative revision" true
    (Result.is_error
       (Wire_wiki.decode_wiki_search
          (parse_json
             {|{ "data": { "wikiSearch": {
               "query": "ops", "limit": 30,
               "results": [{
                 "page": {
                   "slug": "ops-runbook", "title": "Ops Runbook", "summary": "", "source": "RESEARCH",
                   "updated": "2026-11-21", "revision": -1, "tags": []
                 },
                 "score": 1.5, "matchTier": "EVERY_TERM",
                 "snippets": []
               }]
             } } }|})));
  Alcotest.(check bool) "search path asks for the query and the limit" true
    (let path = Wire_wiki.wiki_search_path ~query:"ops runbook" ~limit:30 in
     String.length path > 9
     && String.sub path 0 9 = "/graphql?"
     && String.ends_with ~suffix:"%7B%22limit%22%3A30%2C%22query%22%3A%22ops%20runbook%22%7D" path);
  let put_create =
    Wire_wiki.encode_wiki_put_request
      {
        expected_revision = None;
        expected_sha256 = None;
        title = "New";
        summary = "S";
        source = Wire_wiki.Source_research;
        tags = [];
        body = "hello";
        note = "create";
      }
  in
  Alcotest.(check bool) "put create omits expected_revision" false
    (Wire_common.has_field put_create "expected_revision");
  (* Real World Memory *)
  let world_claim_json id claim stage keeper category =
    Printf.sprintf
      {|{ "claimId": "%s", "claim": "%s", "stage": "%s", "supportingKeepers": ["%s"], "supportCount": 1, "category": "%s", "scope": "workspace" }|}
      id claim stage keeper category
  in
  let writer_json keeper state =
    Printf.sprintf
      {|{ "keeper": "%s", "state": "%s", "stopReason": null, "availableActs": [], "snapshotFile": null }|}
      keeper state
  in
  let world_mem =
    expect_ok "world memory"
      (Wire_world_memory.decode_world_memory
         (parse_json
            (Printf.sprintf
               {|{ "data": { "worldMemory": {
                "state": "AVAILABLE",
                "digest": null,
                "claims": [ %s, %s ],
                "edges": [],
                "conflicts": [{
                  "fromFactId": "c1", "toFactId": "c2", "reason": "Port conflict",
                  "members": [ %s, %s ]
                }],
                "writers": {
                  "errorCount": 0, "warnCount": 1,
                  "keepers": [ %s, %s, %s, %s ]
                }
              } } }|}
               (world_claim_json "c1" "OCaml 5.5" "CONSOLIDATED" "k1" "fact")
               (world_claim_json "c2" "8935" "WORKING" "k2" "net")
               (world_claim_json "c1" "OCaml 5.5" "CONSOLIDATED" "k1" "fact")
               (world_claim_json "c2" "8935" "WORKING" "k2" "net")
               (writer_json "k1" "IDLE") (writer_json "k2" "ASKING")
               (writer_json "k3" "RESTING") (writer_json "k4" "REFUSED_AT_BOTTOM"))))
  in
  Alcotest.(check int) "claims_count" 2 world_mem.claims_count;
  Alcotest.(check int) "no edges" 0 (List.length world_mem.edges);
  Alcotest.(check bool) "no digest is a missing briefing" true
    (world_mem.briefing.status = Wire_world_memory.Briefing_missing
     && world_mem.ledger_sha256 = None);
  (match world_mem.active_conflicts with
  | [ { conflict_id = "c1:c2"; description = "Port conflict"; member_count = 2;
        competing_claims =
          [ { keeper_id = "k1"; claim_sha256 = "c1"; claim = "OCaml 5.5";
              origin = "consolidated" };
            { keeper_id = "k2"; _ } ] } ] -> ()
  | _ -> Alcotest.fail "expected one conflict between c1 and c2");
  (* World Memory with a digest, edges and a stopped writer *)
  let world_mem_mvcc =
    expect_ok "world memory mvcc edges"
      (Wire_world_memory.decode_world_memory
         (parse_json
            (Printf.sprintf
               {|{ "data": { "worldMemory": {
                "state": "AVAILABLE",
                "digest": { "sha256": "dead", "text": "ok", "factCount": 2 },
                "claims": [ %s, %s ],
                "edges": [
                  { "fromFactId": "w1", "toFactId": "w2", "kind": "CONTRADICTS", "reason": "conflict" },
                  { "fromFactId": "w2", "toFactId": "w1", "kind": "REFINES", "reason": "narrows" }
                ],
                "conflicts": [],
                "writers": { "errorCount": 1, "warnCount": 0, "keepers": [{
                  "keeper": "k5", "state": "STOPPED", "stopReason": "log diverged",
                  "availableActs": ["RESUME", "ADOPT"],
                  "snapshotFile": { "kind": "PRESENT", "sha": "abc", "bytes": 12 }
                }] }
              } } }|}
               (world_claim_json "w1" "Policy A" "CANONICAL" "k1" "constraint")
               (world_claim_json "w2" "Policy B" "WORKING" "k2" "lesson"))))
  in
  Alcotest.(check string) "claim0 category" "constraint"
    (List.hd world_mem_mvcc.claims).category;
  Alcotest.(check string) "claim0 scope" "workspace"
    (List.hd world_mem_mvcc.claims).scope;
  Alcotest.(check int) "decoded 2 world edges" 2 (List.length world_mem_mvcc.edges);
  Alcotest.(check bool) "edge0 kind contradicts" true
    (Wire_world_memory.equal_world_edge_kind
       (List.hd world_mem_mvcc.edges).kind
       Wire_world_memory.World_edge_contradicts);
  Alcotest.(check bool) "a digest is the current briefing" true
    (world_mem_mvcc.briefing
     = { status = Wire_world_memory.Briefing_current; text = Some "ok";
         source_ids_count = 2 }
     && world_mem_mvcc.ledger_sha256 = Some "dead");
  (match world_mem_mvcc.librarian_writers with
  | Wire_world_memory.Writers_running
      { error_count = 1; keepers =
          [ { keeper = "k5"; state = Wire_world_memory.Writer_stopped "log diverged";
              available_act_tokens = [ "resume"; "adopt" ];
              snapshot_file =
                Some (Wire_world_memory.Snapshot_file_present { sha = "abc"; bytes = 12 }) } ];
        _ } -> ()
  | Wire_world_memory.Writers_none_in_process | Wire_world_memory.Writers_running _ ->
      Alcotest.fail "expected one stopped writer with its acts and snapshot file");
  ignore
    (expect_err "reject unknown world edge kind"
       (Wire_world_memory.decode_world_memory
          (parse_json
             {|{ "data": { "worldMemory": {
               "state": "AVAILABLE", "digest": null, "claims": [],
               "edges": [{ "fromFactId": "w1", "toFactId": "w2", "kind": "INVENTED_EDGE", "reason": "bad" }],
               "conflicts": [], "writers": null
             } } }|})));
  ignore
    (expect_err "reject a stopped writer without its reason"
       (Wire_world_memory.decode_world_memory
          (parse_json
             {|{ "data": { "worldMemory": {
               "state": "AVAILABLE", "digest": null, "claims": [], "edges": [],
               "conflicts": [],
               "writers": { "errorCount": 0, "warnCount": 0, "keepers": [{
                 "keeper": "k5", "state": "STOPPED", "stopReason": null,
                 "availableActs": [], "snapshotFile": null }] }
             } } }|})));
  (match world_mem.librarian_writers with
  | Wire_world_memory.Writers_running
      {
        keepers =
          [
            { state = Wire_world_memory.Writer_idle; _ };
            { state = Wire_world_memory.Writer_asking; _ };
            { state = Wire_world_memory.Writer_resting; _ };
            { state = Wire_world_memory.Writer_refused_at_bottom; _ };
          ];
        _;
      } ->
      ()
  | Wire_world_memory.Writers_none_in_process | Wire_world_memory.Writers_running _ ->
      Alcotest.fail "expected live idle/asking/resting/refused_at_bottom writer states");
  (* Real Keeper Memory Diff: nullable range, updated/retracted, retrieval_count, relation=revision, writer_status object *)
  let keeper_diff_fixture = parse_json
            {|{
              "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.45,
              "data": {
                "scope": { "kind": "keeper", "keeper": "k1" },
                "range": { "window": "24h", "from_rev": null, "to_rev": 3828, "from_unix": 1795165692.0, "to_unix": 1795252092.0 },
                "counts": { "total_facts_now": 10, "added": 1, "updated": 1, "retracted": 1, "invalidated": 0, "journal_failures_in_window": 0, "journal_quarantines_in_window": 0, "undecodable_journal_lines": 0 },
                "retrieval_heat": { "status": "complete", "hot": 4, "warm": 3, "cold": 2, "never_retrieved": 1, "total_events": 20, "unreadable_event_lines": 0 },
                "revisions": [{ "rev": 3828, "at_unix": 1795249100.0, "source": "librarian", "added": 1, "removed": 1, "invalidated": 0 }],
                "added": [{ "added_at_rev": 3828, "memory_id": "m1", "category": "ci", "origin": "derived", "text": "Fact A", "first_seen_unix": 1795249100.0, "last_seen_unix": 1795249100.0, "retrieval_count": 6, "last_retrieved_at_unix": null, "heat": "hot" }],
                "updated": [{
                  "relation": "revision", "at_rev": 3825,
                  "before": { "memory_id": "m0", "category": "ci", "origin": "derived", "text": "old", "first_seen_unix": 100.0, "last_seen_unix": 100.0, "retrieval_count": 0, "last_retrieved_at_unix": null, "heat": "never_retrieved" },
                  "after": { "memory_id": "m1", "category": "ci", "origin": "derived", "text": "new", "first_seen_unix": 200.0, "last_seen_unix": 200.0, "retrieval_count": 1, "last_retrieved_at_unix": 201.0, "heat": "hot" }
                }],
                "retracted": [{ "memory_id": "m-old", "category": "lane", "text": "gone", "removed_at_rev": 3821, "removed_by": "librarian", "drop_reason": null }],
                "invalidated": [],
                "writer_status": { "kind": "writer", "row": { "state": "resting" } }
              }
            }|} in
  let decode body = expect_ok "keeper memory diff" (Wire_memory_diff.decode_memory_diff body) in
  let kdiff = decode keeper_diff_fixture in
  let covered coverage =
    match keeper_diff_fixture with
    | `Assoc envelope -> (match List.assoc "data" envelope with
      | `Assoc data -> (decode (`Assoc (("data", `Assoc (("coverage", coverage) :: data)) :: List.remove_assoc "data" envelope))).body
      | _ -> Alcotest.fail "expected data object")
    | _ -> Alcotest.fail "expected envelope" in
  let folded = `Assoc ["through_seq", `Int 3; "min_revision", `Int 1; "max_revision", `Int 2;
                       "min_at", `Float 1.; "max_at", `Float 3.] in
  (match covered (`Assoc ["status", `String "complete"; "folded_detail", folded]) with
   | Wire_memory_diff.Keeper_diff { counts = { history_coverage = Some (Complete_with_retention f); _ }; _ } ->
     Alcotest.(check int) "recent complete response retains its historical boundary" 3 f.through_seq
   | _ -> Alcotest.fail "missing retention boundary");
  let partial = `Assoc ["status", `String "partial"; "folded_detail", folded; "retention_applies", `Bool true;
    "input_limited", `Bool true; "output_limited", `Bool true;
    "limit_causes", `List [`String "archive_bytes"; `String "result_rows"]; "conflicting_sequences", `Int 2;
    "missing_sequences", `List []; "unsequenced_in_window", `Int 0; "unplaced_in_revision_range", `Int 0;
    "unreadable_lines", `Int 1; "unresolved_successors", `Int 0; "snapshot_ahead", `Bool false; "snapshot_behind", `Bool false] in
  (match covered partial with
   | Wire_memory_diff.Keeper_diff { counts = { history_coverage = Some (Partial_history p); _ }; _ } ->
     Alcotest.(check bool) "range, cause and damaged versus conflicting records remain distinguishable" true
       (p.retention_applies && p.limit_causes = [Archive_bytes; Result_rows] && p.missing_sequences = []
        && p.unreadable_lines = 1 && p.conflicting_sequences = 2)
   | _ -> Alcotest.fail "missing partial history");
  (match kdiff.retrieval_heat with
   | Some heat -> Alcotest.(check int) "heat_hot" 4 heat.hot
   | None -> Alcotest.fail "expected observed retrieval heat");
  let incomplete_fixture =
    parse_json {|{
      "scope": { "kind": "keeper", "keeper": "k1" },
      "range": { "window": "24h" },
      "counts": { "total_facts_now": 1, "added": 1, "updated": 0, "retracted": 0, "invalidated": 0, "journal_failures_in_window": 0, "journal_quarantines_in_window": 0, "undecodable_journal_lines": 0 },
      "retrieval_heat": { "status": "incomplete", "inventory_unavailable": false, "failed_event_sources": 1, "failed_snapshots": 0, "unreadable_event_lines": 0 },
      "revisions": [],
      "added": [{ "added_at_rev": 1, "memory_id": "m1", "category": "ci", "origin": "derived", "text": "Fact A", "first_seen_unix": 1750000000.0, "retrieval_count": null, "last_retrieved_at_unix": null, "heat": null }],
      "updated": [],
      "retracted": [],
      "invalidated": []
    }|}
  in
  (match decode incomplete_fixture with
   | { retrieval_heat = None;
       body = Keeper_diff { added = [{ retrieval = None; _ }]; _ }; _ } -> ()
   | _ -> Alcotest.fail "the diff keeps the fact and leaves retrieval unobserved");
  (match kdiff.body with
  | Wire_memory_diff.Keeper_diff
      {
        writer_status =
          Some (Wire_memory_diff.Keeper_writer_active { state = Wire_world_memory.Writer_resting; _ });
        _;
      } ->
      ()
  | Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _ ->
      Alcotest.fail "expected Keeper_writer_active Writer_resting");
  (* POST /memory/act still decodes "store": "open" *)
  let act_ans =
    expect_ok "memory act open"
      (Wire_world_memory.decode_memory_act_answer ~status_code:200
         (parse_json {|{ "store": "open" }|}))
  in
  Alcotest.(check bool) "memory act done open" true
    (act_ans = Wire_world_memory.Memory_act_done Wire_world_memory.Writer_open);
  (* World scope diff *)
  let wdiff =
    expect_ok "world memory diff"
      (Wire_memory_diff.decode_memory_diff
         (parse_json
            {|{
              "scope": { "kind": "world" },
              "range": { "window": "24h", "from_rev": null, "to_rev": 5, "from_unix": 100.0, "to_unix": 200.0 },
              "counts": { "total_claims_now": 3, "added": 1, "updated": 1, "retracted": 0, "incomplete_batches": 0, "aborted_batches": 0 },
              "history": { "edge_changes": 2, "index_updates": 3, "digest_commits": 4, "missing_evidence": 5, "retained_from_seq": 2 },
              "retrieval_heat": { "status": "complete", "hot": 1, "warm": 0, "cold": 0, "never_retrieved": 2, "total_events": 1, "unreadable_event_lines": 0 },
              "unparseable_timestamps": 0,
              "revisions": [
                { "rev": 4, "batch_id": "b1", "fact_id": "f1", "recorded_at": "2026-11-21T18:00:00Z", "op": "added" },
                { "rev": 5, "batch_id": "b2", "fact_id": "f1", "recorded_at": "2026-11-21T18:10:00Z", "op": "updated" }
              ],
              "added": [{ "seq": 4, "batch_id": "b1", "fact_id": "f1", "summary": "New claim", "claim_text": "Original claim", "recorded_at": "2026-11-21T18:00:00Z", "payload": {} }],
              "updated": [{ "seq": 5, "fact_id": "f1", "summary": "Revised claim", "before_text": "Original claim", "claim_text": "Current claim", "recorded_at": "2026-11-21T18:10:00Z", "before": null, "after": {} }],
              "retracted": []
            }|}))
  in
  (match wdiff.body with
  | Wire_memory_diff.World_diff
      { counts = { total_claims_now = 3; added = 1; _ }
      ; history = Some { edge_changes = 2; index_updates = 3; digest_commits = 4; missing_evidence = 5; retained_from_seq = Some 2 }
      ; added = [{ claim_text = Some "Original claim"; _ }]
      ; updated = [{ before_text = Some "Original claim"; claim_text = Some "Current claim"; _ }]
      ; _
      } -> ()
  | Wire_memory_diff.Keeper_diff _ | Wire_memory_diff.World_diff _ ->
      Alcotest.fail "expected World_diff");
  (* Act_skip_line sends integer offset, NOT target *)
  let skip_req = Wire_world_memory.encode_memory_act_request (Wire_world_memory.Act_skip_line { offset = 128 }) in
  Alcotest.(check (list string)) "skip_line keys" [ "action"; "offset" ] (assoc_keys skip_req);
  Alcotest.(check int) "skip_line offset" 128
    (match json_field "offset" skip_req with
    | `Int n -> n
    | _ -> Alcotest.fail "expected int offset")

(* The server's embed lint kinds reach the TUI as GraphQL enum values, and the
   header counts an embed to nothing as broken. A kind the TUI has no value for
   fails the whole read instead of becoming a finding of an unknown kind. *)
let test_wiki_lint_embed_kinds_and_tally () =
  let lint_of body =
    parse_json
      (Printf.sprintf
         {|{ "data": { "wikiLint": {
           "pagesTotal": 1, "pagesUnreadable": 0, "logHoleSuppressed": false,
           "logUnknownAction": 0, "logUnreadableLine": 0,
           "counts": %s,
           "duplicateTitleCandidates": [
             { "pageA": "a", "titleA": "A", "pageB": "b", "titleB": "a", "reason": "exact_normalized_title" }
           ],
           "findings": %s
         } } }|}
         (fst body) (snd body))
  in
  let finding kind =
    Printf.sprintf
      {|{ "kind": %S, "subject": "p", "page": "p", "file": null, "line": 3,
          "target": "t", "form": null, "reason": null, "logRevision": null,
          "pageRevision": null, "missingRevision": null }|}
      kind
  in
  let counts =
    {|[ { "kind": "BROKEN_LINK", "count": 1 }, { "kind": "BROKEN_MEDIA_EMBED", "count": 2 },
        { "kind": "BROKEN_WIKI_EMBED", "count": 1 }, { "kind": "BROKEN_ARTIFACT_EMBED", "count": 1 },
        { "kind": "INVALID_EMBED", "count": 1 }, { "kind": "UNSUPPORTED_LINK", "count": 107 },
        { "kind": "ORPHAN_UNCONFIRMED", "count": 2 }, { "kind": "ORPHAN", "count": 1 } ]|}
  in
  let kinds_json =
    "["
    ^ String.concat ","
        (List.map finding
           [ "BROKEN_MEDIA_EMBED"; "BROKEN_WIKI_EMBED"; "BROKEN_ARTIFACT_EMBED"
           ; "INVALID_EMBED"; "UNSUPPORTED_EMBED" ])
    ^ "]"
  in
  let lint =
    expect_ok "wiki lint report"
      (Wire_wiki.decode_wiki_lint (lint_of (counts, kinds_json)))
  in
  let kinds = List.map (fun (f : Wire_wiki.wiki_lint_finding) -> f.kind) lint.findings in
  Alcotest.(check bool) "every embed kind decodes to its own constructor" true
    (kinds
     = Wire_wiki.
         [
           Broken_media_embed;
           Broken_wiki_embed;
           Broken_artifact_embed;
           Invalid_embed;
           Unsupported_embed;
         ]);
  Alcotest.(check int) "broken media embed count" 2 lint.counts.broken_media_embed;
  Alcotest.(check int) "a kind the list omits counts 0" 0 lint.counts.unsupported_embed;
  Alcotest.(check int) "duplicate count is the candidate list's length" 1
    lint.counts.duplicate_title_candidates;
  let tally = Wire_wiki.wiki_lint_tally lint.counts in
  Alcotest.(check (list int)) "duplicates, orphans, broken, other, informational"
    [ 1; 1; 5; 1; 109 ]
    [ tally.duplicates; tally.orphans; tally.broken; tally.other; tally.informational ];
  Alcotest.(check bool) "unsupported links are informational" true
    (Wire_wiki.wiki_lint_kind_is_informational Wire_wiki.Unsupported_link);
  Alcotest.(check bool) "unconfirmed orphans are informational" true
    (Wire_wiki.wiki_lint_kind_is_informational Wire_wiki.Orphan_unconfirmed);
  Alcotest.(check bool) "broken links are warnings" false
    (Wire_wiki.wiki_lint_kind_is_informational Wire_wiki.Broken_link);
  (* The shape the server sends: a row for every kind, and findings that carry
     the optional fields of a gap, a hole and an unreadable page. *)
  let all_kinds =
    [ "BROKEN_LINK"; "UNSUPPORTED_LINK"; "BROKEN_MEDIA_EMBED"; "BROKEN_WIKI_EMBED"
    ; "BROKEN_ARTIFACT_EMBED"; "INVALID_EMBED"; "UNSUPPORTED_EMBED"; "ORPHAN"
    ; "ORPHAN_UNCONFIRMED"; "MISSING_SOURCES"; "HEARSAY_ONLY"; "UNREADABLE_PAGE"
    ; "REVISION_LOG_GAP"; "REVISION_LOG_HOLE" ]
  in
  let full_counts =
    "["
    ^ String.concat ","
        (List.map
           (fun k ->
             Printf.sprintf {|{ "kind": %S, "count": %d }|} k
               (if String.equal k "REVISION_LOG_GAP" then 3 else 0))
           all_kinds)
    ^ "]"
  in
  let full_findings =
    {|[
      { "kind": "REVISION_LOG_GAP", "subject": "p", "page": "p", "file": null, "line": null,
        "target": null, "form": null, "reason": null, "logRevision": 4, "pageRevision": 2,
        "missingRevision": null },
      { "kind": "REVISION_LOG_HOLE", "subject": "p", "page": " p ", "file": null, "line": null,
        "target": null, "form": null, "reason": null, "logRevision": null, "pageRevision": null,
        "missingRevision": 3 },
      { "kind": "UNREADABLE_PAGE", "subject": "bad.md", "page": null, "file": "bad.md", "line": null,
        "target": null, "form": "  ", "reason": "no frontmatter", "logRevision": null,
        "pageRevision": null, "missingRevision": null }
    ]|}
  in
  let full =
    expect_ok "wiki lint report with a row for every kind"
      (Wire_wiki.decode_wiki_lint (lint_of (full_counts, full_findings)))
  in
  Alcotest.(check int) "log gap count" 3 full.counts.revision_log_gap;
  Alcotest.(check int) "zero rows stay zero" 0 full.counts.broken_link;
  (match full.findings with
   | [ gap; hole; unreadable ] ->
       Alcotest.(check (list (option int))) "gap carries both revisions"
         [ Some 4; Some 2 ] [ gap.log_revision; gap.page_revision ];
       Alcotest.(check (option int)) "hole carries the missing revision"
         (Some 3) hole.missing_revision;
       Alcotest.(check (option string)) "page is trimmed" (Some "p") hole.page;
       Alcotest.(check (option string)) "unreadable carries its file and reason"
         (Some "bad.md") unreadable.file;
       Alcotest.(check (option string)) "reason" (Some "no frontmatter") unreadable.reason;
       Alcotest.(check (option string)) "a blank form is absent" None unreadable.form
   | _ -> Alcotest.fail "expected three findings");
  let refused label body =
    ignore (expect_err label (Wire_wiki.decode_wiki_lint (lint_of body)))
  in
  refused "a blank subject"
    (counts, {|[ { "kind": "ORPHAN", "subject": " ", "page": null, "file": null, "line": null,
        "target": null, "form": null, "reason": null, "logRevision": null,
        "pageRevision": null, "missingRevision": null } ]|});
  refused "a kind from a newer server" (counts, "[" ^ finding "KIND_FROM_A_NEWER_SERVER" ^ "]");
  refused "a repeated count kind"
    ({|[ { "kind": "ORPHAN", "count": 1 }, { "kind": "ORPHAN", "count": 2 } ]|}, "[]");
  refused "a negative count" ({|[ { "kind": "ORPHAN", "count": -1 } ]|}, "[]");
  Alcotest.(check bool) "lint read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_wiki.wiki_lint_path)

(* 5. Wire_runtime: $0 Sub/$0 Exhausted/? Unreported, real paths, nested probe, browser-lane, clients *)
let test_wire_runtime () =
  Alcotest.(check bool) "efficiency read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_runtime.keeper_efficiency_path);
  Alcotest.(check bool) "runtime probe read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_runtime.runtime_probe_path ~force:false ()));
  Alcotest.(check string) "browser lane path"
    "/api/v1/dashboard/browser-lane/clients" Wire_runtime.browser_lane_path;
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
            "standing": null, "accountFactNotedAt": null
          },
          {
            "label": "account", "scopeId": "openrouter-empty",
            "credentialSource": { "__typename": "RuntimeAccountCredentialProviderRow", "provider": "openrouter" },
            "runtimeIds": [], "credentialState": "CONFIGURED",
            "providers": [ { "providerId": "openrouter", "displayName": "OpenRouter" } ],
            "usage": { "__typename": "RuntimeAccountUsageReported", "windows": [
              { "limitId": "credits", "window": { "__typename": "UsageWindowKindLabel", "label": "balance" },
                "role": "GATES_MODEL_CALLS", "source": "OPENROUTER_CREDITS_READ",
                "utilization": { "__typename": "UsageUtilizationCreditBalance", "currency": "USD", "total": 50.0, "remaining": 0.0 },
                "resetsAt": null, "observedAt": 1795252000.0 } ] },
            "standing": null, "accountFactNotedAt": null
          },
          {
            "label": "account", "scopeId": "local-ollama",
            "credentialSource": { "__typename": "RuntimeAccountCredentialProviderRow", "provider": "ollama" },
            "runtimeIds": [], "credentialState": "NOT_REQUIRED",
            "providers": [ { "providerId": "ollama", "displayName": "Ollama" } ],
            "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1795200000.0 },
            "standing": null, "accountFactNotedAt": null
          }
        ] } }|}
  in
  let u = expect_ok "provider usage windows" (Wire_runtime.decode_provider_usage_windows usage_json) in
  (match u.accounts with
  | [ sub; exh; unrep ] ->
      Alcotest.(check string) "$0 Sub" "$0 Sub" (Format_val.format_cost sub.cost_state ~lang:Say.Lang_en);
      Alcotest.(check string) "$0 Exhausted" "$0 Exhausted" (Format_val.format_cost exh.cost_state ~lang:Say.Lang_en);
      Alcotest.(check string) "? Unreported" "? Unreported" (Format_val.format_cost unrep.cost_state ~lang:Say.Lang_en)
  | _ -> Alcotest.fail "expected 3 usage accounts");
  (* GraphQL Query.runtimeProbe answer *)
  let probe_json =
    parse_json
      {|{ "data": { "runtimeProbe": {
        "generatedAt": "2026-11-21T18:00:00Z",
        "cacheTtlSec": 300.0,
        "cacheAgeSec": 12.0,
        "cacheHit": true,
        "refreshState": "FRESH",
        "probe": {
          "status": "DEGRADED",
          "summary": { "runtimes": 2, "probed": 2, "reachable": 1, "failed": 1, "skipped": 0, "defaultRuntimeId": "rt-active" },
          "providers": [
            { "runtimeId": "rt-active", "transport": "HTTP", "status": "REACHABLE", "reachable": true, "httpStatus": 200, "latencyMs": 42.0, "error": null, "checkedAt": "2026-11-21T18:00:00Z" },
            { "runtimeId": "rt-outside", "transport": "HTTP", "status": "AUTH_FAILED", "reachable": false, "httpStatus": 401, "latencyMs": null, "error": "401", "checkedAt": "2026-11-21T18:00:00Z" }
          ],
          "errors": ["rt-outside 401"],
          "observations": [],
          "limitations": []
        }
      } } }|}
  in
  let probe = expect_ok "runtime probe" (Wire_runtime.decode_runtime_probe probe_json) in
  let lanes = [ { Wire_runtime.id = "default"; declared = true; runtime_ids = [ "rt-active" ] } ] in
  let active_p, outside_p = Wire_runtime.partition_probe_by_active_lanes ~lanes probe in
  Alcotest.(check int) "active lane probes" 1 (List.length active_p);
  Alcotest.(check int) "outside lane probes" 1 (List.length outside_p);
  (* Real /api/v1/dashboard/browser-lane/clients & GraphQL Query.mcpClients *)
  let bl =
    expect_ok "browser lane"
      (Wire_runtime.decode_browser_lane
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
    (String.starts_with ~prefix:"/graphql?query=" Wire_runtime.mcp_clients_path);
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
      (Wire_runtime.decode_mcp_clients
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
      (Wire_runtime.decode_mcp_clients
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
     Wire_runtime.decode_mcp_clients
       (parse_json {|{ "errors": [{ "message": "forbidden" }] }|})
   with
   | Error msg -> Alcotest.(check string) "graphql error message" "forbidden" msg
   | Ok _ -> Alcotest.fail "expected GraphQL errors envelope to fail closed");
  (* Hand JSON kept: lastSeen is deliberately not a timestamp, the malformed input under test. *)
  (match
     Wire_runtime.decode_mcp_clients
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
             {|{"data":{"sandboxes":{"__typename":"SandboxFleetPending","pending":true}}}|}))
   with
  | Wire_infra.Sandboxes_fleet_pending -> ()
  | Wire_infra.Sandboxes_fleet_ready _ | Wire_infra.Sandboxes_fleet_unavailable _ ->
      Alcotest.fail "expected Sandboxes_fleet_pending");
  (match
     expect_ok "sandboxes unavailable"
       (Wire_infra.decode_sandboxes_fleet_read ~observed_at:t0
          (parse_json
             {|{"data":{"sandboxes":{"__typename":"SandboxFleetUnavailable","message":"probe failed"}}}|}))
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

(* 7. Wire_config: Pref_board_sort "sort", real /config/schema categories, Set_string_array "value", diff_hunks *)
let test_wire_config () =
  let pref_sort = Wire_config.encode_tui_preference_change (Wire_config.Pref_board_sort "hot") in
  Alcotest.(check string) "Pref_board_sort sends key 'sort'" "hot"
    (expect_ok "sort" (Wire_common.required_nonblank_string pref_sort "sort"));
  let schema_json =
    parse_json
      {|{
        "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.5,
        "data": {
          "target": "runtime",
          "file_exists": true,
          "file_sha256": "a19d4e7f",
          "categories": [
            {
              "id": "runtime_providers",
              "title": "Runtime & Providers",
              "field_count": 2,
              "fields": [
                {
                  "table": "providers.openrouter",
                  "key": "api_key",
                  "full_key": "providers.openrouter.api_key",
                  "type": "secret",
                  "secret": true,
                  "writable": true,
                  "current_value": { "kind": "secret_state", "configured": true, "masked": "[REDACTED]", "source": "env:OPENROUTER_API_KEY" },
                  "default_value": null,
                  "provenance": "env_override",
                  "value_state": "inherited",
                  "reload_scope": "hot_reload",
                  "description": "OpenRouter API key"
                },
                {
                  "table": "",
                  "key": "port",
                  "full_key": "MASC_PORT",
                  "env": "MASC_PORT",
                  "type": "integer",
                  "range": { "kind": "integer", "min_inclusive": 1024, "max_inclusive": 65535 },
                  "secret": false,
                  "writable": false,
                  "current_value": "8935",
                  "default_value": "8935",
                  "provenance": "project",
                  "value_state": "written_as_shipped",
                  "shipped_value": "8935",
                  "reload_scope": "restart_required",
                  "description": "Listen port"
                }
              ]
            }
          ]
        }
      }|}
  in
  let sc = expect_ok "config schema" (Wire_config.decode_config_schema schema_json) in
  let sec = List.hd sc.sections in
  Alcotest.(check bool) "tab mapping" true
    (Wire_config.settings_tab_of_category sec.category = Nav.Settings_providers_models);
  let f1 = List.nth sec.fields 1 in
  Alcotest.(check string) "empty table permitted for env-only key" "" f1.table;
  Alcotest.(check bool) "stringified integer current_value decoded as Val_int" true
    (f1.value = Wire_config.Val_int 8935);
  (* Raw string on a secret field MUST be rejected! *)
  let unredacted =
    parse_json
      {|{
        "target": "runtime", "file_exists": true, "file_sha256": "abc",
        "categories": [{
          "id": "runtime_providers", "title": "Leak", "field_count": 1,
          "fields": [{
            "table": "providers", "key": "api_key", "full_key": "providers.api_key",
            "type": "secret", "secret": true, "writable": true,
            "current_value": "sk-RAW-LEAK", "default_value": null,
            "provenance": "project", "value_state": "written_unshipped", "reload_scope": "hot_reload", "description": "k"
          }]
        }]
      }|}
  in
  ignore (expect_err "reject raw unredacted secret" (Wire_config.decode_config_schema unredacted) : string);
  (* Set_string_array MUST send "value" key *)
  let patch_req =
    Wire_config.encode_patch_request
      {
        target = Wire_config.Target_keeper "wkbl-growth";
        keeper_name = None;
        expected_sha256 = Some "a19d4e7f";
        dry_run = true;
        ops = [ Wire_config.Set_string_array { table = "keeper"; key = "tags"; values = [ "a"; "b" ] } ];
      }
  in
  let ops_list =
    match json_field "ops" patch_req with
    | `List l -> l
    | _ -> Alcotest.fail "expected ops array"
  in
  Alcotest.(check bool) "set_string_array uses key 'value'" true
    (Wire_common.has_field (List.hd ops_list) "value");
  let receipt =
    parse_json
      {|{
        "applied": false, "dry_run": true, "target": "keepers/wkbl-growth.toml",
        "changed": true, "before_sha256": "a19d4e7f", "new_sha256": "bbccdd",
        "snapshot_id": null, "reload_scope": "next_turn",
        "unified_diff": "--- a\n+++ b\n@@ -1,1 +1,1 @@\n-old\n+new",
        "diff_hunks": [{ "old_start": 1, "old_count": 1, "new_start": 1, "new_count": 1, "header": "@@ -1,1 +1,1 @@", "lines": ["-old", "+new"] }],
        "validation_warnings": []
      }|}
  in
  let patch_resp = expect_ok "patch response" (Wire_config.decode_patch_response receipt) in
  let fields = Yojson.Safe.Util.to_assoc receipt in
  let unsupported =
    `Assoc (("reload_scope", `String "live_applied") :: List.remove_assoc "reload_scope" fields)
  in
  ignore (expect_err "receipt cannot promise an unsupported reload scope"
            (Wire_config.decode_patch_response unsupported) : string);
  Alcotest.(check int) "1 diff hunk" 1 (List.length patch_resp.diff_hunks);
  Alcotest.(check bool) "unified_diff non-empty" true (String.length patch_resp.unified_diff > 0)

(* Agent-core Custom payloads are untyped: provider telemetry arrives as a
   [ctor, object] tuple (keeper_event_bridge relays Telemetry_bus JSON). *)
let test_wire_observer_agent_core_payload_shapes () =
  let dec = Wire_observer.create_stream_decoder () in
  let frame id event_type payload =
    Printf.sprintf
      "id: %d\ndata: {\"type\":\"agent_core:%s\",\"event_type\":\"%s\",\"ts_unix\":1795252090.0,\"agent_name\":null,\"payload\":%s}\n\n"
      id event_type event_type payload
  in
  let chunk =
    frame 200 "telemetry_event"
      "[\"Streaming_first_chunk\",{\"provider\":\"anthropic\",\"ttfrc_ms\":412}]"
    ^ frame 201 "agent_completed" "{\"elapsed_s\":3.5,\"turn\":4}"
    ^ frame 202 "agent_completed" "[1,2]"
  in
  match
    List.map
      (fun (d : Wire_observer.delivery) -> d.decoded)
      (Wire_observer.feed_chunk dec chunk)
  with
  | [ Wire_observer.Event
        (Wire_observer.Agent_core { kind = Wire_observer.Telemetry; turn = None; _ });
      Wire_observer.Event
        (Wire_observer.Agent_core
           { kind = Wire_observer.Agent_completed { elapsed_s }; turn = Some 4; _ });
      Wire_observer.Undecodable _;
    ] ->
      Alcotest.(check (float 0.001)) "agent_completed elapsed_s" 3.5 elapsed_s
  | _ ->
      Alcotest.fail
        "telemetry tuple decodes; a kind that reads fields still needs an object"

(* 8. Wire_observer: tui_v2_dataset_changed & dashboard_observation_changed *)
let test_wire_observer () =
  let dec = Wire_observer.create_stream_decoder () in
  let chunk =
    "id: 100\ndata: {\"type\":\"tui_v2_dataset_changed\",\"dataset\":\"infra_sandboxes\",\"ts_unix\":1795252090.0}\n\n"
    ^ "id: 101\ndata: {\"type\":\"tui_v2_dataset_changed\",\"dataset\":\"wiki\"}\n\n"
    ^ "id: 103\ndata: {\"type\":\"dashboard_observation_changed\",\"payload\":{\"topic\":\"tool_metrics\",\"scope\":\"workspace\"}}\n\n"
  in
  let deliveries = Wire_observer.feed_chunk dec chunk in
  Alcotest.(check int) "3 deliveries" 3 (List.length deliveries);
  (match List.map (fun (d : Wire_observer.delivery) -> (d.cursor, d.decoded)) deliveries with
  | [ (Some 100, Wire_observer.Event (Wire_observer.Tui_dataset_changed Wire_observer.Tui_infra_sandboxes))
    ; (Some 101, Wire_observer.Event (Wire_observer.Tui_dataset_changed Wire_observer.Tui_wiki))
    ; (Some 103, Wire_observer.Event (Wire_observer.Observation_changed payload))
    ] ->
      Alcotest.(check bool) "observation topic tool_metrics" true (payload.topic = `Tool_metrics)
  | _ -> Alcotest.fail "unexpected observer decoded sequence");
  let req_cursor = Some { Sse_wire.instance_id = "inst-1"; event_id = 10 } in
  let headers =
    Sse_wire.observer_response_headers
      { instance_id = "inst-1"; replay = Sse_wire.Resumed_after_gap { missed_through = 25 } }
  in
  match Wire_observer.validate_handshake ~cursor:req_cursor ~headers with
  | Ok res -> Alcotest.(check bool) "gap triggers cold resync" true res.needs_cold_resync
  | Error _ -> Alcotest.fail "expected valid gap handshake"

(* A [workspace_dataset_changed] frame is read with the closed type the server
   writes it with. A name the server writes decodes to its constructor. A name
   this build does not know, the empty string included, another spelling, or a
   name under the other frame type is passed over like an unknown frame type.
   A frame without a [dataset] string is undecodable. *)
let test_wire_observer_dataset_names () =
  let decode data =
    (Wire_observer.decode_frame { Sse_wire.id = Some "10"; data }).decoded
  in
  (match decode {|{"type":"workspace_dataset_changed","dataset":"backlog"}|} with
  | Wire_observer.Event
      (Wire_observer.Dataset_changed { dataset = `Backlog; keeper = None }) -> ()
  | _ -> Alcotest.fail "expected backlog to decode to its constructor");
  (match
     decode
       {|{"type":"workspace_dataset_changed","dataset":"memory_health","keeper":"alpha"}|}
   with
  | Wire_observer.Event
      (Wire_observer.Dataset_changed
         { dataset = `Memory_health; keeper = Some "alpha" }) -> ()
  | _ -> Alcotest.fail "expected memory_health to carry its Keeper");
  List.iter
    (fun (frame_type, data) ->
      match decode data with
      | Wire_observer.Event (Wire_observer.Other seen) ->
          Alcotest.(check string) "passed over under its frame type" frame_type seen
      | _ -> Alcotest.fail ("expected the frame to be passed over: " ^ data))
    [
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":"no_such_dataset"}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":""}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":"tasks"}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":" Goals "}|} );
      ( "workspace_dataset_changed",
        {|{"type":"workspace_dataset_changed","dataset":"wiki"}|} );
      ( "tui_v2_dataset_changed",
        {|{"type":"tui_v2_dataset_changed","dataset":"goals"}|} );
    ];
  List.iter
    (fun data ->
      match decode data with
      | Wire_observer.Undecodable _ -> ()
      | _ -> Alcotest.fail ("expected an undecodable frame for " ^ data))
    [
      {|{"type":"workspace_dataset_changed"}|};
      {|{"type":"workspace_dataset_changed","dataset":7}|};
      {|{"type":"tui_v2_dataset_changed"}|};
    ]

(* RFC a-notice-names-the-read-that-changed `4.5: a [dashboard_observation]
   notice whose topic this build does not know is told apart from a malformed
   one, under either frame type and with any scope. It keeps the name for the
   ledger. A known topic with a malformed scope, a blank topic, a topic that is
   not a string, or no topic stays undecodable. *)
let test_wire_observer_unknown_observation_topic () =
  let decode data =
    (Wire_observer.decode_frame { Sse_wire.id = Some "10"; data }).decoded
  in
  List.iter
    (fun data ->
      match decode data with
      | Wire_observer.Event (Wire_observer.Observation_topic_unknown name) ->
          Alcotest.(check string) "the notice keeps the topic name" "no_such_topic"
            name
      | _ -> Alcotest.fail ("expected a topic this build does not know: " ^ data))
    [
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":"workspace"}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":["keeper","alpha"]}|};
      {|{"type":"dashboard_observation_changed","payload":{"topic":"no_such_topic","scope":"workspace"}}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":["keeper",""]}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":["person","alice"]}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic","scope":7}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"no_such_topic"}|};
    ];
  List.iter
    (fun data ->
      match decode data with
      | Wire_observer.Undecodable _ -> ()
      | _ -> Alcotest.fail ("expected an undecodable frame for " ^ data))
    [
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":"keeper_row","scope":["keeper",""]}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":" ","scope":"workspace"}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","topic":7,"scope":"workspace"}|};
      {|{"type":"workspace_dataset_changed","dataset":"dashboard_observation","scope":"workspace"}|};
    ]

let test_wire_observer_keeper_chat_operation_event () =
  let decode_op ?(cursor = "10") ~seq ag_ui_json =
    let data =
      Printf.sprintf
        {|{"type":"keeper_chat_operation_event","name":"alpha","operation_id":"op-1","seq":%d,"frame_index":0,"ts_unix":1795252090.0,"ag_ui_event":%s}|}
        seq ag_ui_json
    in
    Wire_observer.decode_frame { Sse_wire.id = Some cursor; data }
  in
  (match
     (decode_op ~seq:1
        {|{"type":"TEXT_MESSAGE_CONTENT","delta":"Hello","metadata":{"masc":{"textResponse":{"content_generation":0,"stream_scope":0}}}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           keeper = "alpha";
           operation_id = "op-1";
           position = Some { Chat_frame_position.seq = 1; index = 0 };
           frame = Some "TEXT_MESSAGE_CONTENT";
           chunk = Some (Wire_fleet.Chunk_text_delta { delta = "Hello"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected TEXT_MESSAGE_CONTENT to decode into Chunk_text_delta");
  (match
     (decode_op ~seq:2
        {|{"type":"REASONING_MESSAGE_CONTENT","messageId":"keeper-reasoning-r-1-0-0","delta":"plan","metadata":{"masc":{"reasoningResponse":{"content_generation":1,"stream_scope":0},"thinkingBlockIndex":0}}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           position = Some { Chat_frame_position.seq = 2; index = 0 };
           frame = Some "REASONING_MESSAGE_CONTENT";
           chunk = Some (Wire_fleet.Chunk_thinking_delta { delta = "plan"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected REASONING_MESSAGE_CONTENT to decode into Chunk_thinking_delta");
  (match
     (decode_op ~seq:3
        {|{"type":"TOOL_CALL_START","toolCallId":"keeper-tool-keeper-operation-run-op-1-17-0-0","toolCallName":"masc_status","metadata":{"masc":{"providerToolCallId":"tc-1"}}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           position = Some { Chat_frame_position.seq = 3; index = 0 };
           frame = Some "TOOL_CALL_START";
           chunk =
             Some
               (Wire_fleet.Chunk_tool_start
                  { tool_use_id = "tc-1"; tool_name = "masc_status"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected TOOL_CALL_START to decode into Chunk_tool_start");
  (match
     (decode_op ~seq:4
        {|{"type":"RUN_FINISHED","runId":"keeper-operation-run-op-1","outcome":{"type":"success"}}|})
       .decoded
   with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         {
           position = Some { Chat_frame_position.seq = 4; index = 0 };
           frame = Some "RUN_FINISHED";
           chunk = Some (Wire_fleet.Chunk_turn_done { operation_id = Some "op-1"; _ });
           _;
         }) ->
      ()
  | _ -> Alcotest.fail "expected RUN_FINISHED to decode into Chunk_turn_done");
  (match (decode_op ~seq:5 {|{"type":"TEXT_MESSAGE_START","messageId":"m1","metadata":{"masc":{}}}|}).decoded with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         { frame = Some "TEXT_MESSAGE_START"; chunk = None; _ }) ->
      ()
  | _ -> Alcotest.fail "expected Chunk_ignored inner event to decode as chunk = None");
  let decode_position fields =
    Wire_observer.decode_frame
      { Sse_wire.id = Some "11"
      ; data =
          Printf.sprintf
            {|{"type":"keeper_chat_operation_event","name":"alpha","operation_id":"op-1",%s"ts_unix":1795252090.0,"ag_ui_event":{"type":"FUTURE_UNKNOWN_EVENT"}}|}
            fields
      }
  in
  (match (decode_position {|"seq":7,"frame_index":2,|}).decoded with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         { position = Some { Chat_frame_position.seq = 7; index = 2 }; _ }) ->
      ()
  | _ -> Alcotest.fail "seq and frame_index decode into the frame position");
  (match (decode_position "").decoded with
  | Wire_observer.Event (Wire_observer.Keeper_chat_stream_frame { position = None; _ }) -> ()
  | _ -> Alcotest.fail "a frame without seq and frame_index has no position");
  List.iter
    (fun fields ->
      match (decode_position fields).decoded with
      | Wire_observer.Event (Wire_observer.Keeper_chat_stream_frame _) ->
          Alcotest.failf "an observer frame with %s decoded" fields
      | _ -> ())
    [ {|"seq":7,|}; {|"frame_index":0,|}; {|"seq":-1,"frame_index":0,|} ];
  match (decode_op ~seq:6 {|{"type":"FUTURE_UNKNOWN_EVENT","foo":1}|}).decoded with
  | Wire_observer.Event
      (Wire_observer.Keeper_chat_stream_frame
         { frame = Some "FUTURE_UNKNOWN_EVENT"; chunk = None; _ }) ->
      ()
  | _ ->
      Alcotest.fail
        "unknown inner ag_ui_event must never break outer observer SSE decoding"

(* 9. Ui_bus: keyed latest-wins coalescing + 512-cap exact Stream_gap overflow *)
let test_ui_bus () =
  let wakes = Atomic.make 0 in
  let bus =
    Ui_bus.create ~stream_capacity:Ui_bus.default_stream_capacity
      ~key_equal:String.equal ~key_hash:Hashtbl.hash
      ~on_wake:(fun () -> Atomic.incr wakes)
      ()
  in
  for i = 1 to 5 do
    Ui_bus.publish_snapshot bus ~key:"fleet" i
  done;
  Ui_bus.publish_snapshot bus ~key:"work" 99;
  Alcotest.(check int) "coalesced wake count" 1 (Atomic.get wakes);
  for i = 0 to 519 do
    Ui_bus.publish_stream bus i
  done;
  let items = Ui_bus.drain bus in
  Alcotest.(check int) "total drained items" 515 (List.length items);
  (match items with
  | Ui_bus.Snapshot ("fleet", 5)
    :: Ui_bus.Snapshot ("work", 99)
    :: Ui_bus.Stream_gap 8
    :: Ui_bus.Stream_event 8
    :: _ ->
      ()
  | _ -> Alcotest.fail "unexpected Ui_bus drain ordering or values");
  Alcotest.(check bool) "bus empty after drain" true (Ui_bus.is_empty bus)

let test_ui_bus_preserves_ordered_receipts () =
  let bus =
    Ui_bus.create ~stream_capacity:2 ~key_equal:String.equal ~key_hash:Hashtbl.hash ()
  in
  Ui_bus.publish_stream bus "lost delta";
  Ui_bus.publish_stream_receipt bus "interrupt acknowledged";
  Ui_bus.publish_stream_receipt bus "chat ended";
  Ui_bus.publish_stream bus "next turn started";
  Ui_bus.publish_stream bus "next turn delta";
  (match Ui_bus.drain_up_to ~max_items:2 bus with
  | [ Ui_bus.Stream_gap 1; Ui_bus.Stream_event "interrupt acknowledged" ] -> ()
  | _ -> Alcotest.fail "a displaced receipt is delivered after the real gap");
  match Ui_bus.drain bus with
  | [
      Ui_bus.Stream_event "chat ended";
      Ui_bus.Stream_event "next turn started";
      Ui_bus.Stream_event "next turn delta";
    ] ->
      ()
  | _ -> Alcotest.fail "a displaced completion must precede the next turn"

(* 10. Sse_hub (GET-only streams, backoff reset) + Http_client (CTL header sanitization, 409 sha256) *)
let test_sse_hub_and_http_client () =
  let ok_desired =
    [
      Sse_hub.Stream_spec.default_observer;
      Sse_hub.Stream_spec.default_fleet;
      Sse_hub.Stream_spec.model_metrics;
    ]
  in
  let validated = expect_ok "2 persistent + 1 view" (Sse_hub.validate_desired ok_desired) in
  Alcotest.(check int) "3 streams accepted" 3 (List.length validated);
  ignore
    (expect_err "reject >1 view-scoped stream"
       (Sse_hub.validate_desired (ok_desired @ [ Sse_hub.Stream_spec.logs () ]))
      : string);
  let next_desired =
    [
      Sse_hub.Stream_spec.default_observer;
      Sse_hub.Stream_spec.default_fleet;
      Sse_hub.Stream_spec.logs ~since_seq:50 ();
    ]
  in
  let diff = Sse_hub.diff_streams ~active:ok_desired ~desired:next_desired in
  Alcotest.(check int) "2 kept" 2 (List.length diff.kept);
  Alcotest.(check int) "1 to_stop" 1 (List.length diff.to_stop);
  Alcotest.(check int) "1 to_start" 1 (List.length diff.to_start);
  (* Backoff reset after healthy live session *)
  Alcotest.(check int) "live resets attempt to 1" 1
    (Sse_hub.next_reconnect_attempt ~prev_attempt:8 ~reached_live:true);
  Alcotest.(check int) "non-live increments attempt" 9
    (Sse_hub.next_reconnect_attempt ~prev_attempt:8 ~reached_live:false);
  (* Http_client header name & value CTL/NUL sanitization *)
  let ep =
    Http_client.make_endpoint ~host:"127.0.0.1" ~port:8935
      ~bearer_token:"tok\x00-secret\x7f"
      ~guard:
        {
          expected_instance = Some "srv-84bc6b04\r\n\x00Injected: bad";
          expected_workspace = Some "sha256-ws-99";
        }
      ()
  in
  let headers =
    Http_client.build_headers
      ~extra:[ ("Bad\r\nName", "val"); ("X-Clean", "ok\x00\x07!") ]
      ep
  in
  Alcotest.(check (option string)) "drop invalid CTL header name" None
    (List.assoc_opt "Bad\r\nName" headers);
  Alcotest.(check (option string)) "strip NUL & BEL from header value" (Some "ok!")
    (List.assoc_opt "X-Clean" headers);
  Alcotest.(check (option string)) "strip NUL & DEL from bearer" (Some "Bearer tok-secret")
    (List.assoc_opt "Authorization" headers);
  Alcotest.(check (option string)) "sanitize instance header"
    (Some "srv-84bc6b04  Injected: bad")
    (List.assoc_opt Http_client.expected_instance_header headers);
  (* RFC the-registry-knows-who-reads-each-field §3.4: every request names
     the TUI; the version is the binary's source identity, or absent. *)
  Alcotest.(check (option string)) "client name" (Some "masc-tui")
    (List.assoc_opt "x-graphql-client-name" headers);
  Alcotest.(check (option string)) "client version is the source identity"
    (Option.map Source_identity.to_string Source_identity.current)
    (List.assoc_opt "x-graphql-client-version" headers);
  (* 409 Conflict preserves observed_workspace_sha256 *)
  let body_409 =
    {|{
      "error": "workspace_mismatch",
      "code": "workspace_mismatch",
      "message": "server restarted",
      "expected_instance": "srv-old",
      "observed_instance": "srv-new",
      "observed_workspace_sha256": "sha-new-ws"
    }|}
  in
  let check_refused ~status ~body expected =
    match Http_client.classify_response ep ~status ~body with
    | Error (Http_client.Http_error { status = actual; api_error = Some api_error; _ })
      when actual = status && api_error.code = expected -> ()
    | Error
        (Http_client.Workspace_mismatch _ | Http_client.Transport _
        | Http_client.Http_error _ | Http_client.Decode_error _)
    | Ok _ -> Alcotest.fail "expected a structured refusal of the requesting source"
  in
  check_refused ~status:409
    ~body:{|{"error_code":"workspace_precondition_failed","error":"workspace precondition failed","code":"workspace_precondition_failed"}|}
    Wire_common.Workspace_precondition_failed;
  let boot_body = {|{"error":"server is starting","code":"server_booting"}|} in
  check_refused ~status:503 ~body:boot_body Wire_common.Server_booting;
  let accounts_body =
    {|{"error":"The server cannot read its accounts right now.","code":"authorization_zone_uncertain"}|}
  in
  check_refused ~status:503 ~body:accounts_body Wire_common.Authorization_zone_uncertain;
  List.iter
    (fun (status, code_str, expected) ->
       let body = Printf.sprintf {|{"error":"refused","code":%S}|} code_str in
       check_refused ~status ~body expected;
       Alcotest.(check string) ("roundtrip " ^ code_str) code_str
         (Wire_common.api_error_code_to_string expected);
       Alcotest.(check bool) ("equal_api_error_code " ^ code_str) true
         (Wire_common.equal_api_error_code expected expected);
       Alcotest.(check bool) ("typed differs from Other_code " ^ code_str) false
         (Wire_common.equal_api_error_code expected (Wire_common.Other_code code_str)))
    [ (403, "turn_refused", Wire_common.Turn_refused)
    ; (403, "native_tools_refused", Wire_common.Native_tools_refused)
    ; (409, "conversation_changed", Wire_common.Conversation_changed)
    ; (503, "answer_unrecorded", Wire_common.Answer_unrecorded)
    ; (503, "conversation_not_deleted", Wire_common.Conversation_not_deleted)
    ; (403, "deletion_refused", Wire_common.Deletion_refused)
    ];
  Alcotest.(check bool) "distinct typed codes compare false" false
    (Wire_common.equal_api_error_code Wire_common.Turn_refused Wire_common.Deletion_refused);
  Alcotest.(check bool) "distinct Other_code values compare false" false
    (Wire_common.equal_api_error_code (Wire_common.Other_code "a") (Wire_common.Other_code "b"));
  let check_header label headers expected =
    Alcotest.(check (option (float 0.0))) label expected
      (Http_client.retry_after_of_headers ~now:784111677.0 headers)
  in
  check_header "delay-seconds" [ "Retry-After", " 4 " ] (Some 4.0);
  check_header "zero delay-seconds" [ "Retry-After", "0" ] (Some 0.0);
  check_header "HTTP-date" [ "rEtRy-AfTeR", "Sun, 06 Nov 1994 08:49:37 GMT" ] (Some 100.0);
  check_header "past HTTP-date" [ "Retry-After", "Sun, 06 Nov 1994 08:47:56 GMT" ] (Some 0.0);
  check_header "duplicate header" [ "Retry-After", "4"; "retry-after", "5" ] None;
  check_header "invalid value" [ "Retry-After", "-1" ] None;
  let check_retry status body expected =
    match Http_client.classify_response ~retry_after_s:4.0 ep ~status ~body with
    | Error (Http_client.Http_error { retry_after_s; _ }) ->
        Alcotest.(check (option (float 0.0))) "retains only startup retry hints" expected retry_after_s
    | Error (Http_client.Transport _ | Http_client.Workspace_mismatch _ | Http_client.Decode_error _)
    | Ok _ -> Alcotest.fail "expected an HTTP error"
  in
  check_retry 503 boot_body (Some 4.0);
  check_retry 429 "" (Some 4.0);
  check_retry 503 accounts_body None;
  match Http_client.classify_response ep ~status:409 ~body:body_409 with
  | Error
      (Http_client.Workspace_mismatch
        {
          expected_instance = Some "srv-old";
          observed_instance = Some "srv-new";
          observed_workspace_sha256 = Some "sha-new-ws";
          _;
        }) ->
      ()
  | Error
      ( Http_client.Workspace_mismatch _
      | Http_client.Transport _
      | Http_client.Http_error _
      | Http_client.Decode_error _ )
  | Ok _ ->
      Alcotest.fail "expected Workspace_mismatch with observed_workspace_sha256"

(* 11. Io_domain stream exception isolation + shutdown queue drain *)
let test_io_domain_isolation_and_shutdown () =
  Eio_main.run @@ fun env ->
  (* Part A: failing stream MUST NOT tear down sibling stream or Io_domain.run *)
  Eio.Switch.run (fun sw ->
      let io = Io_domain.start ~sw ~env in
      let captured_exn = Atomic.make false in
      let sibling_alive = Atomic.make false in
      let sibling_ready, set_sibling_ready = Eio.Promise.create () in
      let sibling_done, set_sibling_done = Eio.Promise.create () in
      let sibling =
        Io_domain.spawn_stream io (fun ~sw:_ ->
            Eio.Promise.resolve set_sibling_ready ();
            Eio.Promise.await sibling_done;
            Atomic.set sibling_alive true)
      in
      Eio.Promise.await sibling_ready;
      (* [on_error] lingers before recording, so a stop published before
         [on_error] returns is caught here every time rather than only when
         the IO domain happens to lose the race. *)
      let clock = Eio.Stdenv.clock env in
      let bad =
        Io_domain.spawn_stream
          ~on_error:(fun _ ->
            Eio.Time.sleep clock 0.05;
            Atomic.set captured_exn true)
          io
          (fun ~sw:_ -> raise (Invalid_argument "boom"))
      in
      Io_domain.await_stream_stopped bad;
      Alcotest.(check bool) "on_error invoked" true (Atomic.get captured_exn);
      Alcotest.(check bool) "sibling still running" false
        (Io_domain.is_stream_stopped sibling);
      let v = Io_domain.run io (fun () -> 99) in
      Alcotest.(check int) "Io_domain.run still healthy" 99 v;
      Eio.Promise.resolve set_sibling_done ();
      Io_domain.await_stream_stopped sibling;
      Alcotest.(check bool) "sibling finished cleanly" true (Atomic.get sibling_alive));
  (* Part B: closing Io_domain resolves pending run with Io_domain.Closed *)
  let io_ref = ref None in
  Eio.Switch.run (fun io_sw ->
      io_ref := Some (Io_domain.start ~sw:io_sw ~env));
  let closed_io = Option.get !io_ref in
  let got_closed =
    match Io_domain.run closed_io (fun () -> 1) with
    | _ -> false
    | exception Io_domain.Closed -> true
  in
  Alcotest.(check bool) "closed Io_domain raises Closed" true got_closed;
  let h = Io_domain.spawn_stream closed_io (fun ~sw:_ -> ()) in
  Io_domain.await_stream_stopped h;
  Alcotest.(check bool) "closed Io_domain stream immediately stopped" true
    (Io_domain.is_stream_stopped h)

(* 12. Worker_pool + Voice_runner: non-blocking flow, config decode, Cancel_ptt/Start_ptt session-ID race *)
let test_worker_and_voice_runner () =
  (* Pure voice config decoder *)
  let caps =
    expect_ok "voice config"
      (Voice_runner.decode_voice_config ~recorder_cmd:(Some "/usr/bin/rec")
         (parse_json
            {|{
              "ok": true,
              "tts": { "default_model": "m1", "active_endpoint": { "configured": true, "enabled": true } },
              "stt": { "default_model": "s1", "active_endpoint": { "configured": true, "enabled": false }, "send_on_stop": true }
            }|}))
  in
  Alcotest.(check bool) "stt_available" false caps.stt_available;
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
  let worker_domains = Worker_pool.domain_count worker in
  Alcotest.(check bool) "worker domain_count in 2..4" true
    (worker_domains >= 2 && worker_domains <= 4);
  let p =
    Worker_pool.submit_result_async worker ~sw ~name:"test_sum" (fun () -> Ok (21 + 21))
  in
  Alcotest.(check (result int string)) "worker sum" (Ok 42) (Eio.Promise.await p);
  (* Voice_runner Cancel_ptt -> immediate Start_ptt race: old session must NOT clobber new session *)
  let first_gate, release_first = Eio.Promise.create () in
  let cleaned_paths = ref [] in
  let session_counter = Atomic.make 0 in
  let transcript_p, resolve_transcript = Eio.Promise.create () in
  let backend : Voice_runner.backend =
    {
      probe =
        (fun () ->
          Ok
            {
              recorder_available = true;
              recorder_cmd = Some "rec";
              stt_available = true;
            });
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level ->
          let n = Atomic.fetch_and_add session_counter 1 + 1 in
          on_level (-18.0);
          Eio.Promise.await stop_signal;
          if n = 1 then Eio.Promise.await first_gate;
          Ok (Printf.sprintf "ptt_%d.wav" n));
      transcribe = (fun ~audio_path -> Ok ("heard:" ^ audio_path));
      cleanup_audio = (fun ~audio_path -> cleaned_paths := audio_path :: !cleaned_paths);
    }
  in
  let runner =
    Voice_runner.create ~sw ~backend ~on_event:(function
      | Voice_runner.Transcript_ready text ->
          ignore (Eio.Promise.try_resolve resolve_transcript text : bool)
      | Voice_runner.Phase_changed _ | Voice_runner.Level_meter _
      | Voice_runner.Capabilities _ | Voice_runner.Voice_error _ ->
          ())
  in
  (* Start #1, cancel #1 while #1 is blocked in shutdown, immediately start #2 *)
  Voice_runner.dispatch runner (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  Voice_runner.dispatch runner Voice_runner.Cancel_ptt;
  Voice_runner.dispatch runner (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  (* Now release #1 so its fiber finishes AFTER #2 has started *)
  Eio.Promise.resolve release_first ();
  Eio.Fiber.yield ();
  (* #2 MUST still be in Voice_recording (not clobbered to Voice_idle by #1) *)
  (match Voice_runner.phase runner with
  | Voice_runner.Voice_recording _ -> ()
  | Voice_runner.Voice_idle | Voice_runner.Voice_transcribing
  | Voice_runner.Voice_failed _ ->
      Alcotest.fail "stale cancelled session clobbered active second session");
  Alcotest.(check (list string)) "cancelled audio cleaned up" [ "ptt_1.wav" ] !cleaned_paths;
  Voice_runner.dispatch runner Voice_runner.Stop_ptt;
  let heard = Eio.Promise.await transcript_p in
  Alcotest.(check string) "second session transcript" "heard:ptt_2.wav" heard;
  (* Cancel_ptt during Voice_transcribing must cancel in-flight transcribe,
     reset phase to Voice_idle, block concurrent Start_ptt during transcribe,
     and suppress stale Transcript_ready / Voice_error. *)
  let transcribing_entered, mark_transcribing = Eio.Promise.create () in
  let transcribe_gate, release_transcribe = Eio.Promise.create () in
  let late_transcripts = ref [] in
  let started_recordings = Atomic.make 0 in
  let cleaned_transcribe = ref [] in
  let backend2 : Voice_runner.backend =
    {
      probe =
        (fun () ->
          Ok
            {
              recorder_available = true;
              recorder_cmd = Some "rec";
              stt_available = true;
            });
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level:_ ->
          ignore (Atomic.fetch_and_add started_recordings 1 : int);
          Eio.Promise.await stop_signal;
          Ok "ptt_transcribe.wav");
      transcribe =
        (fun ~audio_path ->
          ignore (Eio.Promise.try_resolve mark_transcribing () : bool);
          Eio.Promise.await transcribe_gate;
          Ok ("late:" ^ audio_path));
      cleanup_audio =
        (fun ~audio_path -> cleaned_transcribe := audio_path :: !cleaned_transcribe);
    }
  in
  let runner2 =
    Voice_runner.create ~sw ~backend:backend2 ~on_event:(function
      | Voice_runner.Transcript_ready text ->
          late_transcripts := text :: !late_transcripts
      | Voice_runner.Phase_changed _ | Voice_runner.Level_meter _
      | Voice_runner.Capabilities _ | Voice_runner.Voice_error _ ->
          ())
  in
  Voice_runner.dispatch runner2 (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  Voice_runner.dispatch runner2 Voice_runner.Stop_ptt;
  Eio.Promise.await transcribing_entered;
  (* Concurrent Start_ptt while Voice_transcribing must be ignored *)
  Voice_runner.dispatch runner2 (Voice_runner.Start_ptt { device = None });
  Eio.Fiber.yield ();
  Alcotest.(check int) "concurrent Start_ptt ignored during transcribing" 1
    (Atomic.get started_recordings);
  (* Cancel_ptt during Voice_transcribing transitions to Voice_idle immediately *)
  Voice_runner.dispatch runner2 Voice_runner.Cancel_ptt;
  (match Voice_runner.phase runner2 with
  | Voice_runner.Voice_idle -> ()
  | Voice_runner.Voice_recording _ | Voice_runner.Voice_transcribing
  | Voice_runner.Voice_failed _ ->
      Alcotest.fail "Cancel_ptt during Voice_transcribing left non-idle phase");
  ignore (Eio.Promise.try_resolve release_transcribe () : bool);
  Eio.Fiber.yield ();
  Alcotest.(check (list string)) "cancelled transcription drops stale transcript"
    [] !late_transcripts;
  Alcotest.(check bool) "cancelled transcription cleaned audio" true
    (List.mem "ptt_transcribe.wav" !cleaned_transcribe)

let test_live_round1_wire_payloads () =
  (* P1-1: Live GraphQL Query.boardPosts emits uppercase BoardPostKind & BoardVisibility *)
  let live_board_json =
    parse_json
      {|{
        "data": {
          "boardPosts": {
            "posts": [
              {
                "postId": "p-live-direct-1",
                "author": "operator",
                "authorKarma": 12,
                "title": "Direct human post",
                "body": "Body text",
                "postKind": "HUMAN",
                "visibility": "INTERNAL",
                "audience": null,
                "isSignal": true,
                "hearth": "ops",
                "pinned": false,
                "votes": 3,
                "replyCount": 1,
                "createdAt": 1795252000.0,
                "updatedAt": 1795252010.0,
                "closed": null,
                "flair": null,
                "reactions": [],
                "attachments": [],
                "metaJson": null,
                "successionChainRootId": null,
                "chainDepth": 0
              },
              {
                "postId": "p-live-auto-2",
                "author": "keeper-a",
                "authorKarma": 0,
                "title": "Automation post",
                "body": "Report",
                "postKind": "AUTOMATION",
                "visibility": "PUBLIC",
                "audience": null,
                "isSignal": true,
                "hearth": null,
                "pinned": false,
                "votes": 1,
                "replyCount": 0,
                "createdAt": 1795252020.0,
                "updatedAt": 1795252020.0,
                "closed": null,
                "flair": null,
                "reactions": [],
                "attachments": [],
                "metaJson": null,
                "successionChainRootId": null,
                "chainDepth": 0
              }
            ],
            "count": 2,
            "hasMore": false,
            "sortBy": "RECENT",
            "signalOnly": true,
            "filteredOutCount": 0,
            "signalScanTruncated": false
          }
        }
      }|}
  in
  let feed =
    expect_ok "live board with postKind=HUMAN"
      (Wire_board.decode_board_feed ~observed_at:t0 live_board_json)
  in
  Alcotest.(check int) "2 board posts decoded" 2 (List.length feed.posts);
  (match (List.hd feed.posts).post_kind with
  | Some Wire_board.Human_post -> ()
  | Some (Wire_board.Automation_post | Wire_board.System_post) | None ->
      Alcotest.fail "expected postKind=HUMAN -> Human_post");

  (* P1-2: Live GraphQL Query.planning with criterionReview.state,
     GoalMeasure union variants, and taskBacklog counts object *)
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let live_planning_json =
    parse_json
      {|{
        "data": {
          "planning": {
            "__typename": "PlanningSnapshot",
            "goals": [
              {
                "goalId": "g-count",
                "criterionRevision": "rev-1",
                "title": "Ship 3 stacks",
                "measure": { "__typename": "GoalCountMeasure", "noun": "stack", "total": 3 },
                "procedure": "Merge all 3",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": "EXECUTING", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewViable", "reason": "Count target is explicit" }
              },
              {
                "goalId": "g-qty",
                "criterionRevision": "rev-2",
                "title": "Cut latency",
                "measure": { "__typename": "GoalQuantityMeasure", "unit": "ms", "direction": "AT_MOST", "target": 50.0 },
                "procedure": "Benchmark p95",
                "dueDate": "2026-11-30",
                "priority": 2,
                "phase": { "kind": "VERIFYING", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewUnchecked", "unchecked": true }
              },
              {
                "goalId": "g-donewhen",
                "criterionRevision": "rev-3",
                "title": "Visual QA green",
                "measure": { "__typename": "GoalDoneWhenMeasure", "condition": "All 37 PNGs pass gate" },
                "procedure": "Inspect PNGs",
                "dueDate": null,
                "priority": 1,
                "phase": { "kind": "EXECUTING", "resumePhase": null },
                "lastReviewNote": null,
                "lastReviewAt": null,
                "createdAt": "2026-11-20T00:00:00Z",
                "updatedAt": "2026-11-22T05:00:00Z",
                "criterionReview": { "__typename": "GoalCriterionReviewNeedsRevision", "reason": "Add exact viewport list" }
              }
            ],
            "taskBacklog": {
              "todo": 2,
              "claimed": 1,
              "inProgress": 1,
              "awaitingVerification": 0,
              "done": 5,
              "cancelled": 0
            }
          }
        }
      }|}
  in
  let snap, live_counts =
    expect_ok "live planning snapshot via GraphQL"
      (Wire_planning.decode_planning_graphql ~observed_at:t0 live_planning_json)
  in
  Alcotest.(check int) "live backlog done = 5" 5 live_counts.done_total;
  Alcotest.(check int) "3 live goals decoded" 3 (List.length snap.goals);
  let g0 = List.nth snap.goals 0 in
  let g1 = List.nth snap.goals 1 in
  let g2 = List.nth snap.goals 2 in
  Alcotest.(check string) "count measure formatted" "3 stack" g0.measure;
  Alcotest.(check string) "quantity measure formatted" "<= 50 ms" g1.measure;
  Alcotest.(check string) "done_when measure formatted" "All 37 PNGs pass gate" g2.measure;
  (match g0.criterion_verdict with
  | Wire_goals.Criterion_valid -> ()
  | Wire_goals.Criterion_pending | Wire_goals.Criterion_invalid _
  | Wire_goals.Criterion_unavailable _ ->
      Alcotest.fail "expected state=viable -> Criterion_valid");
  (match g1.criterion_verdict with
  | Wire_goals.Criterion_pending -> ()
  | Wire_goals.Criterion_valid | Wire_goals.Criterion_invalid _
  | Wire_goals.Criterion_unavailable _ ->
      Alcotest.fail "expected state=unchecked -> Criterion_pending");
  (match g2.criterion_verdict with
  | Wire_goals.Criterion_invalid reason ->
      Alcotest.(check string) "needs_revision reason" "Add exact viewport list" reason
  | Wire_goals.Criterion_pending | Wire_goals.Criterion_valid
  | Wire_goals.Criterion_unavailable _ ->
      Alcotest.fail "expected state=needs_revision -> Criterion_invalid");

  (* Live GraphQL Query.tasks + linked_task_count enrichment *)
  let live_tasks_graphql_json =
    parse_json
      {|{
        "data": {
          "tasks": {
            "__typename": "TasksSnapshot",
            "currentTasks": [
              {
                "taskId": "task-101",
                "title": "Fix PTY EAGAIN",
                "description": "",
                "priority": 1,
                "createdAt": "2026-11-22T01:00:00Z",
                "lastTransitionAt": "2026-11-22T05:00:00Z",
                "goalId": "g-count",
                "lifecycle": {
                  "__typename": "TaskInProgress",
                  "assigneeName": "visual-polish-1",
                  "startedAt": "2026-11-22T04:00:00Z"
                },
                "unansweredRejection": null
              },
              {
                "taskId": "task-102",
                "title": "Unlinked task",
                "description": "Details",
                "priority": 2,
                "createdAt": "2026-11-22T02:00:00Z",
                "lastTransitionAt": "2026-11-22T02:00:00Z",
                "goalId": null,
                "lifecycle": {
                  "__typename": "TaskTodo",
                  "todo": true
                },
                "unansweredRejection": null
              }
            ]
          }
        }
      }|}
  in
  let tasks =
    expect_ok "live GraphQL tasks"
      (Wire_tasks.decode_tasks_graphql live_tasks_graphql_json)
  in
  Alcotest.(check int) "2 live tasks decoded" 2 (List.length tasks);
  let enriched = Wire_planning.enrich_planning_with_tasks ~observed_at:t0 snap tasks in
  Alcotest.(check int) "enriched has 2 tasks" 2 (List.length enriched.tasks);
  let g0_e = List.nth enriched.goals 0 in
  let g1_e = List.nth enriched.goals 1 in
  Alcotest.(check (option int)) "g-count linked_task_count=1" (Some 1)
    (Observed.to_option g0_e.linked_task_count);
  Alcotest.(check (option int)) "g-qty linked_task_count=0" (Some 0)
    (Observed.to_option g1_e.linked_task_count)

let test_round2_wire_regressions () =
  (* R2-P1-1: Secret schema rows accept safe unset/redacted default_value display strings
     as None, while STILL strictly rejecting real leaked secret strings on both
     current_value and default_value. *)
  let make_secret_schema ~cur_json ~def_json =
    parse_json
      (Printf.sprintf
         {|{
           "target": "runtime", "file_exists": true, "file_sha256": "abc123",
           "categories": [{
             "id": "runtime_providers", "title": "Providers", "field_count": 1,
             "fields": [{
               "table": "providers", "key": "api_key", "full_key": "providers.api_key",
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
  List.iter
    (fun def_json ->
      let sc =
        expect_ok ("safe secret default " ^ def_json)
          (Wire_config.decode_config_schema
             (make_secret_schema ~cur_json:safe_cur ~def_json))
      in
      let f = List.hd (List.hd sc.sections).fields in
      Alcotest.(check bool) ("secret default_value is None for " ^ def_json)
        true (Option.is_none f.default_value))
    [ "null"; {|""|}; {|"(unset)"|}; {|"[REDACTED]"|} ];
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
                     "keeperName": "wkbl-growth",
                     "toolName": "masc_shell",
                     "inputHash": "h42",
                     "sequence": 1,
                     "waitingSec": 14.5,
                     "inputPreview": "git status",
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
    |> Wire_infra.decode_keeper_sandbox ~observed_at:t0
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
   | Ok { sandbox = Wire_infra.Sandbox_ssh_keeper
          { session = { metrics_24h = Tools_unobserved Read_failed; _ }; _ }; _ } -> ()
   | _ -> Alcotest.fail "session observation failure must retain the SSH resource");
  let ssh_resp =
    expect_ok "live remote_ssh keeper sandbox"
      (Wire_infra.decode_keeper_sandbox ~observed_at:t0 live_ssh_keeper_json)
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
    expect_ok "unbound remote_ssh keeper sandbox"
      (Wire_infra.decode_keeper_sandbox ~observed_at:t0 unbound_ssh_json)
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

let test_round3_wire_config_unset_sentinels () =
  (* R3-P1-1: non-secret Registry.all sentinel display strings on boolean/float/int
     current_value decode cleanly to Val_null (and display strings like "(failsafe 30)"
     decode cleanly without failing the entire schema), while secret fields STILL
     strictly enforce secret_state objects even for sentinel-looking strings. *)
  let non_secret_schema =
    parse_json
      {|{
        "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.5,
        "data": {
          "target": "runtime",
          "file_exists": true,
          "file_sha256": "deadbeef",
          "categories": [
            {
              "id": "routing_failover",
              "title": "Routing & Failover Lanes",
              "field_count": 1,
              "fields": [
                {
                  "table": "runtime",
                  "key": "default",
                  "full_key": "runtime.default",
                  "type": "string",
                  "secret": false,
                  "writable": true,
                  "current_value": "lane.primary",
                  "default_value": null,
                  "provenance": "project",
                  "value_state": "written_unshipped",
                  "reload_scope": "hot_reload",
                  "description": "Default lane"
                }
              ]
            },
            {
              "id": "keepers_autonomy",
              "title": "Keepers & Autonomy",
              "field_count": 4,
              "fields": [
                {
                  "table": "turn",
                  "key": "enable_thinking",
                  "full_key": "turn.enable_thinking",
                  "env": "MASC_KEEPER_ENABLE_THINKING",
                  "type": "boolean",
                  "secret": false,
                  "writable": true,
                  "current_value": "unset (provider default)",
                  "default_value": "unset (provider default)",
                  "provenance": "default",
                  "value_state": "inherited",
                  "reload_scope": "restart_required",
                  "description": "Enable thinking"
                },
                {
                  "table": "",
                  "key": "MASC_KEEPER_BODY_TIMEOUT_SEC",
                  "full_key": "MASC_KEEPER_BODY_TIMEOUT_SEC",
                  "env": "MASC_KEEPER_BODY_TIMEOUT_SEC",
                  "type": "float",
                  "range": { "kind": "float", "min_inclusive": 1.0, "min_exclusive": null, "max_inclusive": 600.0 },
                  "secret": false,
                  "writable": false,
                  "current_value": "(none)",
                  "default_value": "(none)",
                  "provenance": "default",
                  "value_state": "optional_unset",
                  "reload_scope": "restart_required",
                  "description": "Body timeout"
                },
                {
                  "table": "turn",
                  "key": "batch_limit",
                  "full_key": "turn.batch_limit",
                  "type": "integer",
                  "secret": false,
                  "writable": true,
                  "current_value": "(unset)",
                  "default_value": "5",
                  "provenance": "default",
                  "value_state": "inherited",
                  "reload_scope": "restart_required",
                  "description": "Batch limit"
                },
                {
                  "table": "turn",
                  "key": "stream_idle_timeout_sec",
                  "full_key": "turn.stream_idle_timeout_sec",
                  "type": "float",
                  "secret": false,
                  "writable": true,
                  "current_value": "(failsafe 30)",
                  "default_value": "(failsafe 30)",
                  "provenance": "default",
                  "value_state": "inherited",
                  "reload_scope": "restart_required",
                  "description": "Stream idle"
                }
              ]
            }
          ]
        }
      }|}
  in
  let decoded =
    expect_ok "R3-P1-1 unset sentinel schema"
      (Wire_config.decode_config_schema non_secret_schema)
  in
  Alcotest.(check int) "2 sections decoded" 2 (List.length decoded.sections);
  let routing_sec = List.nth decoded.sections 0 in
  Alcotest.(check bool) "routing_failover maps to Cat_routing_failover" true
    (routing_sec.category = Wire_config.Cat_routing_failover);
  Alcotest.(check bool) "Cat_routing_failover maps to Settings_routing_failover" true
    (Wire_config.settings_tab_of_category routing_sec.category
     = Nav.Settings_routing_failover);
  let keeper_fields = (List.nth decoded.sections 1).fields in
  let find_f k =
    List.find (fun (f : Wire_config.schema_field) -> String.equal f.full_key k)
      keeper_fields
  in
  Alcotest.(check bool) "turn.enable_thinking unset sentinel -> Val_null" true
    ((find_f "turn.enable_thinking").value = Wire_config.Val_null);
  Alcotest.(check bool) "MASC_KEEPER_BODY_TIMEOUT_SEC (none) -> Val_null" true
    ((find_f "MASC_KEEPER_BODY_TIMEOUT_SEC").value = Wire_config.Val_null);
  Alcotest.(check bool) "turn.batch_limit (unset) -> Val_null" true
    ((find_f "turn.batch_limit").value = Wire_config.Val_null);
  Alcotest.(check bool) "non-secret display string preserved as Val_string" true
    ((find_f "turn.stream_idle_timeout_sec").value
     = Wire_config.Val_string "(failsafe 30)");
  (* Secret field MUST still reject sentinel-looking raw strings on current_value *)
  List.iter
    (fun raw_cur ->
      let bad_secret =
        parse_json
          (Printf.sprintf
             {|{
               "target": "runtime", "file_exists": true, "file_sha256": "abc",
               "categories": [{
                 "id": "runtime_providers", "title": "Providers", "field_count": 1,
                 "fields": [{
                   "table": "providers", "key": "api_key", "full_key": "providers.api_key",
                   "type": "secret", "secret": true, "writable": true,
                   "current_value": %S, "default_value": null,
                   "provenance": "project", "value_state": "written_unshipped", "reload_scope": "hot_reload", "description": "k"
                 }]
               }]
             }|}
             raw_cur)
      in
      ignore
        (expect_err ("secret rejects raw current_value " ^ raw_cur)
           (Wire_config.decode_config_schema bad_secret)
          : string))
    [ "(none)"; "unset (provider default)"; ""; "sk-RAW-LEAK" ]

let test_v25_data_pipeline_decoders () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  (* 1. Cache hit formula fix: cache_read is a subset of inclusive input_tokens *)
  (match
     Wire_runtime.compute_cache_hit_pct ~input_tokens:3_032_473_974
       ~cache_read_tokens:2_970_818_611
   with
  | Some pct ->
      Alcotest.(check bool) "cache hit ~97.97% (not capped at 49.5%)" true
        (pct > 97.5 && pct < 98.5)
  | None -> Alcotest.fail "expected Some cache_hit_pct");
  (match
     Wire_runtime.compute_cache_hit_pct ~input_tokens:100
       ~cache_read_tokens:150
   with
  | Some pct ->
      Alcotest.(check (float 0.01)) "clamped to 100.0" 100.0 pct
  | None -> Alcotest.fail "expected clamped Some 100.0");
  (* 2. models/metrics query param + hourly bucket aggregation + runtime/metrics *)
  Alcotest.(check bool) "models_metrics_path reads Query.modelsMetrics" true
    (String.starts_with ~prefix:"/graphql?query="
       (Wire_runtime.models_metrics_path ~window_minutes:1440 ~bucket_minutes:60));
  Alcotest.(check string) "models metrics stream asks for the chart window"
    "/api/v1/models/metrics/stream?window=1440&bucket_min=60"
    Wire_runtime.models_metrics_stream_path;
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
            "p95_latency_ms": 4200.0,
            "total_input_tokens": 100000,
            "total_output_tokens": 5000,
            "total_cache_read_tokens": 90000,
            "total_cache_creation_tokens": 2000,
            "cached_input": { "input_tokens": 100000, "cache_read_tokens": 90000, "sample_count": 20 },
            "total_cost_usd": 1.25,
            "total_tool_calls": 40,
            "buckets": [
              { "ts_start": 1795250000.0, "entry_count": 10, "success_count": 10, "error_count": 0, "p95_latency_ms": 3000.0, "error_rate": 0.0, "total_cost_usd": 0.50, "cache_hit_ratio": 0.85, "cached_input": { "input_tokens": 1000, "cache_read_tokens": 850, "sample_count": 10 } },
              { "ts_start": 1795253600.0, "entry_count": 10, "success_count": 9, "error_count": 1, "p95_latency_ms": 4200.0, "error_rate": 0.1, "total_cost_usd": 0.75, "cache_hit_ratio": 0.95, "cached_input": { "input_tokens": 1000, "cache_read_tokens": 950, "sample_count": 9 } }
            ]
          },
          {
            "model_id": "gpt-5.4",
            "entry_count": 10,
            "success_count": 10,
            "error_count": 0,
            "p95_latency_ms": 2100.0,
            "total_input_tokens": 50000,
            "total_output_tokens": 3000,
            "total_cache_read_tokens": 45000,
            "total_cost_usd": 0.25,
            "total_tool_calls": 10,
            "buckets": [
              { "ts_start": 1795253600.0, "entry_count": 10, "success_count": 10, "error_count": 0, "p95_latency_ms": 2100.0, "error_rate": 0.0, "total_cost_usd": 0.25, "cache_hit_ratio": 0.75, "cached_input": { "input_tokens": 3000, "cache_read_tokens": 2250, "sample_count": 10 } }
            ]
          }
        ]
      }|}
  in
  let mm =
    expect_ok "decode_models_metrics"
      (Wire_runtime.decode_models_metrics ~observed_at:t0 models_metrics_json)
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
  let partial_cost =
    expect_ok "decode models metrics with an unpriced model"
      (Wire_runtime.decode_models_metrics ~observed_at:t0
         (parse_json
            {|{
              "window_minutes": 1440,
              "models": [
                {
                  "model_id": "priced",
                  "entry_count": 1,
                  "success_count": 1,
                  "total_cost_usd": 0.5,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "total_cost_usd": 0.5 }
                  ]
                },
                {
                  "model_id": "unpriced",
                  "entry_count": 1,
                  "success_count": 1,
                  "total_cost_usd": null,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "total_cost_usd": null }
                  ]
                },
                {
                  "model_id": "error-only-unpriced",
                  "entry_count": 1,
                  "success_count": 0,
                  "error_count": 1,
                  "total_cost_usd": null,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 0, "error_count": 1, "total_cost_usd": null }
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
      (Wire_runtime.decode_models_metrics ~observed_at:t0
         (parse_json
            {|{
              "window_minutes": 1440,
              "models": [
                {
                  "model_id": "priced",
                  "entry_count": 1,
                  "success_count": 1,
                  "total_cost_usd": 0.5,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "total_cost_usd": 0.5 }
                  ]
                },
                {
                  "model_id": "error-only-unpriced",
                  "entry_count": 1,
                  "success_count": 0,
                  "error_count": 1,
                  "total_cost_usd": null,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 0, "error_count": 1, "total_cost_usd": null }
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
      (Wire_runtime.decode_models_metrics ~observed_at:t0
         (parse_json
            {|{
              "window_minutes": 1440,
              "models": [
                {
                  "model_id": "priced",
                  "entry_count": 1,
                  "success_count": 1,
                  "total_cost_usd": 0.5,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 1, "total_cost_usd": 0.5 }
                  ]
                },
                {
                  "model_id": "error-only-priced",
                  "entry_count": 1,
                  "success_count": 0,
                  "error_count": 1,
                  "total_cost_usd": 0.25,
                  "buckets": [
                    { "ts_start": 1795253600.0, "entry_count": 1, "success_count": 0, "error_count": 1, "total_cost_usd": 0.25 }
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
      (Wire_runtime.decode_runtime_metrics ~observed_at:t0
         (parse_json
            {|{"data":{"runtimeMetrics":{"__typename":"RuntimeMetricsUnavailable","cause":"FILES_UNREADABLE","unreadableFiles":3,"malformedRows":null,"schemaViolationRows":null}}}|}))
  in
  Alcotest.(check bool) "runtime metrics unavailable state" true
    (match rm_unavail.state with
    | Wire_runtime.Runtime_metrics_unavailable
        (Wire_runtime.Runtime_metrics_files_unreadable 3) ->
        true
    | Wire_runtime.Runtime_metrics_unavailable _
    | Wire_runtime.Runtime_metrics_ready ->
        false);
  (match
     Wire_runtime.decode_runtime_metrics ~observed_at:t0
       (parse_json
          {|{"data":{"runtimeMetrics":{"__typename":"RuntimeMetricsUnavailable","cause":"ROWS_INVALID","unreadableFiles":null,"malformedRows":2,"schemaViolationRows":null}}}|})
   with
  | Error _ -> ()
  | Ok _ ->
      Alcotest.fail "an unavailable answer without its own counts must not decode");
  let rm_ready =
    expect_ok "decode_runtime_metrics ready"
      (Wire_runtime.decode_runtime_metrics ~observed_at:t0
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
  let mk_acct scope_id pids : Wire_runtime.account_usage =
    {
      scope = "provider:" ^ scope_id;
      scope_id;
      credential_source = Wire_runtime.Source_provider_row scope_id;
      runtime_ids = [];
      credential_state = None;
      providers =
        List.map (fun id -> { Wire_runtime.id; display_name = id }) pids;
      state = Wire_runtime.Account_not_reported_since_start;
      cost_state = Format_val.Unreported;
      standing = None;
      account_fact_noted_at = None;
    }
  in
  let located source scope_id =
    { (mk_acct scope_id [ "openai" ]) with credential_source = source }
  in
  let a_env = located (Wire_runtime.Source_env "OPENAI_KEY_TEAM_A") "team-a" in
  let a_file = located (Wire_runtime.Source_file "/srv/masc/keys/team-b.key") "team-b" in
  let lbl_located a =
    Wire_runtime.human_provider_label ~lang:Say.Lang_en ~runtimes:[]
      ~all_accounts:[ a_env; a_file ] a
  in
  let alone =
    Wire_runtime.human_provider_label ~lang:Say.Lang_en ~runtimes:[]
      ~all_accounts:[ a_env ] a_env
  in
  Alcotest.(check string) "colliding env account names its variable"
    (alone ^ " · OPENAI_KEY_TEAM_A") (lbl_located a_env);
  Alcotest.(check string) "colliding file account names its key file"
    (alone ^ " · team-b.key") (lbl_located a_file);
  (* 5. GraphQL dashboardShell with null scorecard24h + sparklines + 5 companies *)
  let live_shell =
    expect_ok "GraphQL shell with null scorecard24h and 0 tasksDone24h"
      (Wire_fleet.decode_dashboard_shell ~observed_at:t0
         (parse_json
            {|{
              "data": {
                "dashboardShell": {
                  "generatedAt": "2026-11-26T12:00:00Z",
                  "status": { "project": "masc-mcp", "version": null },
                  "counts": {
                    "agents": 4,
                    "tasks": 12,
                    "tasksDone24h": 0,
                    "keepers": 32,
                    "persistedKeepers": null,
                    "configuredKeepers": 32,
                    "totalRuntimes": 10
                  },
                  "scorecard24h": null,
                  "groups": []
                }
              }
            }|}))
  in
  Alcotest.(check int) "shell.counts.tasks_done_24h is 0" 0
    live_shell.counts.tasks_done_24h;
  Alcotest.(check (option int)) "scorecard tasks_done_24h unreported" None
    (Observed.to_option live_shell.scorecard_24h.tasks_done_24h);
  ignore
    (expect_err "negative counts.tasksDone24h rejected"
       (Wire_fleet.decode_dashboard_shell ~observed_at:t0
          (parse_json
             {|{
               "data": {
                 "dashboardShell": {
                   "generatedAt": "2026-11-26T12:00:00Z",
                   "status": { "project": "masc-mcp", "version": null },
                   "counts": {
                     "agents": 1,
                     "tasks": 1,
                     "tasksDone24h": -2,
                     "keepers": 1,
                     "persistedKeepers": null,
                     "configuredKeepers": 1,
                     "totalRuntimes": 1
                   },
                   "scorecard24h": null,
                   "groups": []
                 }
               }
             }|}))
      : string);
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
       (Wire_fleet.decode_keepers_roster ~observed_at:t0 live_keeper_json))
      .keepers
  in
  let k0 = List.hd ks in
  Alcotest.(check (option int)) "turn_count fallback from runtime_lane_observation"
    (Some 77) (Observed.to_option k0.total_turns);
  let extras =
    expect_ok "decode_keepers_roster_extras"
      (Wire_fleet.decode_keepers_roster_extras live_keeper_json)
  in
  Alcotest.(check bool) "sandbox_profile = microvm" true
    (List.assoc_opt "alpha-builder" extras.sandbox_profiles
     = Some Wire_fleet.Profile_microvm);
  (match List.assoc_opt "alpha-builder" extras.turn_pulses with
   | Some ({ Wire_fleet.slots = [ older; newer ]; known_since } as pulse) ->
       Alcotest.(check (float 0.5)) "pulse known_since" 1795166000.0 known_since;
       Alcotest.(check (list int)) "older slot causes: own"
         [ 0; 0; 0; 1; 0 ]
         [ older.scheduled; older.reacted; older.chat; older.own; older.unknown ];
       Alcotest.(check (list int)) "newer slot causes: scheduled, reacted, chat"
         [ 2; 1; 1; 0; 0 ]
         [ newer.scheduled; newer.reacted; newer.chat; newer.own; newer.unknown ];
       (* Issue #54536: 24h sparkline and turn sum anchor to now_unix, not newest_slot. *)
       let spark_at_newer =
         Wire_fleet.sparkline_24h_of_pulse ~now_unix:1795252000.0 pulse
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
         (Wire_fleet.turns_24h_of_pulse ~now_unix:1795252000.0 pulse);
       (* Two hours later: quiet trailing hours appear as 0.0s. *)
       let spark_2h_later =
         Wire_fleet.sparkline_24h_of_pulse ~now_unix:(1795251600.0 +. 7200.0) pulse
       in
       let tail7 = List.filteri (fun i _ -> i >= 41) spark_2h_later in
       Alcotest.(check (list (float 0.01)))
         "two quiet hours append 4 trailing zeros"
         [ 1.0; 0.0; 4.0; 0.0; 0.0; 0.0; 0.0 ] tail7;
       (* Two days later: old slots drop out completely -> 0 turns and 48 zeros. *)
       let now_2d_later = 1795251600.0 +. (48.0 *. 3600.0) in
       Alcotest.(check int) "turns_24h_of_pulse is 0 after 2 quiet days" 0
         (Wire_fleet.turns_24h_of_pulse ~now_unix:now_2d_later pulse);
       Alcotest.(check bool) "sparkline is all zeros after 2 quiet days" true
         (List.for_all (fun v -> Float.equal v 0.0)
            (Wire_fleet.sparkline_24h_of_pulse ~now_unix:now_2d_later pulse))
   | Some _ | None -> Alcotest.fail "expected alpha-builder's two pulse slots, oldest first");
  Alcotest.(check (option string)) "candle circulating fallback" (Some "8000")
    (match extras.candle_summary with
     | Some (Wire_fleet.Candle_ready c) -> Some c.circulating_milli
     | Some (Wire_fleet.Candle_off | Wire_fleet.Candle_disabled _) | None -> None);
  let companies =
    Wire_fleet.group_by_company ~sandbox_profiles:extras.sandbox_profiles
      ~keeper_costs_24h:[ ("alpha-builder", 0.35) ]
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
    Wire_fleet.group_by_company ~sandbox_profiles:extras.sandbox_profiles
      ~keeper_costs_24h:[ ("alpha-builder", 0.35) ]
      ~now_unix:(1795251600.0 +. (48.0 *. 3600.0))
      ~turn_pulses:extras.turn_pulses
      ks
  in
  Alcotest.(check int) "company turns_24h drops to 0 after 2 quiet days" 0
    (List.hd companies_2d_later).turns_24h;
  Alcotest.(check (float 0.01)) "company cost_24h_usd = 0.35" 0.35 cg.cost_24h_usd;
  (* 6. Planning backlog, Board signal filter, workspace-memory fallback, Config KO/EN labels *)
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let _, backlog =
    expect_ok "decode_planning_graphql backlog counts"
      (Wire_planning.decode_planning_graphql ~observed_at:t0
         (parse_json
            {|{ "data": { "planning": { "__typename": "PlanningSnapshot", "goals": [], "taskBacklog": { "todo": 5, "claimed": 2, "inProgress": 3, "awaitingVerification": 0, "done": 9, "cancelled": 1 } } } }|}))
  in
  Alcotest.(check int) "backlog done = 9" 9 backlog.done_total;
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  ignore
    (expect_err "GoalStoreUnavailable returns Error"
       (Wire_planning.decode_planning_graphql ~observed_at:t0
          (parse_json
             {|{ "data": { "planning": { "__typename": "GoalStoreUnavailable", "reason": "NOT_JSON", "field": null, "file": "/tmp/goals.json", "mirror": { "status": "MIRROR_ABSENT", "goalCount": null }, "resetStep": "RESET_GOAL_STORE" } } }|}))
      : string);
  (* Hand JSON kept: [data] is null with an errors list, so there is no query_root to encode. *)
  ignore
    (expect_err "GraphQL errors envelope returns Error"
       (Wire_planning.decode_planning_graphql ~observed_at:t0
          (parse_json {|{ "data": null, "errors": [ { "message": "boom" } ] }|}))
      : string);
  Alcotest.(check bool) "board_list_path sends excludeSystem=true via GraphQL variables" true
    (let p = Wire_board.board_list_path ~signal_only:true () in
     let needle = "%22excludeSystem%22%3Atrue" in
     let plen = String.length p in
     let nlen = String.length needle in
     let rec find i =
       if i + nlen > plen then false
       else if String.equal (String.sub p i nlen) needle then true
       else find (i + 1)
     in
     String.starts_with ~prefix:"/graphql?query=" p && find 0);
  let verify_feed =
    expect_ok "decode Verify: post with isSignal=false"
      (Wire_board.decode_board_feed ~observed_at:t0
         (parse_json
            {|{
              "data": {
                "boardPosts": {
                  "posts": [{
                    "postId": "p-v", "author": "masc-verifier", "authorKarma": 0,
                    "title": "Verify: task-123", "body": "ok",
                    "postKind": "AUTOMATION", "visibility": "PUBLIC", "audience": null,
                    "isSignal": false, "hearth": "verification", "pinned": false,
                    "votes": 0, "replyCount": 0,
                    "createdAt": 1795250000.0, "updatedAt": 1795250000.0,
                    "closed": null, "flair": null, "reactions": [], "attachments": [],
                    "metaJson": null, "successionChainRootId": null, "chainDepth": 0
                  }],
                  "count": 1, "hasMore": false, "sortBy": "RECENT", "signalOnly": false,
                  "filteredOutCount": 0, "signalScanTruncated": false
                }
              }
            }|}))
  in
  let verify_post = List.hd verify_feed.posts in
  Alcotest.(check bool) "Verify: post classified as non-signal" false verify_post.is_signal;
  let mk_cfg_field table key : Wire_config.schema_field =
    {
      table;
      key;
      full_key = table ^ "." ^ key;
      label = key;
      env = None;
      description = None;
      kind = Wire_config.Field_string;
      value = Wire_config.Val_string "v";
      default_value = None;
      provenance = Wire_config.Prov_project;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  (* #143 P1-3: quote-aware split_dotted_segments & P2-6 generic binding tags *)
  Alcotest.(check (list string)) "quote-aware split_dotted_segments"
    [ "models"; "gpt-5.6" ]
    (Wire_config.split_dotted_segments {|models."gpt-5.6"|});
  Alcotest.(check (list string)) "quote-aware quoted key segment"
    [ "providers"; "anthropic"; "headers"; "x-api.version" ]
    (Wire_config.split_dotted_segments {|providers.anthropic.headers."x-api.version"|});
  let generic_rt : Wire_runtime.runtime_option list =
    [
      {
        id = "alice.opus";
        provider_id = "claude_code_deadbeef";
        provider = "claude_code_deadbeef";
        model = Some "claude-opus-4-6";
        declared_reasoning_effort = None;
        transport = Some "cli";
        is_local = false;
        is_default = false;
        credential_state = None;
        supports_image_input = None;
        supports_image_output = None;
      };
    ]
  in
  Alcotest.(check string) "generic binding derived from runtime prefix (no hardcoded hashes)"
    "Claude Code (alice)"
    (Wire_runtime.human_provider_id_label ~runtimes:generic_rt "claude_code_deadbeef");
  Alcotest.(check string) "without runtimes falls back to #short4 (no personal handle)"
    "Claude Code #1c05"
    (Wire_runtime.human_provider_id_label ~runtimes:[] "claude_code_1c0558f0");
  (* Round 5.5: per-model binding sub_group *)
  let f_bind_sonnet = mk_cfg_field "openrouter.claude-sonnet-5-5" "max-context" in
  let f_bind_quoted = mk_cfg_field {|openrouter."gpt-5.6"|} "max-concurrent" in
  let f_prov_creds = mk_cfg_field "providers.openrouter.credentials" "api_key" in
  let f_model_set = mk_cfg_field "model_sets.fast" "members" in
  Alcotest.(check (option string)) "per-model binding sub_group"
    (Some "binding:claude-sonnet-5-5")
    (Wire_config.field_sub_group f_bind_sonnet);
  Alcotest.(check (option string)) "quote-aware per-model binding sub_group"
    (Some "binding:gpt-5.6")
    (Wire_config.field_sub_group f_bind_quoted);
  Alcotest.(check (option string)) "provider credentials sub_group preserved"
    (Some "credentials")
    (Wire_config.field_sub_group f_prov_creds);
  Alcotest.(check (option string)) "model_sets.* not tagged as binding"
    None
    (Wire_config.field_sub_group f_model_set)

let test_keeper_efficiency_wire () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let row ~keeper ~cache_read ~cache_hit =
    Printf.sprintf
      {|{"keeper":"%s","turns":2,"inputTokens":10000,"outputTokens":200,
         "cacheReadTokens":%s,"cacheCreationTokens":null,
         "cachePairedReadTokens":400,"cachePairedInputTokens":1000,
         "cacheHitPct":%s,"costUsd":0.2,"costComplete":true,"calls":2,
         "failed":1,"deferred":0,"toolMs":1000.0}|}
      keeper cache_read cache_hit
  in
  let answer ~window_kind ~fleet_cache_hit ~rows =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperEfficiency":{"month":"2026-10","windowKind":"%s",
            "generatedAt":1795254000.0,"daysCovered":31,
            "fleet":{"turnsTotal":2,"callsPerTurn":1.0,"toolSPerTurn":0.5,
              "outputTokensPerTurn":100.0,"inputTokensPerTurn":5000.0,
              "costUsdPerTurn":0.1,"costComplete":true,"cacheHitPct":%s},
            "keepers":[%s]}}}|}
         window_kind fleet_cache_hit (String.concat "," rows))
  in
  (* A null cacheHitPct is an absent value, whatever the token counts say. *)
  let eff =
    expect_ok "decode a completed month"
      (Wire_runtime.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_COMPLETE" ~fleet_cache_hit:"null"
            ~rows:[ row ~keeper:"alpha" ~cache_read:"500" ~cache_hit:"null" ]))
  in
  Alcotest.(check bool) "MONTH_COMPLETE reads as Efficiency_month_complete" true
    (eff.window_kind = Some Wire_runtime.Efficiency_month_complete);
  Alcotest.(check string) "month" "2026-10" eff.month;
  Alcotest.(check int) "days covered" 31 eff.days_covered;
  Alcotest.(check bool) "no velocity samples" true (eff.velocity = []);
  Alcotest.(check bool) "fleet null cacheHitPct stays Absent" true
    (match eff.fleet.fleet_cache_hit_pct with
    | Observed.Absent -> true
    | Observed.Value _ | Observed.Unreported | Observed.Loading _
    | Observed.Failed _ -> false);
  (match eff.keepers with
  | [ r ] ->
      Alcotest.(check bool) "keeper null cacheHitPct stays Absent" true
        (match r.cache_hit_pct with
        | Observed.Absent -> true
        | Observed.Value _ | Observed.Unreported | Observed.Loading _
        | Observed.Failed _ -> false);
      Alcotest.(check (option int)) "cache read tokens are known" (Some 500)
        (Observed.to_option r.cache_read_tokens);
      Alcotest.(check bool) "null cacheCreationTokens is Absent" true
        (match r.cache_creation_tokens with
        | Observed.Absent -> true
        | Observed.Value _ | Observed.Unreported | Observed.Loading _
        | Observed.Failed _ -> false);
      Alcotest.(check (option int)) "paired read tokens"
        (Some 400) r.cache_paired_read_tokens;
      Alcotest.(check (option int)) "paired input tokens"
        (Some 1000) r.cache_paired_input_tokens;
      Alcotest.(check int) "failed calls" 1 r.failed;
      Alcotest.(check bool) "cost complete" true r.cost_complete
  | _ -> Alcotest.fail "expected 1 keeper efficiency row");
  (* A reported percent and the in-progress month. *)
  let mtd =
    expect_ok "decode an in-progress month"
      (Wire_runtime.decode_efficiency_month ~observed_at:t0
         (answer ~window_kind:"MONTH_MTD" ~fleet_cache_hit:"40.0"
            ~rows:
              [ row ~keeper:"alpha" ~cache_read:"null" ~cache_hit:"40.0"
              ; row ~keeper:"beta" ~cache_read:"0" ~cache_hit:"0.0" ]))
  in
  Alcotest.(check bool) "MONTH_MTD reads as Efficiency_month_mtd" true
    (mtd.window_kind = Some Wire_runtime.Efficiency_month_mtd);
  Alcotest.(check (option (float 0.01))) "fleet cacheHitPct" (Some 40.0)
    (Observed.to_option mtd.fleet.fleet_cache_hit_pct);
  Alcotest.(check (list string)) "rows keep the server's order"
    [ "alpha"; "beta" ]
    (List.map
       (fun (r : Wire_runtime.keeper_efficiency_row) -> r.keeper)
       mtd.keepers);
  (match mtd.keepers with
  | a :: b :: _ ->
      Alcotest.(check bool) "null cacheReadTokens is Absent" true
        (match a.cache_read_tokens with
        | Observed.Absent -> true
        | Observed.Value _ | Observed.Unreported | Observed.Loading _
        | Observed.Failed _ -> false);
      Alcotest.(check (option (float 0.01))) "a zero percent is a value"
        (Some 0.0) (Observed.to_option b.cache_hit_pct)
  | _ -> Alcotest.fail "expected 2 keeper efficiency rows");
  (* What the server does not say is refused. *)
  ignore
    (expect_err "an unknown window kind is refused"
       (Wire_runtime.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"QUARTER_TO_DATE" ~fleet_cache_hit:"null"
             ~rows:[]))
      : string);
  ignore
    (expect_err "a blank keeper is refused"
       (Wire_runtime.decode_efficiency_month ~observed_at:t0
          (answer ~window_kind:"MONTH_MTD" ~fleet_cache_hit:"null"
             ~rows:[ row ~keeper:"  " ~cache_read:"1" ~cache_hit:"null" ]))
      : string);
  ignore
    (expect_err "a negative count is refused"
       (Wire_runtime.decode_efficiency_month ~observed_at:t0
          (parse_json
             {|{"data":{"keeperEfficiency":{"month":"2026-10","windowKind":"MONTH_MTD",
                "generatedAt":1.0,"daysCovered":-1,
                "fleet":{"turnsTotal":0,"callsPerTurn":0.0,"toolSPerTurn":0.0,
                  "outputTokensPerTurn":0.0,"inputTokensPerTurn":0.0,
                  "costUsdPerTurn":0.0,"costComplete":true,"cacheHitPct":null},
                "keepers":[]}}}|}))
      : string);
  ignore
    (expect_err "a GraphQL error is refused"
       (Wire_runtime.decode_efficiency_month ~observed_at:t0
          (parse_json {|{"data":null,"errors":[{"message":"forbidden"}]}|}))
      : string)

let test_p1_7_wire_fleet_offline_vs_failing_ssot () =
  let mk ~name ~health ~paused ~keepalive_running : Wire_fleet.keeper_summary =
    {
      name;
      group = Some "MASC Core";
      company = "MASC Core";
      health;
      paused;
      keepalive_running;
      activation_mode = Wire_fleet.Activation_autonomous;
      runtime_id = "sonnet";
      model_id = Some "claude-sonnet-4";
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.unreported;
      last_turn_at_unix = None;
      active_turn = None;
    }
  in
  let keepers =
    [
      mk ~name:"k-working" ~health:Wire_fleet.Keeper_working ~paused:false
        ~keepalive_running:true;
      mk ~name:"k-healthy" ~health:Wire_fleet.Keeper_healthy ~paused:false
        ~keepalive_running:true;
      mk ~name:"k-degraded" ~health:Wire_fleet.Keeper_degraded ~paused:false
        ~keepalive_running:true;
      (* Live 8935 bug: failing keeper with keepalive_running=true MUST NOT inflate running_count *)
      mk ~name:"k-failing" ~health:Wire_fleet.Keeper_failing ~paused:false
        ~keepalive_running:true;
      (* Ordinary stopped/offline keepers MUST NOT inflate failing_count or running_count *)
      mk ~name:"k-offline-1" ~health:Wire_fleet.Keeper_offline ~paused:false
        ~keepalive_running:false;
      mk ~name:"k-offline-2" ~health:Wire_fleet.Keeper_offline ~paused:false
        ~keepalive_running:true;
      mk ~name:"k-paused" ~health:Wire_fleet.Keeper_paused ~paused:true
        ~keepalive_running:false;
      (* Verifier #243 finding 4: paused=true must match Fleet_store.fleet_health_counts precedence
         without double-counting into working_count or failing/offline into paused_count. *)
      mk ~name:"k-work-paused" ~health:Wire_fleet.Keeper_working ~paused:true
        ~keepalive_running:true;
      mk ~name:"k-fail-paused" ~health:Wire_fleet.Keeper_failing ~paused:true
        ~keepalive_running:false;
      mk ~name:"k-off-paused" ~health:Wire_fleet.Keeper_offline ~paused:true
        ~keepalive_running:false;
    ]
  in
  let groups = Wire_fleet.group_by_company keepers in
  Alcotest.(check int) "1 company group" 1 (List.length groups);
  let cg = List.hd groups in
  Alcotest.(check int) "running_count excludes failing/offline/paused" 3
    cg.running_count;
  Alcotest.(check int) "failing_count counts ONLY Keeper_failing (including paused=true)" 2
    cg.failing_count;
  Alcotest.(check int) "paused_count excludes failing & offline (no double count)" 2
    cg.paused_count;
  Alcotest.(check int) "working_count excludes paused working keeper (<= running_count)" 1
    cg.working_count

let test_tui_memory_os_and_runtime_setup_codecs () =
  (* 1. Writer health canonical stop + snapshot_file + available_acts *)
  let diff_json =
    parse_json
      {|{
        "schema_version": 1, "instance_id": "srv-1", "generated_at_unix": 1795252092.0,
        "data": {
          "scope": { "kind": "keeper", "keeper": "alpha" },
          "range": { "window": "24h", "from_rev": null, "to_rev": 1, "from_unix": 1795165692.0, "to_unix": 1795252092.0 },
          "counts": {
            "total_facts_now": 2, "added": 0, "updated": 0, "retracted": 0,
            "invalidated": 0, "journal_failures_in_window": 0,
            "journal_quarantines_in_window": 0, "undecodable_journal_lines": 0
          },
          "retrieval_heat": { "status": "complete", "hot": 0, "warm": 0, "cold": 0, "never_retrieved": 2, "total_events": 0, "unreadable_event_lines": 0 },
          "revisions": [], "added": [], "updated": [], "retracted": [], "invalidated": [],
          "writer_status": {
            "kind": "writer",
            "row": {
              "state": "stopped",
              "stop": "store_stopped_log_unreadable",
              "alarms": ["E1"],
              "available_acts": ["adopt", "restart_reading"],
              "snapshot_file": { "sha": "abcdef0123456789", "bytes": 512 }
            }
          }
        }
      }|}
  in
  let decoded_diff = expect_ok "memory diff with canonical stop & snapshot_file"
      (Wire_memory_diff.decode_memory_diff diff_json) in
  (match decoded_diff.body with
  | Wire_memory_diff.Keeper_diff
      {
        writer_status =
          Some
            (Wire_memory_diff.Keeper_writer_active
               { state; available_act_tokens; snapshot_file });
        _;
      } ->
      Alcotest.(check bool) "state decodes canonical stop field" true
        (state = Wire_world_memory.Writer_stopped "store_stopped_log_unreadable");
      Alcotest.(check (list string)) "available_acts decoded"
        [ "adopt"; "restart_reading" ] available_act_tokens;
      Alcotest.(check bool) "snapshot_file present decoded" true
        (snapshot_file = Some (Wire_world_memory.Snapshot_file_present { sha = "abcdef0123456789"; bytes = 512 }))
  | _ -> Alcotest.fail "expected Keeper_diff with Keeper_writer_active");
  (* 2. decode_memory_os_internals *)
  let internals_json =
    parse_json
      {|{
        "keeper": "alpha",
        "compaction": {
          "present": true, "epoch_count": 2, "archived_turns_count": 14,
          "anchor_bytes": 2048, "latest_epoch_id": 2,
          "covers_through_turn": "turn-14", "archived_epochs_through": 1,
          "observations_count": 9
        },
        "canonical_turns": {
          "present": true, "turn_count": 18, "latest_turn_id": "turn-18",
          "latest_runtime_kind": "acp_cli", "latest_runtime_id": "vibe_acp.devstral-2",
          "compaction_watermark_seq": 14, "compaction_watermark_epoch": 2,
          "history_resets_count": 0
        },
        "memory_digest": {
          "present": true, "revision": 7, "digest_sha256": "deadbeef12345678",
          "bytes": 1024, "fact_count": 11, "derived_count": 2
        },
        "librarian_molt": {
          "writer_kind": "writer", "writer_state": "idle",
          "pending_molt": { "kind": "structural", "epoch_id": 2 },
          "pending_molt_categories": ["fact", "lesson"],
          "available_acts": ["resume"]
        }
      }|}
  in
  let mi = expect_ok "memory_os_internals"
      (Wire_keeper_memory_journal.decode_memory_os_internals internals_json) in
  Alcotest.(check string) "internals keeper" "alpha" mi.keeper;
  Alcotest.(check int) "compaction epochs" 2 mi.compaction.epoch_count;
  Alcotest.(check (option int)) "typed observation count" (Some 9) mi.compaction.observations_count;
  Alcotest.(check (option string)) "canonical runtime_kind" (Some "acp_cli")
    mi.canonical_turns.latest_runtime_kind;
  Alcotest.(check (option int)) "digest revision" (Some 7) mi.memory_digest.revision;
  Alcotest.(check (option string)) "pending molt kind" (Some "structural")
    mi.librarian_molt.pending_molt_kind;
  Alcotest.(check (list string)) "pending molt categories" [ "fact"; "lesson" ]
    mi.librarian_molt.pending_molt_categories;
  (* 3. Wire_runtime provider_id + declared_reasoning_effort *)
  let qwen =
    resolved_runtime_json ~id:"ollama_cloud.qwen3-high"
      ~provider_id:"ollama_cloud" ~provider:"Ollama Cloud" ~model:"qwen3-coder"
      ~effort:"high"
      ~admission:
        (`Assoc
          [ "declaredMax", `Int 4
          ; "enforcedForRuntime", `Bool true
          ; ( "slots"
            , `Assoc
                [ "maxSlots", `Int 4
                ; "active", `Int 4
                ; "available", `Int 0
                ; "queueLength", `Int 20
                ] )
          ])
      ()
  in
  let other =
    resolved_runtime_json ~id:"other.model" ~provider_id:"other"
      ~provider:"Other" ~model:"m" ()
  in
  (* [primary] is a lane, so the default route names no runtime; the default
     runtime is the lane's head. *)
  let res, _ =
    expect_ok "runtime admission"
      (Wire_runtime.decode_runtime_resolved
         (runtime_resolved_answer ~default_route:(`String "primary")
            ~default_runtime:qwen
            ~lanes:
              [ resolved_lane_json ~id:"primary" ~declared:true
                  [ "ollama_cloud.qwen3-high" ] ]
            ~runtimes:[ qwen; other ] ()))
  in
  Alcotest.(check (list string))
    "a lane as the default route marks its head runtime as the default"
    [ "ollama_cloud.qwen3-high" ]
    (List.filter_map
       (fun (r : Wire_runtime.runtime_option) ->
         if r.is_default then Some r.id else None)
       res.runtimes);
  let rt0 = List.hd res.runtimes in
  Alcotest.(check string) "provider_id preserved" "ollama_cloud" rt0.provider_id;
  Alcotest.(check (option string)) "declared_reasoning_effort decoded"
    (Some "high") rt0.declared_reasoning_effort;
  let admission = List.assoc rt0.id res.provider_admission in
  let counts = Option.get admission.snapshot in
  Alcotest.(check int) "no available permits is an observed zero" 0 counts.available;
  Alcotest.(check int) "waiting provider requests" 20 counts.queue_length;
  (* 5. Runtime config raw meta, assignment CAS encoder, setup inventory & keyring_host receipt *)
  let raw_json =
    parse_json
      {|{"data":{"runtimeConfigRaw":{
        "path": "/p/runtime.toml",
        "sourceRevision": "sha-rev-99",
        "sourceText": "[runtime]\ndefault = \"primary\"\n[runtime.assignments]\nalpha = \"ollama_cloud.qwen3-high\"\n\"beta-1\" = \"primary\"\n"
      }}}|}
  in
  let meta = expect_ok "runtime_config_raw_meta"
      (Wire_runtime.decode_runtime_config_raw_meta raw_json) in
  Alcotest.(check string) "raw source_revision" "sha-rev-99" meta.source_revision;
  Alcotest.(check (option string)) "assignment alpha"
    (Some "ollama_cloud.qwen3-high") (List.assoc_opt "alpha" meta.assignments);
  Alcotest.(check (option string)) "assignment beta-1"
    (Some "primary") (List.assoc_opt "beta-1" meta.assignments);
  (* TOML edge cases parsed via Otoml: inline table, dotted keys, # inside strings,
     fake [runtime.assignments] inside multiline strings, non-strings, malformed TOML. *)
  let decode_assignments source_text =
    let json =
      `Assoc
        [
          ( "data",
            `Assoc
              [
                ( "runtimeConfigRaw",
                  `Assoc
                    [
                      ("path", `String "/p/runtime.toml");
                      ("sourceRevision", `String "rev-edge");
                      ("sourceText", `String source_text);
                    ] );
              ] );
        ]
    in
    (expect_ok "decode_runtime_config_raw_meta edge case"
       (Wire_runtime.decode_runtime_config_raw_meta json))
      .assignments
  in
  Alcotest.(check (list (pair string string)))
    "inline table and hash inside string parsed by Otoml"
    [ ("alpha", "prov.model#1") ]
    (decode_assignments
       "[runtime]\nassignments = { alpha = \"prov.model#1\", bad = 42 } # trailing\n");
  Alcotest.(check (list (pair string string)))
    "dotted key and multiline string distraction parsed by Otoml"
    [ ("gamma", "prov.v2") ]
    (decode_assignments
       "note = \"\"\"\n[runtime.assignments]\nfake = \"should-not-parse\"\n\"\"\"\nruntime.assignments.gamma = \"prov.v2\"\n");
  Alcotest.(check (list (pair string string)))
    "malformed TOML fails empty" []
    (decode_assignments "[runtime.assignments\nbroken = \"x\"\n");
  let assign_body =
    Wire_runtime.encode_runtime_assignment ~keeper_name:"alpha"
      ~runtime_id:(Some "primary") ~source_revision:(Some "sha-rev-99")
      ~previous_runtime_id:(Some "ollama_cloud.qwen3-high") ()
  in
  Alcotest.(check bool) "assignment CAS body carries expected_assignment_revision" true
    (Yojson.Safe.Util.member "expected_assignment_revision" assign_body <> `Null);
  let inv_json =
    parse_json
      {|{"data": {"setupInventory": {
        "defaultRuntimeId": "primary",
        "integrations": [{
          "id": "vibe_acp",
          "displayName": "Mistral Vibe",
          "protocol": "acp",
          "origin": "RUNTIME_CONFIG",
          "setupSupport": "EXISTING_BINDING",
          "enabled": true,
          "credentialKind": "NONE",
          "hostLogin": "SIGN_IN",
          "apiKeyWritable": false,
          "configuredRuntimeIds": ["vibe_acp.devstral-2"]
        }],
        "accountEmails": [
          {"integrationId": "codex_a", "account": {"__typename": "SetupAccountRead", "email": "a@example.com", "plan": ["promax"]}},
          {"integrationId": "claude_b", "account": {"__typename": "SetupAccountNotRead", "cause": "ENVIRONMENT_CREDENTIAL"}},
          {"integrationId": "claude_c", "account": {"__typename": "SetupAccountNotRead", "cause": "SOURCE_UNAVAILABLE"}},
          {"integrationId": "claude_d", "account": {"__typename": "SetupAccountNotRead", "cause": "SOURCE_UNRECOGNIZED"}},
          {"integrationId": "claude_e", "account": {"__typename": "SetupAccountNotRead", "cause": "NOT_REPORTED"}},
          {"integrationId": "claude_f", "account": {"__typename": "SetupAccountNotRead", "cause": "INVALID_EMAIL"}}
        ]
      }}}|}
  in
  let inv = expect_ok "setup_inventory" (Wire_runtime.decode_setup_inventory inv_json) in
  Alcotest.(check int) "1 setup integration" 1 (List.length inv.integrations);
  Alcotest.(check bool) "setup inventory carries the host action" true
    ((List.hd inv.integrations).host_login = SIGN_IN);
  Alcotest.(check bool) "a CLI store refuses key replacement" false
    (List.hd inv.integrations).api_key_writable;
  Alcotest.(check (list (pair string string))) "account rows keep email, plan and cause"
    [ ("codex_a", "a@example.com · promax"); ("claude_b", "? environment_credential");
      ("claude_c", "? source_unavailable"); ("claude_d", "? source_unrecognized");
      ("claude_e", "? not_reported"); ("claude_f", "? invalid_email") ]
    (List.map
       (fun (row : Wire_runtime.setup_account_email) ->
         (row.integration_id, Wire_runtime.setup_account_line row.account))
       inv.account_emails);
  Alcotest.(check string) "vibe_acp setup_support" "existing_binding"
    (List.hd inv.integrations).setup_support;
  let receipt_json =
    parse_json
      {|{
        "login_id": "login-vibe-1",
        "integration_id": "vibe_acp",
        "account": "keyring_host",
        "account_ref": null,
        "authentication": "login_completed"
      }|}
  in
  let recp = expect_ok "setup_login_receipt keyring_host SSE"
      (Wire_runtime.decode_setup_login_receipt receipt_json) in
  Alcotest.(check string) "inferred status complete" "complete" recp.status;
  Alcotest.(check (option string)) "account keyring_host" (Some "keyring_host") recp.account;
  Alcotest.(check (option string)) "account_ref None" None recp.account_ref

(* The shapes Runtime_account_removal_setup.preview answers with. *)
let test_account_removal_preview_codec () =
  let removable =
    expect_ok "removable preview"
      (Wire_runtime.decode_account_removal_preview
         (parse_json
            {|{"integration_id":"claude-2","revision":"rev-1","state":"removable",
               "changes":[
                 {"kind":"table","path":"providers.claude-2"},
                 {"kind":"lane_candidate","lane":"fast","runtime":"rt-c2"},
                 {"kind":"exact_lane_slot","lane":"quiz","runtime":"rt-c2"},
                 {"kind":"media_override","key":"vision_reader","runtime":"rt-c2"},
                 {"kind":"assignment","keeper":"nick","runtime":"rt-c2"}],
               "login_store":null}|}))
  in
  Alcotest.(check string) "integration" "claude-2" removable.removal_integration_id;
  Alcotest.(check string) "revision" "rev-1" removable.removal_revision;
  (match removable.removal_state with
   | Wire_runtime.Removal_removable { changes; login_store } ->
       Alcotest.(check int) "every change kind" 5 (List.length changes);
       Alcotest.(check bool) "kinds in order" true
         (match changes with
          | [ Wire_runtime.Removal_table "providers.claude-2";
              Wire_runtime.Removal_lane_candidate { lane = "fast"; runtime = "rt-c2" };
              Wire_runtime.Removal_exact_lane_slot { lane = "quiz"; runtime = "rt-c2" };
              Wire_runtime.Removal_media_override { key = "vision_reader"; runtime = "rt-c2" };
              Wire_runtime.Removal_assignment { keeper = "nick"; runtime = "rt-c2" } ] -> true
          | _ -> false);
       Alcotest.(check (option string)) "inherited home has no login store" None login_store
   | Wire_runtime.Removal_refused _ -> Alcotest.fail "expected a removable preview");
  let refused =
    expect_ok "refused preview"
      (Wire_runtime.decode_account_removal_preview
         (parse_json
            {|{"integration_id":"claude-2","revision":"rev-1","state":"refused",
               "reason":"runtime.default is rt-c2"}|}))
  in
  (match refused.removal_state with
   | Wire_runtime.Removal_refused reason ->
       Alcotest.(check string) "reason" "runtime.default is rt-c2" reason
   | Wire_runtime.Removal_removable _ -> Alcotest.fail "expected a refused preview");
  ignore
    (expect_err "an unknown state"
       (Wire_runtime.decode_account_removal_preview
          (parse_json {|{"integration_id":"a","revision":"r","state":"maybe"}|})));
  ignore
    (expect_err "an unknown change kind"
       (Wire_runtime.decode_account_removal_preview
          (parse_json
             {|{"integration_id":"a","revision":"r","state":"removable",
                "changes":[{"kind":"secret"}],"login_store":null}|})));
  ignore
    (expect_err "no revision"
       (Wire_runtime.decode_account_removal_preview
          (parse_json {|{"integration_id":"a","state":"refused","reason":"x"}|})));
  Alcotest.(check string) "preview body" {|{"integration_id":"claude-2"}|}
    (Yojson.Safe.to_string (Wire_runtime.encode_account_removal_preview ~integration_id:"claude-2"));
  Alcotest.(check string) "remove body" {|{"integration_id":"claude-2","revision":"rev-1"}|}
    (Yojson.Safe.to_string
       (Wire_runtime.encode_account_remove ~integration_id:"claude-2" ~revision:"rev-1"))

let test_chat_queue_pages () =
  let page = parse_json
      {|{"state":"Queued","operations":[{"operation_id":"op-x","sequence":"101","state":"Queued","input":{"message":"hello"}}]}|} in
  let rows = expect_ok "server queue after sequence" (Wire_fleet.decode_chat_queue ~after:(Some 100L) page) in
  Alcotest.(check (list string)) "server ids" ["op-x"]
    (List.map (fun (op : Wire_fleet.chat_operation) -> Keeper_chat_operation.Operation_id.to_string op.id) rows);
  Alcotest.(check bool) "a repeated cursor cannot advance a read" true
    (Result.is_error (Wire_fleet.decode_chat_queue ~after:(Some 101L) page));
  Alcotest.(check bool) "incomplete provenance is rejected" true
    (Result.is_error (Wire_fleet.decode_chat_history (parse_json
      {|[{"id":"row","role":"user","content":"hi","ts":42,"delivery_key":{"kind":"operation","operation_id":"op-x"}}]|})))

let test_agui_chat_stream_and_history_provenance () =
  (* BUG-1: Real server AG-UI SSE frames *)
  (* The response head: RUN_STARTED carries the acceptance in metadata.masc
     (RFC-agui-1-0-conformance D2 「응답 머리」). *)
  let accepted_running =
    expect_ok "RUN_STARTED with a running interactive acceptance"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "RUN_STARTED",
              "timestamp": 1795252000000,
              "threadId": "keeper:alpha-leader",
              "runId": "keeper-operation-run-tui-99-1",
              "protocolVersion": "1.0",
              "metadata": {
                "masc": {
                  "operationId": "tui-99-1",
                  "state": "Running",
                  "queuedCount": 0,
                  "interactive": {
                    "outcome": "applied",
                    "chatControlToken": "ctrl-tok-77",
                    "signalled": true,
                    "resumed": false
                  }
                }
              }
            }|}))
  in
  (match accepted_running with
  | Wire_fleet.Chunk_accepted
      {
        operation_id = "tui-99-1";
        queued_count = 0;
        state = Keeper_chat_operation.State_name.Running;
        interactive_outcome =
          Some (Wire_fleet.Interactive_applied Wire_fleet.Applied_signalled);
        control_token = Some "ctrl-tok-77";
      } ->
      ()
  | _ -> Alcotest.fail "unexpected Chunk_accepted decode");
  (* A Steer that cut nothing carries the server's reason; a receipt that
     reports two interrupt results is refused. *)
  let steer_receipt fields =
    Wire_fleet.decode_chat_stream_chunk
      (parse_json
         (Printf.sprintf
            {|{"type": "RUN_STARTED", "timestamp": 1795252000100,
               "threadId": "keeper:alpha-leader",
               "runId": "keeper-operation-run-tui-99-3", "protocolVersion": "1.0",
               "metadata": {"masc": {"operationId": "tui-99-3", "state": "Queued",
                 "queuedCount": 1, "interactive": {"outcome": "applied",
                   "chatControlToken": "ctrl-tok-78", "resumed": false, %s}}}}|}
            fields))
  in
  (match steer_receipt {|"signalled": false, "interruptSkipped": "not_current"|} with
  | Ok
      (Wire_fleet.Chunk_accepted
        {
          interactive_outcome =
            Some
              (Wire_fleet.Interactive_applied
                (Wire_fleet.Applied_skipped Wire_fleet.Skipped_not_current));
          _;
        }) ->
      ()
  | Ok _ | Error _ -> Alcotest.fail "a skipped Steer did not decode its reason");
  Alcotest.(check bool) "a signalled and skipped receipt is refused" true
    (Result.is_error
       (steer_receipt {|"signalled": true, "interruptSkipped": "settling"|}));
  let accepted_queued =
    expect_ok "RUN_STARTED with a queued acceptance"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "RUN_STARTED",
              "timestamp": 1795252000500,
              "threadId": "keeper:alpha-leader",
              "runId": "keeper-operation-run-tui-99-2",
              "protocolVersion": "1.0",
              "metadata": {
                "masc": {
                  "operationId": "tui-99-2",
                  "state": "Queued",
                  "queuedCount": 1
                }
              }
            }|}))
  in
  (match accepted_queued with
  | Wire_fleet.Chunk_accepted
      {
        operation_id = "tui-99-2";
        queued_count = 1;
        state = Keeper_chat_operation.State_name.Queued;
        interactive_outcome = None;
        control_token = None;
      } ->
      ()
  | _ -> Alcotest.fail "unexpected queued Chunk_accepted decode");
  (* A chat stream's head always carries the acceptance. RUN_STARTED without
     it is the /ag-ui/events prime, which is not a chat chunk. *)
  Alcotest.(check bool) "RUN_STARTED without the acceptance is refused" true
    (Result.is_error
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json
             {|{"type":"RUN_STARTED","timestamp":1,"threadId":"default","runId":"session-1","protocolVersion":"1.0"}|})));
  let turn_started =
    expect_ok "KEEPER_TURN_STARTED strips keeper-operation-run- prefix"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001000,
              "name": "masc.KEEPER_TURN_STARTED",
              "value": {},
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match turn_started with
  | Wire_fleet.Chunk_run_started { operation_id = Some "tui-99-1" } -> ()
  | _ -> Alcotest.fail "expected Chunk_run_started with stripped operation_id");
  (* Finding #5: unprefixed arbitrary runId must NOT be treated as operation_id *)
  let turn_started_unprefixed =
    expect_ok "KEEPER_TURN_STARTED with unprefixed runId yields operation_id=None"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001000,
              "name": "masc.KEEPER_TURN_STARTED",
              "value": {},
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "arbitrary-run-42"
                }
              }
            }|}))
  in
  (match turn_started_unprefixed with
  | Wire_fleet.Chunk_run_started { operation_id = None } -> ()
  | _ -> Alcotest.fail "expected operation_id=None for unprefixed runId");
  (* A turn's end is not the run's: the run ends with RUN_FINISHED or
     RUN_ERROR from the operation record. *)
  List.iter
    (fun name ->
      match
        Wire_fleet.decode_chat_stream_chunk
          (parse_json
             (Printf.sprintf
                {|{"type":"CUSTOM","timestamp":1,"name":%S,"value":{},"metadata":{"masc":{"threadId":"keeper:alpha-leader","runId":"keeper-operation-run-tui-99-1"}}}|}
                name))
      with
      | Ok Wire_fleet.Chunk_ignored -> ()
      | Ok _ | Error _ -> Alcotest.failf "%s is not ignored" name)
    [ "masc.KEEPER_TURN_FINISHED"; "masc.KEEPER_TURN_FAILED" ];
  let text_delta =
    expect_ok "TEXT_MESSAGE_CONTENT without operation_id"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TEXT_MESSAGE_CONTENT",
              "timestamp": 1795252002.0,
              "messageId": "msg-a",
              "delta": "안녕하세요",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match text_delta with
  | Wire_fleet.Chunk_text_delta
      {
        operation_id = Some "tui-99-1";
        delta = "안녕하세요";
        owner = Wire_chat_journal.Server_text;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_text_delta");
  let text_delta_no_run =
    expect_ok "TEXT_MESSAGE_CONTENT without runId or operation_id"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1.0,"delta":"!","metadata":{"masc":{"threadId":"t"}}}|}))
  in
  (match text_delta_no_run with
  | Wire_fleet.Chunk_text_delta
      {
        operation_id = None;
        delta = "!";
        owner = Wire_chat_journal.Server_text;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_text_delta with None operation_id");
  (* Issue #54530: runtime attempt boundary & textResponse *)
  let attempt_started =
    expect_ok "CUSTOM KEEPER_RUNTIME_ATTEMPT_STARTED decodes as Chunk_runtime_attempt_started"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252002.1,
              "name": "masc.KEEPER_RUNTIME_ATTEMPT_STARTED",
              "value": {
                "runtime_id": "rt-2",
                "attempt_index": 2
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match attempt_started with
  | Wire_fleet.Chunk_runtime_attempt_started
      {
        operation_id = Some "tui-99-1";
        runtime_id = Some "rt-2";
        attempt_index = Some 2;
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_runtime_attempt_started with runtime_id & attempt_index");
  let text_delta_owned =
    expect_ok "TEXT_MESSAGE_CONTENT decodes textResponse"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TEXT_MESSAGE_CONTENT",
              "timestamp": 1795252002.2,
              "delta": "attempt 2",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1",
                  "textResponse": {
                    "content_generation": 2,
                    "stream_scope": 1
                  }
                }
              }
            }|}))
  in
  (match text_delta_owned with
  | Wire_fleet.Chunk_text_delta
      {
        operation_id = Some "tui-99-1";
        delta = "attempt 2";
        owner =
          Wire_chat_journal.Observed_response
            { content_generation = 2; stream_scope = 1 };
      } ->
      ()
  | _ -> Alcotest.fail "expected Observed_response on TEXT_MESSAGE_CONTENT");
  let server_text =
    expect_ok "TEXT_MESSAGE_CONTENT without textResponse is server text"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TEXT_MESSAGE_CONTENT",
              "timestamp": 1795252002.3,
              "delta": "reconcile",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match server_text with
  | Wire_fleet.Chunk_text_delta
      {
        operation_id = None;
        delta = "reconcile";
        owner = Wire_chat_journal.Server_text;
      } ->
      ()
  | _ -> Alcotest.fail "expected Server_text on TEXT_MESSAGE_CONTENT");
  ignore
    (expect_err "TEXT_MESSAGE_CONTENT rejects a textResponse named twice"
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json
             {|{
               "type": "TEXT_MESSAGE_CONTENT",
               "timestamp": 1.0,
               "delta": "bad",
               "metadata": {
                 "masc": {
                   "threadId": "t",
                   "textResponse": { "content_generation": 1, "stream_scope": 0 },
                   "textResponse": { "content_generation": 1, "stream_scope": 1 }
                 }
               }
             }|})));
  let reasoning_frame ?(masc_extra = {|,"reasoningResponse":{"content_generation":4,"stream_scope":2}|}) kind =
    Printf.sprintf
      {|{"type":"%s","timestamp":1795252001200,"messageId":"keeper-reasoning-keeper-operation-run-tui-99-1-4-2-0",%s"metadata":{"masc":{"threadId":"keeper:alpha-leader","runId":"keeper-operation-run-tui-99-1","thinkingBlockIndex":0%s}}}|}
      kind
      (if String.equal kind "REASONING_MESSAGE_CONTENT" then {|"delta":"checking logs",|}
       else if String.equal kind "REASONING_MESSAGE_START" then {|"role":"reasoning",|}
       else "")
      masc_extra
  in
  let think_delta =
    expect_ok "REASONING_MESSAGE_CONTENT"
      (Wire_fleet.decode_chat_stream_chunk (parse_json (reasoning_frame "REASONING_MESSAGE_CONTENT")))
  in
  (match think_delta with
  | Wire_fleet.Chunk_thinking_delta { operation_id = Some "tui-99-1"; delta = "checking logs"; owner = _ }
    ->
      ()
  | _ -> Alcotest.fail "expected Chunk_thinking_delta");
  List.iter
    (fun kind ->
      match Wire_fleet.decode_chat_stream_chunk (parse_json (reasoning_frame kind)) with
      | Ok Wire_fleet.Chunk_ignored -> ()
      | Ok _ | Error _ -> Alcotest.failf "expected %s to decode as Chunk_ignored" kind)
    [ "REASONING_START"; "REASONING_MESSAGE_START"; "REASONING_MESSAGE_END"; "REASONING_END" ];
  (match
     Wire_fleet.decode_chat_stream_chunk
       (parse_json (reasoning_frame ~masc_extra:"" "REASONING_MESSAGE_CONTENT"))
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "reasoning content without reasoningResponse decoded");
  (match
     Wire_fleet.decode_chat_stream_chunk
       (parse_json
          {|{"type":"CUSTOM","timestamp":1,"name":"masc.KEEPER_THINKING_DELTA","value":{"index":0,"delta":"x"},"metadata":{"masc":{"threadId":"t"}}}|})
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "the removed thinking CUSTOM decoded");
  let think_snap =
    expect_ok "CUSTOM KEEPER_THINKING_SNAPSHOT"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.3,
              "name": "masc.KEEPER_THINKING_SNAPSHOT",
              "value": {
                "index": 0,
                "snapshot": "full thought",
                "response": {"content_generation": 4, "stream_scope": 2}
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match think_snap with
  | Wire_fleet.Chunk_thinking_snapshot { snapshot = "full thought"; _ } -> ()
  | _ -> Alcotest.fail "expected Chunk_thinking_snapshot");
  (* TOOL_CALL_START / TOOL_CALL_ARGS / TOOL_CALL_END without toolCallId correlate by scope+block *)
  let tc_start =
    expect_ok "TOOL_CALL_START without toolCallId"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TOOL_CALL_START",
              "timestamp": 1795252001.4,
              "toolCallName": "masc_read_file",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "toolStreamScope": 2,
                  "toolCallBlockIndex": 1
                }
              }
            }|}))
  in
  (match tc_start with
  | Wire_fleet.Chunk_tool_start
      { tool_use_id = "scope-2-block-1"; tool_name = "masc_read_file"; _ } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_tool_start with scope-2-block-1");
  let tc_args =
    expect_ok "TOOL_CALL_ARGS"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TOOL_CALL_ARGS",
              "timestamp": 1795252001.5,
              "delta": "{\"path\":\"README.md\"}",
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "toolStreamScope": 2,
                  "toolCallBlockIndex": 1
                }
              }
            }|}))
  in
  (match tc_args with
  | Wire_fleet.Chunk_tool_args
      { tool_use_id = "scope-2-block-1"
      ; arguments = Wire_fleet.Args_appended "{\"path\":\"README.md\"}"; _ }
    ->
      ()
  | _ -> Alcotest.fail "expected Chunk_tool_args");
  (* A provider snapshot that rewrites the text comes as a masc CUSTOM whose
     value names the same occurrence; it replaces the row's arguments. *)
  (match
     expect_ok "masc.KEEPER_TOOL_CALL_ARGS_REPLACED"
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json
             {|{
               "type": "CUSTOM",
               "timestamp": 1795252001.6,
               "name": "masc.KEEPER_TOOL_CALL_ARGS_REPLACED",
               "value": {
                 "threadId": "keeper:alpha-leader",
                 "toolStreamScope": 2,
                 "toolCallBlockIndex": 1,
                 "toolCallId": "keeper-tool-run-1-0-2-1",
                 "snapshot": "{\"path\":\"CHANGELOG.md\"}"
               },
               "metadata": { "masc": { "threadId": "keeper:alpha-leader" } }
             }|}))
   with
   | Wire_fleet.Chunk_tool_args
       { tool_use_id = "scope-2-block-1"
       ; arguments = Wire_fleet.Args_replaced "{\"path\":\"CHANGELOG.md\"}"; _ } -> ()
   | _ -> Alcotest.fail "expected Chunk_tool_args replacing the arguments");
  let tc_end =
    expect_ok "TOOL_CALL_END closes arguments before result settlement"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "TOOL_CALL_END",
              "timestamp": 1795252001.6,
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "toolStreamScope": 2,
                  "toolCallBlockIndex": 1
                }
              }
            }|}))
  in
  (match tc_end with
  | Wire_fleet.Chunk_tool_block_end { tool_use_id = "scope-2-block-1"; _ } -> ()
  | _ -> Alcotest.fail "argument end must leave the tool unsettled");
  let tool_res =
    expect_ok "CUSTOM KEEPER_TOOL_RESULT_READY"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.7,
              "name": "masc.KEEPER_TOOL_RESULT_READY",
              "value": {
                "toolStreamScope": 2,
                "toolCallBlockIndex": 1,
                "executionId": "ex-1"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match tool_res with
  | Wire_fleet.Chunk_tool_end
      {
        tool_use_id = "scope-2-block-1";
        execution_id = Some "ex-1";
        ok = None;
        output_preview = None;
        _;
      } ->
      ()
  | _ ->
      Alcotest.fail
        "expected Chunk_tool_end with execution_id=Some ex-1 from KEEPER_TOOL_RESULT_READY");
  let native_start =
    expect_ok "CUSTOM KEEPER_NATIVE_TOOL_START"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.8,
              "name": "masc.KEEPER_NATIVE_TOOL_START",
              "value": {
                "toolCallId": "nt-1",
                "toolCallName": "Bash",
                "toolStreamScope": 1,
                "toolCallBlockIndex": 0
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  let native_occurrence =
    match native_start with
    | Wire_fleet.Chunk_tool_start
        { tool_use_id; tool_name = "Bash"; stream_scope = Some 1; _ } ->
        tool_use_id
    | _ -> Alcotest.fail "expected scoped Chunk_tool_start from KEEPER_NATIVE_TOOL_START"
  in
  Alcotest.(check string) "native tool uses namespaced stream occurrence when a provider ID is also present"
    "native:scope-1-block-0" native_occurrence;
  let native_end =
    expect_ok "CUSTOM KEEPER_NATIVE_TOOL_END error_reported -> ok=Some false"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.9,
              "name": "masc.KEEPER_NATIVE_TOOL_END",
              "value": {
                "toolCallId": "nt-1",
                "toolCallName": "Bash",
                "toolStreamScope": 1,
                "toolCallBlockIndex": 0,
                "completion": {
                  "kind": "error_reported",
                  "exit_code": 1
                }
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match native_end with
  | Wire_fleet.Chunk_tool_end
      { tool_use_id; tool_name = Some "Bash"; ok = Some false; _ } ->
      Alcotest.(check string) "native tool completion settles its original occurrence"
        native_occurrence tool_use_id
  | _ -> Alcotest.fail "expected native Chunk_tool_end with ok=Some false");
  let native_nonzero =
    expect_ok "CUSTOM KEEPER_NATIVE_TOOL_END completion_reported with nonzero exit_code -> ok=Some false"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.95,
              "name": "masc.KEEPER_NATIVE_TOOL_END",
              "value": {
                "toolCallId": "nt-2",
                "toolCallName": "Bash",
                "completion": {
                  "kind": "completion_reported",
                  "exit_code": 2
                }
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match native_nonzero with
  | Wire_fleet.Chunk_tool_end { tool_use_id = "native:nt-2"; ok = Some false; _ } -> ()
  | _ -> Alcotest.fail "expected ok=Some false for nonzero native exit_code");
  let approval_req =
    expect_ok "CUSTOM KEEPER_TOOL_APPROVAL_REQUESTED decodes Chunk_tool_approval_event"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252001.96,
              "name": "masc.KEEPER_TOOL_APPROVAL_REQUESTED",
              "value": {
                "tool_call_id": "tc-apr-1",
                "approval_id": "apr-1",
                "tool_call_name": "masc_git_push",
                "args": "{}",
                "question": "Allow?",
                "because": "policy"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match approval_req with
  | Wire_fleet.Chunk_tool_approval_event
      { tool_use_id = "tc-apr-1"; tool_name = Some "masc_git_push"; refresh_approvals = true; _ } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_tool_approval_event for KEEPER_TOOL_APPROVAL_REQUESTED");
  let provider_only =
    expect_ok "native tool without occurrence coordinates"
      (Wire_fleet.decode_chat_stream_chunk (parse_json
         {|{
              "type": "CUSTOM",
              "name": "masc.KEEPER_NATIVE_TOOL_START",
              "value": {
                "toolCallId": "nt-1",
                "toolCallName": "Bash"
              },
              "metadata": {
                "masc": {}
              }
            }|}))
  in
  (match provider_only with
  | Wire_fleet.Chunk_tool_start { tool_use_id; stream_scope = None; _ } ->
      Alcotest.(check string) "provider ID identifies an unscoped native tool" "native:nt-1" tool_use_id
  | _ -> Alcotest.fail "expected unscoped native Chunk_tool_start");
  let reply_details =
    expect_ok "CUSTOM KEEPER_REPLY_DETAILS"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252002.5,
              "name": "masc.KEEPER_REPLY_DETAILS",
              "value": {
                "reply": "안녕하세요!",
                "turn_outcome": "completed",
                "turn_ref": "trace-1#5"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader",
                  "runId": "keeper-operation-run-tui-99-1"
                }
              }
            }|}))
  in
  (match reply_details with
  | Wire_fleet.Chunk_reply_details
      {
        operation_id = Some "tui-99-1";
        reply = "안녕하세요!";
        turn_outcome = Some "completed";
        turn_ref = Some "trace-1#5";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_reply_details");
  let run_finished outcome =
    Wire_fleet.decode_chat_stream_chunk
      (parse_json
         (Printf.sprintf
            {|{
              "type": "RUN_FINISHED",
              "threadId": "keeper:alpha-leader",
              "timestamp": 1795252003000,
              "runId": "keeper-operation-run-tui-99-1",
              "outcome": {"type": %S}
            }|}
            outcome))
  in
  (match expect_ok "RUN_FINISHED success" (run_finished "success") with
  | Wire_fleet.Chunk_turn_done
      { operation_id = Some "tui-99-1"; turn_ref = None; reply = None } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_turn_done from RUN_FINISHED success");
  (match expect_ok "RUN_FINISHED cancelled" (run_finished "cancelled") with
  | Wire_fleet.Chunk_run_cancelled { operation_id = Some "tui-99-1" } -> ()
  | _ -> Alcotest.fail "expected Chunk_run_cancelled from RUN_FINISHED cancelled");
  Alcotest.(check bool) "an unknown run outcome is refused" true
    (Result.is_error (run_finished "interrupted"));
  Alcotest.(check bool) "RUN_FINISHED without an outcome is refused" true
    (Result.is_error
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json
             {|{"type":"RUN_FINISHED","threadId":"t","timestamp":1,"runId":"keeper-operation-run-tui-99-1"}|})));
  let run_err =
    expect_ok "RUN_ERROR"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "RUN_ERROR",
              "timestamp": 1795252004.0,
              "message": "provider unavailable",
              "code": "turn_failed"
            }|}))
  in
  (* RUN_ERROR names no run; the store keeps the operation the stream
     already has. *)
  (match run_err with
  | Wire_fleet.Chunk_error
      {
        operation_id = None;
        code = Some "turn_failed";
        message = "provider unavailable";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_error");
  (* A frame with runId and its stream fields at the top, the shape before
     AG-UI 1.0, is refused: they belong in metadata.masc. *)
  (match
     Wire_fleet.decode_chat_stream_chunk
       (parse_json
          {|{"type":"TEXT_MESSAGE_CONTENT","delta":"x","runId":"keeper-operation-run-tui-99-1"}|})
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "decoded a TEXT_MESSAGE_CONTENT without metadata.masc");
  (* A TOOL_CALL frame's toolCallId is the server's id for the occurrence.
     The row is named by the occurrence, and the provider's id comes from
     metadata.masc.providerToolCallId only. *)
  let tool_start masc =
    Wire_fleet.decode_chat_stream_chunk
      (parse_json
         (Printf.sprintf
            {|{"type":"TOOL_CALL_START","timestamp":1,"toolCallId":"keeper-tool-keeper-operation-run-op-1-17-2-0","toolCallName":"Read","metadata":{"masc":%s}}|}
            masc))
  in
  (match tool_start {|{"threadId":"t","toolStreamScope":2,"toolCallBlockIndex":0,"providerToolCallId":"toolu_7"}|} with
  | Ok (Wire_fleet.Chunk_tool_start
          { tool_use_id = "scope-2-block-0"; provider_tool_call_id = Some "toolu_7"; _ }) -> ()
  | _ -> Alcotest.fail "expected the provider id from metadata.masc.providerToolCallId");
  (match tool_start {|{"threadId":"t","toolStreamScope":2,"toolCallBlockIndex":0}|} with
  | Ok (Wire_fleet.Chunk_tool_start
          { tool_use_id = "scope-2-block-0"; provider_tool_call_id = None; _ }) -> ()
  | _ -> Alcotest.fail "the server toolCallId was read as the provider id");
  (* Known non-visual frames decode to Chunk_ignored; unknown frames return Error *)
  Alcotest.(check bool) "TEXT_MESSAGE_START -> Chunk_ignored" true
    (expect_ok "text start"
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json {|{"type":"TEXT_MESSAGE_START","timestamp":1.0,"messageId":"m1","role":"assistant","metadata":{"masc":{"threadId":"t"}}}|}))
    = Wire_fleet.Chunk_ignored);
  Alcotest.(check bool) "KEEPER_STREAM_PING -> Chunk_ignored" true
    (expect_ok "ping"
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json {|{"type":"CUSTOM","timestamp":1.0,"name":"masc.KEEPER_STREAM_PING","value":null,"metadata":{"masc":{"threadId":"t"}}}|}))
    = Wire_fleet.Chunk_ignored);
  ignore
    (expect_err "unknown CUSTOM rejected"
       (Wire_fleet.decode_chat_stream_chunk
          (parse_json {|{"type":"CUSTOM","timestamp":1.0,"name":"MYSTERY_FRAME","value":{},"metadata":{"masc":{"threadId":"t"}}}|}))
      : string);
  (* BUG-2 & BUG-7: /chat/history/page with role=request_failure, delivery_key, transcript_slot, failure_kind *)
  let page =
    expect_ok "history page with request_failure & provenance"
      (Wire_fleet.decode_chat_history_page
         (parse_json
            {|{
              "messages": [
                {
                  "id": "msg-100-1",
                  "role": "user",
                  "speaker_authority":"owner",
                  "content": "음",
                  "ts": 1795252000.0,
                  "delivery_key": { "kind": "operation", "operation_id": "tui-99-1" },
                  "transcript_slot": { "kind": "accepted_user" }
                },
                {
                  "id": "msg-100-2",
                  "role": "request_failure",
                  "content": "provider failed",
                  "ts": 1795252005.0,
                  "failure_kind": "turn_exception",
                  "delivery_key": { "kind": "operation", "operation_id": "tui-99-1" },
                  "transcript_slot": { "kind": "settled_failure" }
                }
              ],
              "has_more": false,
              "next_cursor": null
            }|}))
  in
  Alcotest.(check int) "2 history rows decoded" 2 (List.length page.messages);
  let u_msg = List.nth page.messages 0 in
  let f_msg = List.nth page.messages 1 in
  Alcotest.(check (option string)) "user operation_id" (Some "tui-99-1") (Wire_fleet.accepted_input_operation u_msg);
  Alcotest.(check bool) "failure role is Role_request_failure" true
    (f_msg.role = Wire_fleet.Role_request_failure);
  Alcotest.(check (option string)) "failure operation_id" (Some "tui-99-1") (Wire_fleet.terminal_operation f_msg);
  Alcotest.(check (option string)) "failure_kind" (Some "turn_exception") f_msg.failure_kind;
  (* Persisted blocks thinking & trace extraction (visible, redacted, partial, fail-closed) *)
  let thinking_page =
    expect_ok "history page with thinking and trace blocks"
      (Wire_fleet.decode_chat_history_page
         (parse_json
            {|{
              "messages": [
                {
                  "id": "msg-think-1",
                  "role": "assistant",
                  "content": "Done.",
                  "ts": 1795252100.0,
                  "blocks": [
                    { "t": "thinking", "content": "Plan step 1" },
                    { "t": "image", "src": "/api/v1/media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "cap": "Report" },
                    { "t": "image", "src": "https://example.invalid/api/v1/media/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
                    { "t": "image", "src": "/api/v1/media/not-a-sha256-token-long-enough" },
                    { "t": "trace", "trace": [
                      { "kind": "think", "text": "Inspect file" },
                      { "kind": "reason", "text": "Check diff", "detail": "2 hunks" }
                    ]}
                  ]
                },
                {
                  "id": "msg-think-2",
                  "role": "assistant",
                  "content": "Redacted reply.",
                  "ts": 1795252105.0,
                  "blocks": [
                    { "t": "thinking", "content": "", "redacted": true }
                  ]
                },
                {
                  "id": "msg-think-3",
                  "role": "assistant",
                  "content": "Mixed reply.",
                  "ts": 1795252110.0,
                  "blocks": [
                    { "t": "thinking", "content": "Visible thought" },
                    { "t": "trace", "trace": [
                      { "kind": "think", "text": "", "content_withheld": true }
                    ]}
                  ]
                },
                {
                  "id": "msg-think-4",
                  "role": "assistant",
                  "content": "Malformed redacted flag.",
                  "ts": 1795252115.0,
                  "blocks": [
                    { "t": "thinking", "content": "MUST_NOT_LEAK", "redacted": "yes" }
                  ]
                }
              ],
              "has_more": false,
              "next_cursor": null
            }|}))
  in
  let reply = List.hd thinking_page.messages in
  Alcotest.(check string) "retained media preserves original reply" "Done." reply.content;
  Alcotest.(check (list (pair string (option string)))) "only canonical workspace image is retained"
    [ ("/api/v1/media/" ^ String.make 64 'a', Some "Report") ]
    (List.map (fun (image : Wire_fleet.retained_image) -> image.media_path, image.caption)
       reply.retained_images);
  (match (List.nth thinking_page.messages 0).thinking with
  | Some (Wire_fleet.Thinking_visible s) ->
      Alcotest.(check string) "blocks thinking extracted"
        "Plan step 1\n\nInspect file\n\nCheck diff\n2 hunks" s
  | Some (Wire_fleet.Thinking_redacted | Wire_fleet.Thinking_partial _) | None ->
      Alcotest.fail "expected Thinking_visible");
  (match (List.nth thinking_page.messages 1).thinking with
  | Some Wire_fleet.Thinking_redacted -> ()
  | Some (Wire_fleet.Thinking_visible _ | Wire_fleet.Thinking_partial _) | None ->
      Alcotest.fail "expected Thinking_redacted");
  (match (List.nth thinking_page.messages 2).thinking with
  | Some (Wire_fleet.Thinking_partial s) ->
      Alcotest.(check string) "mixed visible+withheld preserves partial signal"
        "Visible thought" s
  | Some (Wire_fleet.Thinking_visible _ | Wire_fleet.Thinking_redacted) | None ->
      Alcotest.fail "expected Thinking_partial");
  Alcotest.(check bool) "non-bool redacted fails closed without exposing content"
    true (Option.is_none (List.nth thinking_page.messages 3).thinking);
  (* Turn interrupt response decoder *)
  let int_resp =
    expect_ok "turn interrupt response"
      (Wire_fleet.decode_turn_interrupt_response
         (parse_json
            {|{"request_id":"tui-99-1","chat_control_token":"ctrl-88","signalled":true}|}))
  in
  Alcotest.(check bool) "interrupt signalled" true int_resp.signalled;
  Alcotest.(check (option string)) "interrupt chat_control_token"
    (Some "ctrl-88") int_resp.chat_control_token

let test_keeper_memory_facts_activity_and_health_decoders () =
  (* 1. Endpoint builders *)
  Alcotest.(check string) "memory-facts path"
    "/api/v1/keepers/e-masc-leader/memory-facts"
    (Wire_keeper_memory.keeper_memory_facts_path ~keeper:"e-masc-leader");
  Alcotest.(check string) "memory-activity path"
    "/api/v1/keepers/e-masc-leader/memory-journal?activity=1&limit=50"
    (Wire_keeper_memory.keeper_memory_activity_path ~keeper:"e-masc-leader" ());
  Alcotest.(check string) "memory-health fleet path"
    "/api/v1/dashboard/keeper-memory-health"
    (Wire_keeper_memory_health.keeper_memory_health_path ());
  Alcotest.(check string) "memory-health scoped path"
    "/api/v1/dashboard/keeper-memory-health?keeper=alpha%201"
    (Wire_keeper_memory_health.keeper_memory_health_path ~keeper:"alpha 1" ());

  (* 2. decode_keeper_memory_facts: present + observed/board/derived + retrieval + source_bound *)
  let facts_json =
    parse_json
      {|{
        "keeper": "alpha",
        "dashboard_surface": "keeper_memory_facts",
        "ordinary": {
          "present": true,
          "revision": 12,
          "snapshot_sha256": "abc123def456",
          "updated_at": 1795252000.0,
          "facts": [
            {
              "memory_id": "m-1",
              "claim": "Always run dune build @check",
              "category": "lesson",
              "origin": "authored",
              "first_seen": 1795200000.0,
              "last_seen": 1795251000.0,
              "basis": { "kind": "observed", "board": { "post_id": "p-42", "comment_id": "c-7" } },
              "merged_from": ["m-raw-1", "m-raw-2"],
              "events": {
                "retrieved_count": 5,
                "retrieved_distinct_days": 2,
                "last_retrieved_at": 1795251500.0,
                "retracted_count": 0,
                "revised_from": ["m-0"]
              }
            },
            {
              "memory_id": "m-2",
              "claim": "Derived synthesis rule",
              "category": "custom_topic",
              "origin": "injected",
              "first_seen": 1795200100.0,
              "last_seen": 1795251100.0,
              "basis": { "kind": "derived", "derivations": [{ "rule_id": "r-synth", "premise_ids": ["m-1"] }] },
              "events": {
                "retrieved_count": 0,
                "retrieved_distinct_days": 0,
                "last_retrieved_at": null,
                "retracted_count": 1,
                "revised_from": []
              }
            }
          ],
          "support_invalidations": [
            {
              "memory_id": "m-inv",
              "claim": "Stale derived claim",
              "basis": { "kind": "observed" },
              "missing_premise_ids": ["m-gone"]
            }
          ]
        },
        "source_bound": {
          "present": true,
          "revision": 3,
          "updated_at": 1795252000.0,
          "facts": [
            { "claim": "Config lives in runtime.toml", "first_seen": 1795210000.0, "path": "docs/README.md", "sha256": "deadbeef" }
          ],
          "invalidations": [
            { "source_path": "docs/OLD.md", "invalidated_at": 1795250000.0, "reason": "source_changed" }
          ]
        },
        "events_unreadable_lines": 0,
        "events_read_error": null
      }|}
  in
  let mf = expect_ok "memory facts present" (Wire_keeper_memory.decode_keeper_memory_facts facts_json) in
  Alcotest.(check string) "facts keeper" "alpha" mf.keeper;
  (match mf.ordinary with
  | Wire_keeper_memory.Memory_store_present ord ->
      Alcotest.(check int) "ordinary rev" 12 ord.revision;
      Alcotest.(check int) "2 ordinary facts" 2 (List.length ord.facts);
      Alcotest.(check int) "1 support invalidation" 1 (List.length ord.support_invalidations);
      let f0 = List.nth ord.facts 0 in
      let f1 = List.nth ord.facts 1 in
      Alcotest.(check string) "cat0" "lesson"
        (Wire_keeper_memory.memory_fact_category_to_string f0.category);
      Alcotest.(check string) "cat1 custom" "custom_topic"
        (Wire_keeper_memory.memory_fact_category_to_string f1.category);
      Alcotest.(check (list string)) "f0 merged_from decoded"
        [ "m-raw-1"; "m-raw-2" ] f0.merged_from;
      Alcotest.(check (list string)) "f1 absent merged_from defaults empty"
        [] f1.merged_from;
      (match f0.events.retrieval with
      | Wire_keeper_memory.Retrieved { count = 5; distinct_days = 2; _ } -> ()
      | Wire_keeper_memory.Retrieved _ | Wire_keeper_memory.Never_retrieved ->
          Alcotest.fail "expected Retrieved 5/2");
      (match f1.events.retrieval with
      | Wire_keeper_memory.Never_retrieved -> ()
      | Wire_keeper_memory.Retrieved _ -> Alcotest.fail "expected Never_retrieved")
  | Wire_keeper_memory.Memory_store_absent | Wire_keeper_memory.Memory_store_read_error _ ->
      Alcotest.fail "expected present ordinary memory");
  (match mf.source_bound with
  | Wire_keeper_memory.Memory_store_present sb ->
      Alcotest.(check int) "1 source fact" 1 (List.length sb.facts);
      Alcotest.(check int) "1 source invalidation" 1 (List.length sb.invalidations)
  | Wire_keeper_memory.Memory_store_absent | Wire_keeper_memory.Memory_store_read_error _ ->
      Alcotest.fail "expected present source_bound memory");
  (* Absent & read_error states *)
  let mf_states =
    expect_ok "absent + read_error"
      (Wire_keeper_memory.decode_keeper_memory_facts
         (parse_json
            {|{
              "keeper": "beta",
              "ordinary": { "present": false },
              "source_bound": { "read_error": "disk corrupt" },
              "events_unreadable_lines": 2,
              "events_read_error": "tail truncated"
            }|}))
  in
  (match mf_states.ordinary, mf_states.source_bound with
  | Wire_keeper_memory.Memory_store_absent, Wire_keeper_memory.Memory_store_read_error "disk corrupt" -> ()
  | _ -> Alcotest.fail "expected absent ordinary + read_error source_bound");
  (* Strict rejections on memory-facts *)
  ignore
    (expect_err "reject blank merged_from entry"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{
               "keeper": "alpha",
               "ordinary": {
                 "present": true, "revision": 1, "snapshot_sha256": "aa", "updated_at": 1.0,
                 "facts": [{
                   "memory_id": "m1", "claim": "x", "category": "fact", "origin": "authored",
                   "first_seen": 1.0, "last_seen": 2.0,
                   "basis": { "kind": "observed" },
                   "merged_from": ["  "],
                   "events": { "retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": null, "retracted_count": 0, "revised_from": [] }
                 }],
                 "support_invalidations": []
               },
               "source_bound": { "present": false },
               "events_unreadable_lines": 0,
               "events_read_error": null
             }|})));
  ignore
    (expect_err "reject forbidden category 'all'"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{
               "keeper": "alpha",
               "ordinary": {
                 "present": true, "revision": 1, "snapshot_sha256": "aa", "updated_at": 1.0,
                 "facts": [{
                   "memory_id": "m1", "claim": "x", "category": "all", "origin": "authored",
                   "first_seen": 1.0, "last_seen": 2.0, "basis": {"kind": "observed"},
                   "events": {"retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": null, "retracted_count": 0, "revised_from": []}
                 }],
                 "support_invalidations": []
               },
               "source_bound": { "present": false },
               "events_unreadable_lines": 0,
               "events_read_error": null
             }|}))
      : string);
  ignore
    (expect_err "reject inconsistent retrieval count=0 with timestamp"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{
               "keeper": "alpha",
               "ordinary": {
                 "present": true, "revision": 1, "snapshot_sha256": "aa", "updated_at": 1.0,
                 "facts": [{
                   "memory_id": "m1", "claim": "x", "category": "fact", "origin": "authored",
                   "first_seen": 1.0, "last_seen": 2.0, "basis": {"kind": "observed"},
                   "events": {"retrieved_count": 0, "retrieved_distinct_days": 0, "last_retrieved_at": 5.0, "retracted_count": 0, "revised_from": []}
                 }],
                 "support_invalidations": []
               },
               "source_bound": { "present": false },
               "events_unreadable_lines": 0,
               "events_read_error": null
             }|}))
      : string);

  (* 3. decode_keeper_memory_activity: all 8 closed kinds + shape rejections *)
  let act_json =
    parse_json
      {|{
        "keeper": "alpha",
        "returned": 8,
        "undecodable_lines": 1,
        "entries": [],
        "activity": {
          "limit": 50,
          "journal_lines": 8,
          "notes": ["oldest lines truncated"],
          "events": [
            {"identity":"e1","recorded_at":1795252001.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null},
            {"identity":"e2","recorded_at":1795252002.0,"revision":2,"kind":"reobserved","before":[{"memory_id":"f1","claim":"c1"}],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null},
            {"identity":"e3","recorded_at":1795252003.0,"revision":3,"kind":"revised","before":[{"memory_id":"f1","claim":"c1"}],"after":[{"memory_id":"f2","claim":"c2"}],"reason":"refined"},
            {"identity":"e4","recorded_at":1795252004.0,"revision":4,"kind":"absorbed","before":[{"memory_id":"f2","claim":"c2"}],"after":[{"memory_id":"f3","claim":"c3"}],"reason":"merged"},
            {"identity":"e5","recorded_at":1795252005.0,"revision":5,"kind":"retracted","before":[{"memory_id":"f3","claim":"c3"}],"after":[],"reason":"superseded"},
            {"identity":"e6","recorded_at":1795252006.0,"revision":6,"kind":"removed","before":[{"memory_id":"f4","claim":"c4"}],"after":[],"reason":null},
            {"identity":"e7","recorded_at":1795252007.0,"revision":7,"kind":"invalidated","before":[{"memory_id":"f5","claim":"c5"}],"after":[],"reason":"missing premise"},
            {"identity":"e8","recorded_at":1795252008.0,"revision":8,"kind":"relation_unavailable","before":[{"memory_id":"f6","claim":"c6"}],"after":[],"reason":"legacy log missing link"}
          ]
        }
      }|}
  in
  let act = expect_ok "memory activity 8 kinds" (Wire_keeper_memory.decode_keeper_memory_activity act_json) in
  Alcotest.(check int) "8 events decoded" 8 (List.length act.events);
  Alcotest.(check int) "undecodable_lines" 1 act.undecodable_lines;
  Alcotest.(check bool) "kind 0 created" true
    (Wire_keeper_memory.equal_memory_activity_kind (List.nth act.events 0).kind
       Wire_keeper_memory.Activity_created);
  Alcotest.(check bool) "kind 7 relation_unavailable" true
    (Wire_keeper_memory.equal_memory_activity_kind (List.nth act.events 7).kind
       Wire_keeper_memory.Activity_relation_unavailable);
  ignore
    (expect_err "reject unknown activity kind"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"teleported","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject created with non-empty before"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"created","before":[{"memory_id":"f0","claim":"old"}],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject removed with null claim"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"removed","before":[{"memory_id":"f0","claim":null}],"after":[],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject relation_unavailable with empty before"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"relation_unavailable","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":"missing link"}]}}|}))
      : string);
  ignore
    (expect_err "reject activity event missing reason field"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":1.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}]}]}}|}))
      : string);
  ignore
    (expect_err "reject activity event with negative recorded_at"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":1,"notes":[],"events":[{"identity":"x","recorded_at":-5.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null}]}}|}))
      : string);
  ignore
    (expect_err "reject duplicate activity identities"
       (Wire_keeper_memory.decode_keeper_memory_activity
          (parse_json
             {|{"keeper":"alpha","undecodable_lines":0,"activity":{"limit":10,"journal_lines":2,"notes":[],"events":[{"identity":"dup","recorded_at":1.0,"revision":1,"kind":"created","before":[],"after":[{"memory_id":"f1","claim":"c1"}],"reason":null},{"identity":"dup","recorded_at":2.0,"revision":2,"kind":"created","before":[],"after":[{"memory_id":"f2","claim":"c2"}],"reason":null}]}}|}))
      : string);
  (* Additional strict memory-facts rejections: bad custom category, empty premise_ids, missing support_invalidations *)
  ignore
    (expect_err "reject consecutive underscore category a__b"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[{"memory_id":"m1","claim":"x","category":"a__b","origin":"authored","first_seen":1.0,"last_seen":2.0,"basis":{"kind":"observed"},"events":{"retrieved_count":0,"retrieved_distinct_days":0,"last_retrieved_at":null,"retracted_count":0,"revised_from":[]}}],"support_invalidations":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);
  ignore
    (expect_err "reject trailing underscore category a_"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[{"memory_id":"m1","claim":"x","category":"a_","origin":"authored","first_seen":1.0,"last_seen":2.0,"basis":{"kind":"observed"},"events":{"retrieved_count":0,"retrieved_distinct_days":0,"last_retrieved_at":null,"retracted_count":0,"revised_from":[]}}],"support_invalidations":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);
  ignore
    (expect_err "reject derived fact with empty premise_ids"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[{"memory_id":"m1","claim":"x","category":"fact","origin":"authored","first_seen":1.0,"last_seen":2.0,"basis":{"kind":"derived","derivations":[{"rule_id":"r1","premise_ids":[]}]},"events":{"retrieved_count":0,"retrieved_distinct_days":0,"last_retrieved_at":null,"retracted_count":0,"revised_from":[]}}],"support_invalidations":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);
  ignore
    (expect_err "reject ordinary present missing support_invalidations"
       (Wire_keeper_memory.decode_keeper_memory_facts
          (parse_json
             {|{"keeper":"alpha","ordinary":{"present":true,"revision":1,"snapshot_sha256":"aa","updated_at":1.0,"facts":[]},"source_bound":{"present":false},"events_unreadable_lines":0,"events_read_error":null}|}))
      : string);

  (* 4. decode_keeper_memory_health_fleet (v19): 24-bin age_bins + facts_by_hour + strict rejections *)
  let bins_24_str =
    "[" ^ String.concat "," (List.init 24 (fun i -> string_of_int i)) ^ "]"
  in
  let health_json =
    parse_json
      (Printf.sprintf
         {|{
           "schema": "keeper.memory_os.current_health.v19",
           "generated_at": 1795252099.0,
           "keepers": [
             {
               "keeper_id": "alpha",
               "revision": 12,
               "updated_at": 1795252000.0,
               "facts": 276,
               "observed_facts": 200,
               "derived_facts": 76,
               "support_invalidations": 1,
               "snapshot_bytes": 40960,
               "added": 14,
               "removed": 3,
               "snapshot_present": true,
               "age_bins": %s,
               "facts_by_hour": [
                 {"recorded_at": 1795240000.0, "facts": 265},
                 {"recorded_at": 1795252000.0, "facts": 276}
               ],
               "librarian_failures": 0,
               "vision_ingest_errors": 0,
               "read_error": null,
               "source_revision": 3,
               "source_facts": 5,
               "source_invalidations": 0,
               "source_snapshot_bytes": 1024,
               "source_snapshot_present": true,
               "source_read_error": null,
               "alerts": [
                 {"code": "stale_derivation", "severity": "warn", "target": "alpha", "label": "Stale", "message": "1 invalidated"}
               ]
             },
             {
               "keeper_id": "beta",
               "revision": 0,
               "updated_at": null,
               "facts": 0,
               "observed_facts": 0,
               "derived_facts": 0,
               "support_invalidations": 0,
               "snapshot_bytes": 0,
               "added": 0,
               "removed": 0,
               "snapshot_present": false,
               "age_bins": null,
               "facts_by_hour": [],
               "librarian_failures": 0,
               "vision_ingest_errors": 0,
               "read_error": null,
               "source_revision": 0,
               "source_facts": 0,
               "source_invalidations": 0,
               "source_snapshot_bytes": 0,
               "source_snapshot_present": false,
               "source_read_error": null,
               "alerts": []
             }
           ]
         }|}
         bins_24_str)
  in
  let fleet = expect_ok "memory health v19" (Wire_keeper_memory_health.decode_keeper_memory_health_fleet health_json) in
  Alcotest.(check int) "2 health rows" 2 (List.length fleet.keepers);
  let h0 = List.nth fleet.keepers 0 in
  let h1 = List.nth fleet.keepers 1 in
  Alcotest.(check int) "alpha facts" 276 h0.facts;
  Alcotest.(check int) "alpha source_facts" 5 h0.source_facts;
  Alcotest.(check int) "alpha facts_by_hour len" 2 (List.length h0.facts_by_hour);
  (match h0.age_bins with
  | Some arr ->
      Alcotest.(check int) "24 age bins" 24 (Array.length arr);
      Alcotest.(check int) "bin 23 value" 23 arr.(23)
  | None -> Alcotest.fail "expected Some age_bins");
  Alcotest.(check bool) "beta absent age_bins is None" true (Option.is_none h1.age_bins);
  ignore
    (expect_err "reject wrong health schema"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json {|{"schema":"keeper.memory_os.current_health.v18","generated_at":1.0,"keepers":[]}|}))
      : string);
  ignore
    (expect_err "reject missing v19 source_* fields on health row"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json
             (Printf.sprintf
                {|{"schema":"keeper.memory_os.current_health.v19","generated_at":1.0,"keepers":[{"keeper_id":"a","revision":1,"updated_at":1.0,"facts":1,"observed_facts":1,"derived_facts":0,"support_invalidations":0,"snapshot_bytes":10,"added":0,"removed":0,"snapshot_present":true,"age_bins":%s,"facts_by_hour":[],"librarian_failures":0,"vision_ingest_errors":0,"read_error":null,"alerts":[]}]}|}
                bins_24_str)))
      : string);
  ignore
    (expect_err "reject blank source_read_error on health row"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json
             (Printf.sprintf
                {|{"schema":"keeper.memory_os.current_health.v19","generated_at":1.0,"keepers":[{"keeper_id":"a","revision":1,"updated_at":1.0,"facts":1,"observed_facts":1,"derived_facts":0,"support_invalidations":0,"snapshot_bytes":10,"added":0,"removed":0,"snapshot_present":true,"age_bins":%s,"facts_by_hour":[],"librarian_failures":0,"vision_ingest_errors":0,"read_error":null,"source_revision":0,"source_facts":0,"source_invalidations":0,"source_snapshot_bytes":0,"source_snapshot_present":false,"source_read_error":"   ","alerts":[]}]}|}
                bins_24_str)))
      : string);
  ignore
    (expect_err "reject 23-element age_bins"
       (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
          (parse_json
             {|{"schema":"keeper.memory_os.current_health.v19","generated_at":1.0,"keepers":[{"keeper_id":"a","revision":1,"updated_at":1.0,"facts":1,"observed_facts":1,"derived_facts":0,"support_invalidations":0,"snapshot_bytes":10,"added":0,"removed":0,"snapshot_present":true,"age_bins":[0,0,0],"facts_by_hour":[],"librarian_failures":0,"vision_ingest_errors":0,"read_error":null,"source_revision":0,"source_facts":0,"source_invalidations":0,"source_snapshot_bytes":0,"source_snapshot_present":false,"source_read_error":null,"alerts":[]}]}|}))
      : string)

(* Every Keeper input is a [user] row; only [speaker_authority] says whether
   the operator wrote it. *)
let test_chat_history_speaker () =
  let rows =
    expect_ok "user rows by speaker"
      (Wire_fleet.decode_chat_history
         (parse_json
            {|[
              {"id":"u-1","role":"user","content":"a","ts":1.0,
               "speaker_authority":"owner","surface":{"kind":"dashboard"}},
              {"id":"u-2","role":"user","content":"b","ts":2.0,
               "speaker_id":"leader-1","speaker_name":"leader-1",
               "speaker_authority":"keeper","surface":{"kind":"broadcast"}},
              {"id":"u-3","role":"user","content":"c","ts":3.0,
               "speaker_id":"reviewer-2","speaker_authority":"keeper",
               "surface":{"kind":"agent"}},
              {"id":"u-4","role":"user","content":"d","ts":4.0,
               "speaker_id":"U1","speaker_name":"slack-author",
               "speaker_authority":"external",
               "surface":{"kind":"slack","channel_id":"C1"}},
              {"id":"u-5","role":"user","content":"e","ts":5.0,
               "speaker_id":"someone"},
              {"id":"u-6","role":"operator","content":"f","ts":6.0},
              {"id":"u-8","role":"user","content":"h","ts":8.0,
               "speaker_id":"codex-session","speaker_name":"codex-session",
               "speaker_authority":"agent_session","surface":{"kind":"agent"}}
            ]|}))
  in
  let role_of id =
    (List.find (fun (m : Wire_fleet.chat_message) -> String.equal m.id id) rows)
      .role
  in
  Alcotest.(check bool) "owner row is the operator's" true
    (role_of "u-1" = Wire_fleet.Role_user);
  Alcotest.(check bool) "keeper broadcast names the keeper and the route" true
    (role_of "u-2"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_keeper "leader-1";
          surface = Some Wire_fleet.Surface_broadcast;
        });
  Alcotest.(check bool) "keeper without a name is named by its id" true
    (role_of "u-3"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_keeper "reviewer-2";
          surface = Some Wire_fleet.Surface_agent;
        });
  Alcotest.(check bool) "connector author keeps its name and route" true
    (role_of "u-4"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "slack-author";
          surface =
            Some
              (Wire_fleet.Surface_slack
                 { server_name = None; channel_name = None });
        });
  Alcotest.(check bool) "row without an authority is unresolved, not the operator's"
    true
    (role_of "u-5"
    = Wire_fleet.Role_peer
        { peer = Wire_fleet.Peer_unresolved (Some "someone"); surface = None });
  Alcotest.(check bool) "operator role is the operator's" true
    (role_of "u-6" = Wire_fleet.Role_user);
  Alcotest.(check bool) "agent session keeps the name it gave, not the operator's"
    true
    (role_of "u-8"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_agent_session "codex-session";
          surface = Some Wire_fleet.Surface_agent;
        });
  ignore
    (expect_err "unknown speaker_authority rejected"
       (Wire_fleet.decode_chat_history
          (parse_json
             {|[{"id":"u-7","role":"user","content":"g","ts":7.0,
                 "speaker_authority":"admin"}]|}))
      : string);
  ignore
    (expect_err "unknown surface kind on a peer row rejected"
       (Wire_fleet.decode_chat_history
          (parse_json
             {|[{"id":"u-8","role":"user","content":"h","ts":8.0,
                 "speaker_id":"leader-1","speaker_authority":"keeper",
                 "surface":{"kind":"pigeon"}}]|}))
      : string)

let test_connector_location_wire_decoding () =
  let rows =
    expect_ok "decode connector surfaces with locations"
      (Wire_fleet.decode_chat_history
         (parse_json
            {|
              [
                {"id":"d-full","role":"user","content":"a","ts":1.0,
                 "speaker_id":"U1","speaker_name":"minsu","speaker_authority":"external",
                 "external_message_id":"301",
                 "surface":{"kind":"discord","guild_id":"100","channel_id":"200",
                            "server_name":"연구실","channel_name":"general"}},
                {"id":"d-no-origin","role":"user","content":"b","ts":2.0,
                 "speaker_id":"U1","speaker_name":"minsu","speaker_authority":"external",
                 "surface":{"kind":"discord","guild_id":"100","channel_id":"200",
                            "server_name":"연구실","channel_name":"general"}},
                {"id":"d-partial","role":"user","content":"c","ts":3.0,
                 "speaker_id":"U1","speaker_name":"minsu","speaker_authority":"external",
                 "surface":{"kind":"discord","channel_id":"200","server_name":null,"channel_name":"   "}},
                {"id":"s-full","role":"user","content":"d","ts":4.0,
                 "speaker_id":"U2","speaker_name":"alice","speaker_authority":"external",
                 "surface":{"kind":"slack","team_id":"T1","channel_id":"C1",
                            "server_name":"Acme","channel_name":"ops"}},
                {"id":"tg-group","role":"user","content":"e","ts":5.0,
                 "speaker_id":"U3","speaker_name":"bob","speaker_authority":"external",
                 "surface":{"kind":"gate","label":"telegram",
                            "address":{"chat_id":"-100999"},
                            "server_name":"운영팀 그룹"}},
                {"id":"gate-other","role":"user","content":"f","ts":6.0,
                 "speaker_id":"U4","speaker_name":"carol","speaker_authority":"external",
                 "surface":{"kind":"gate","label":"imessage","channel_name":"family"}}
              ]
            |}))
  in
  let role_of id =
    (List.find (fun (m : Wire_fleet.chat_message) -> String.equal m.id id) rows).role
  in
  Alcotest.(check bool) "discord keeps reply_origin AND location" true
    (role_of "d-full"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "minsu";
          surface =
            Some
              (Wire_fleet.Surface_discord
                 {
                   reply_origin =
                     Some
                       {
                         Wire_discord_reply.guild_id = Some "100";
                         channel_id = "200";
                         original_message_id = "301";
                       };
                   location =
                     {
                       Wire_fleet.server_name = Some "연구실";
                       channel_name = Some "general";
                     };
                 });
        });
  Alcotest.(check bool) "discord keeps location even when reply_origin is None" true
    (role_of "d-no-origin"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "minsu";
          surface =
            Some
              (Wire_fleet.Surface_discord
                 {
                   reply_origin = None;
                   location =
                     {
                       Wire_fleet.server_name = Some "연구실";
                       channel_name = Some "general";
                     };
                 });
        });
  Alcotest.(check bool) "discord null/blank location fields decode as None" true
    (role_of "d-partial"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "minsu";
          surface =
            Some
              (Wire_fleet.Surface_discord
                 {
                   reply_origin = None;
                   location = { server_name = None; channel_name = None };
                 });
        });
  Alcotest.(check bool) "slack decodes workspace server_name and channel_name" true
    (role_of "s-full"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "alice";
          surface =
            Some
              (Wire_fleet.Surface_slack
                 { server_name = Some "Acme"; channel_name = Some "ops" });
        });
  Alcotest.(check bool) "telegram gate decodes into closed Surface_telegram" true
    (role_of "tg-group"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "bob";
          surface =
            Some
              (Wire_fleet.Surface_telegram
                 { server_name = Some "운영팀 그룹"; channel_name = None });
        });
  Alcotest.(check bool) "other gate preserves label and location" true
    (role_of "gate-other"
    = Wire_fleet.Role_peer
        {
          peer = Wire_fleet.Peer_external "carol";
          surface =
            Some
              (Wire_fleet.Surface_gate
                 {
                   label = "imessage";
                   location = { server_name = None; channel_name = Some "family" };
                 });
        });
  (* Fail-closed on malformed location field types *)
  List.iter
    (fun (label, payload) ->
      ignore
        (expect_err label (Wire_fleet.decode_chat_history (parse_json payload))
          : string))
    [
      ( "discord server_name int rejected",
        {|[{"id":"bad-1","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"discord","channel_id":"200","server_name":123}}]|} );
      ( "discord channel_name object rejected",
        {|[{"id":"bad-2","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"discord","channel_id":"200","channel_name":{}}}]|} );
      ( "slack channel_name array rejected",
        {|[{"id":"bad-3","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"slack","channel_id":"C1","channel_name":["ops"]}}]|} );
      ( "telegram server_name bool rejected",
        {|[{"id":"bad-4","role":"user","content":"x","ts":1.0,
            "speaker_id":"U1","speaker_authority":"external",
            "surface":{"kind":"gate","label":"telegram","server_name":true}}]|} );
    ];
  (* Wire_observer keeper_chat_appended location decoding + fail-closed rejection *)
  (match
     Wire_observer.event_of_json
       (parse_json
          {|{"type":"keeper_chat_appended","name":"alpha","ts_unix":100.0,
             "connector":"discord","server_name":"연구실","channel_name":"general"}|})
   with
  | Ok
      (Wire_observer.Keeper_chat_appended
        {
          keeper = "alpha";
          connector = Some "discord";
          server_name = Some "연구실";
          channel_name = Some "general";
          _;
        }) -> ()
  | Ok _ | Error _ -> Alcotest.fail "expected keeper_chat_appended with connector location");
  ignore
    (expect_err "keeper_chat_appended rejects non-string server_name"
       (Wire_observer.event_of_json
          (parse_json
             {|{"type":"keeper_chat_appended","name":"alpha","ts_unix":100.0,
                "connector":"discord","server_name":42}|}))
      : string);
  ignore
    (expect_err "keeper_chat_appended rejects non-string channel_name"
       (Wire_observer.event_of_json
          (parse_json
             {|{"type":"keeper_chat_appended","name":"alpha","ts_unix":100.0,
                "connector":"discord","channel_name":[]}|}))
      : string)

(* A quota window that still has room plus a $0 credit window is a live
   subscription ($0 Sub). Credit alone, or a spent quota window, is exhausted. *)
let test_account_cost_state_credit_and_quota () =
  let window utilization =
    {
      Wire_runtime.limit_id = None;
      source = None;
      kind = Wire_runtime.Window_five_hour;
      role = Wire_runtime.Role_gates_model_calls;
      utilization;
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  let credit_zero =
    window
      (Wire_runtime.Util_credit_balance
         { currency = "USD"; total = Some 10.0; remaining = 0.0 })
  in
  let cost windows =
    Format_val.format_cost
      (Wire_runtime.classify_account_cost_state
         (Wire_runtime.Account_reported windows))
      ~lang:Say.Lang_en
  in
  Alcotest.(check string) "7 percent used quota + $0 credit" "$0 Sub"
    (cost [ window (Wire_runtime.Util_percent 7); credit_zero ]);
  Alcotest.(check string) "fraction 0.07 quota + $0 credit" "$0 Sub"
    (cost [ window (Wire_runtime.Util_fraction 0.07); credit_zero ]);
  Alcotest.(check string) "unlimited quota + $0 credit" "$0 Sub"
    (cost [ window Wire_runtime.Util_credit_unlimited; credit_zero ]);
  Alcotest.(check string) "$0 credit alone" "$0 Exhausted" (cost [ credit_zero ]);
  Alcotest.(check string) "100 percent used quota + $0 credit" "$0 Exhausted"
    (cost [ window (Wire_runtime.Util_percent 100); credit_zero ]);
  Alcotest.(check string) "fraction 1.0 quota + $0 credit" "$0 Exhausted"
    (cost [ window (Wire_runtime.Util_fraction 1.0); credit_zero ]);
  Alcotest.(check string) "NaN fraction quota + $0 credit" "$0 Exhausted"
    (cost [ window (Wire_runtime.Util_fraction Float.nan); credit_zero ]);
  (* Multi-currency balance: positive CNY beats $0 USD; USD preferred when both positive *)
  let credit_cny =
    window
      (Wire_runtime.Util_credit_balance
         { currency = "CNY"; total = None; remaining = 50.0 })
  in
  let credit_usd =
    window
      (Wire_runtime.Util_credit_balance
         { currency = "USD"; total = None; remaining = 10.0 })
  in
  Alcotest.(check string) "DeepSeek $0 USD + CNY 50 -> CNY 50.00" "CNY 50.00"
    (cost [ credit_zero; credit_cny ]);
  Alcotest.(check string) "DeepSeek CNY 50 + USD 10 -> $10.00" "$10.00"
    (cost [ credit_cny; credit_usd ]);
  (* Spent 5h plan window overridden by positive credit or active overage *)
  Alcotest.(check string) "100% 5h + positive USD credit -> credit balance"
    "$10.00" (cost [ window (Wire_runtime.Util_percent 100); credit_usd ]);
  Alcotest.(check string) "100% 5h + overage in_use -> Overage active"
    "Overage active"
    (cost
       [
         window (Wire_runtime.Util_percent 100);
         window (Wire_runtime.Util_credit_overage { in_use = true });
       ]);
  (* OpenRouter $0 credit + counts_other_use free_model_daily_requests stays $0 Exhausted *)
  let other_use_free =
    {
      Wire_runtime.limit_id = Some "free_model_daily_requests";
      source = None;
      kind = Wire_runtime.Window_provider_label "free_model_daily_requests";
      role = Wire_runtime.Role_counts_other_use;
      utilization = Wire_runtime.Util_fraction 0.1;
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  Alcotest.(check string) "$0 credit + counts_other_use -> $0 Exhausted"
    "$0 Exhausted" (cost [ credit_zero; other_use_free ]);
  (* Kimi 5h 100% + display-only booster credit stays Subscription_zero (saturated), NOT Credit_amount *)
  let kimi_booster =
    {
      Wire_runtime.limit_id = None;
      source = None;
      kind = Wire_runtime.Window_provider_label "booster credit balance";
      role = Wire_runtime.Role_display_only_credit;
      utilization =
        Wire_runtime.Util_credit_balance
          { currency = "CNY"; total = Some 100.0; remaining = 50.0 };
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  Alcotest.(check string) "Kimi 100% 5h + display-only booster -> $0 Sub (not CNY 50)"
    "$0 Sub" (cost [ window (Wire_runtime.Util_percent 100); kimi_booster ]);
  Alcotest.(check string) "Role_display_only_credit classification is label-independent"
    "$0 Sub"
    (cost
       [
         window (Wire_runtime.Util_percent 100);
         { kimi_booster with kind = Wire_runtime.Window_provider_label "renamed promo wallet" };
       ]);
  Alcotest.(check string) "Role_counts_other_use is not demoted by booster label text"
    "CNY 50.00"
    (cost
       [
         window (Wire_runtime.Util_percent 100);
         { kimi_booster with role = Wire_runtime.Role_counts_other_use };
       ]);
  (* Claude 5h 0%, 7d 100% + overage ready -> Overage ready *)
  let win_7d_spent =
    {
      Wire_runtime.limit_id = Some "7d";
      source = None;
      kind = Wire_runtime.Window_seven_day;
      role = Wire_runtime.Role_gates_model_calls;
      utilization = Wire_runtime.Util_percent 100;
      resets_at_unix = None;
      observed_at_unix = 0.0;
    }
  in
  Alcotest.(check string) "5h 0% + 7d 100% + overage ready -> Overage ready"
    "Overage ready"
    (cost
       [
         window (Wire_runtime.Util_percent 0);
         win_7d_spent;
         window (Wire_runtime.Util_credit_overage { in_use = false });
       ]);
  (* Ollama Cloud credit plan: included $12 + purchased $5 -> $17.00 *)
  let ollama_inc =
    window
      (Wire_runtime.Util_credit_balance
         { currency = "USD"; total = Some 20.0; remaining = 12.0 })
  in
  let ollama_pur =
    window
      (Wire_runtime.Util_credit_balance
         { currency = "USD"; total = None; remaining = 5.0 })
  in
  Alcotest.(check string) "Ollama included $12 + purchased $5 -> $17.00" "$17.00"
    (cost [ ollama_inc; ollama_pur ]);
  (* OpenRouter org $50 + tighter /key cap $2/$10 ($8 remaining) -> $8.00 *)
  let or_org =
    window
      (Wire_runtime.Util_credit_balance
         { currency = "USD"; total = Some 100.0; remaining = 50.0 })
  in
  let or_key_cap =
    window (Wire_runtime.Util_usd { used = 2.0; limit = Some 10.0 })
  in
  Alcotest.(check string) "OpenRouter org $50 + key cap $8 rem -> $8.00" "$8.00"
    (cost [ or_org; or_key_cap ]);
  Alcotest.(check string) "OpenRouter key cap $2/$10 alone -> $8.00" "$8.00"
    (cost [ or_key_cap ]);
  (* Elapsed reset windows stop claiming stale exhaustion once resets_at <= now_unix. *)
  let cost_at ~now_unix windows =
    Format_val.format_cost
      (Wire_runtime.classify_account_cost_state ~now_unix
         (Wire_runtime.Account_reported windows))
      ~lang:Say.Lang_en
  in
  let expired_usd_cap =
    {
      (window (Wire_runtime.Util_usd { used = 10.0; limit = Some 10.0 })) with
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
      (window (Wire_runtime.Util_percent 100)) with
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
         (Wire_runtime.Util_credit_balance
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
      (window (Wire_runtime.Util_percent 100)) with
      source = Some Wire_runtime.Antigravity_usage;
      observed_at_unix = 1000.0;
      resets_at_unix = Some 3000.0;
    }
  in
  let ag_open_elapsed =
    {
      (window (Wire_runtime.Util_percent 20)) with
      source = Some Wire_runtime.Antigravity_usage;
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
      (Wire_runtime.decode_provider_usage_windows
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
                  "standing": { "state": "VERIFIED", "cause": null, "until": null },
                  "accountFactNotedAt": null
                },
                {
                  "label": "provider:xai",
                  "scopeId": "xai",
                  "credentialSource": { "__typename": "RuntimeAccountCredentialFile", "path": "/srv/masc/keys/xai.key" },
                  "runtimeIds": [],
                  "credentialState": "MISSING",
                  "providers": [{ "providerId": "xai", "displayName": "xAI" }],
                  "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1700000000.0 },
                  "standing": null,
                  "accountFactNotedAt": null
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
                      "window": { "__typename": "UsageWindowKindLabel", "label": "extra_usage" },
                      "role": "COUNTS_OTHER_USE",
                      "source": "CLAUDE_CODE_RATE_LIMIT_EVENT",
                      "utilization": { "__typename": "UsageUtilizationCreditOverage", "inUse": true },
                      "resetsAt": null,
                      "observedAt": 1700000100.0
                    } ] },
                  "standing": { "state": "DEFERRED", "cause": "WINDOW", "until": { "at": 1700018000.0, "by": "PROVIDER" } },
                  "accountFactNotedAt": null
                }
              ] } }|}))
  in
  Alcotest.(check int) "decoded 3 accounts" 3 (List.length decoded.accounts);
  let a0 = List.nth decoded.accounts 0 in
  let a1 = List.nth decoded.accounts 1 in
  let a2 = List.nth decoded.accounts 2 in
  Alcotest.(check bool) "openai credential_state = configured" true
    (a0.credential_state = Some Wire_runtime.Credential_configured);
  Alcotest.(check bool) "xai credential_state = missing" true
    (a1.credential_state = Some Wire_runtime.Credential_missing);
  Alcotest.(check bool) "claude_code credential_state = client_managed" true
    (a2.credential_state = Some Wire_runtime.Credential_client_managed);
  Alcotest.(check string) "claude_code 100% + overage cost_state"
    "Overage active" (Format_val.format_cost a2.cost_state ~lang:Say.Lang_en);
  (* RFC operator-quota-under-accounts `4.2: each account names where its
     credential lives and which runtimes use it. *)
  Alcotest.(check bool) "openai names its environment variable" true
    (a0.credential_source = Wire_runtime.Source_env "OPENAI_API_KEY");
  Alcotest.(check bool) "xai names its key file" true
    (a1.credential_source = Wire_runtime.Source_file "/srv/masc/keys/xai.key");
  Alcotest.(check bool) "claude_code names its client home" true
    (a2.credential_source
     = Wire_runtime.Source_official_client_home
         { client = "claude_code"; home = "/home/op/.claude" });
  Alcotest.(check (list string)) "claude_code lists the runtimes that use it"
    [ "claude_code.sonnet"; "claude_code.opus" ] a2.runtime_ids;
  let account ~credential_source ~credential_state =
    Printf.sprintf
      {|{ "data": { "runtimeAccounts": [
          { "label": "account:1", "scopeId": "x", %s "runtimeIds": [], %s
            "providers": [],
            "usage": { "__typename": "RuntimeAccountUsageNotReported", "since": 1.0 },
            "standing": null, "accountFactNotedAt": null } ] } }|}
      credential_source credential_state
  in
  let env_source =
    {|"credentialSource": { "__typename": "RuntimeAccountCredentialEnv", "name": "K" },|}
  in
  let configured = {|"credentialState": "CONFIGURED",|} in
  let read ~credential_source ~credential_state =
    Wire_runtime.decode_provider_usage_windows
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
  let resolved_dec, _ =
    expect_ok "decode_runtime_resolved credential_state & is_local"
      (Wire_runtime.decode_runtime_resolved
         (runtime_resolved_answer ~config_path:(`String "config/runtime.toml")
            ~default_route:(`String "default")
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
    (r0.credential_state = Some Wire_runtime.Credential_configured);
  Alcotest.(check bool) "custom.model is_local = false" false r1.is_local;
  Alcotest.(check bool) "custom.model credential_state = not_required" true
    (r1.credential_state = Some Wire_runtime.Credential_not_required)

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
                    }
                  ],
                  "shared": true,
                  "shareVersion": 2
                }
              }
            }|}))
  in
  Alcotest.(check string) "detail content"
    "<!doctype html><h1>Weekly Full HTML</h1>" detail.content;
  Alcotest.(check int) "detail revisions" 1 (List.length detail.revisions);
  Alcotest.(check string) "detail revision body sha" "prevsha"
    (List.hd detail.revisions).sha256;
  Alcotest.(check (option (pair bool int))) "detail sharing includes its version"
    (Some (true, 2))
    (Option.map (fun (s : Wire_artifacts.artifact_sharing) -> (s.shared, s.version))
       detail.sharing);

  (* 2. Rich Browser Lane clients + inventoryIssues + per-tab read *)
  let bl =
    expect_ok "rich browser lane clients"
      (Wire_runtime.decode_browser_lane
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
       (Wire_runtime.encode_browser_tabs_request ~client_id:"ego-space-1"));
  let tabs_resp =
    expect_ok "browser tabs read response"
      (Wire_runtime.decode_browser_tabs_response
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
  Alcotest.(check int) "1 browser tab decoded" 1 (List.length tabs_resp.tabs);
  let t0_row = List.hd tabs_resp.tabs in
  Alcotest.(check bool) "tab dialog present" true t0_row.dialog_present;
  Alcotest.(check (option string)) "tab dialog kind" (Some "confirm") t0_row.dialog_kind;

  (* 3. Lane Addons decoder (live object phase:{kind,...}) + Wire_observer routing *)
  let addons =
    expect_ok "lane addons snapshot with live object phase"
      (Wire_runtime.decode_lane_addons
         (parse_json
            {|{
              "configuration": {
                "complete": true,
                "declarations": [
                  {
                    "id": "browser-ego",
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
                    "properties": { "action": { "enum": ["navigate", "read_tabs"] } }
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
    (inst0.phase = Wire_runtime.Addon_observing);
  Alcotest.(check bool) "inst1 phase = Addon_failed" true
    (inst1.phase = Wire_runtime.Addon_failed);
  Alcotest.(check int) "2 action_schema actions" 2 (List.length inst0.action_names);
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

(* A page the TUI cannot read in full is refused, never read around: a new
   event type could carry text the rebuilt reply would silently miss. *)
let test_wire_chat_journal_refusals () =
  let page ?(schema = "masc.keeper_chat_events.v2") ?(operation_id = "op-1")
      ?(has_more = false) ?(next_since_seq = `Null) events =
    `Assoc
      [
        ("schema", `String schema);
        ("operation_id", `String operation_id);
        ( "events",
          `List
            (List.map
               (fun event ->
                 `Assoc
                   [
                     ("v", `Int 2); ("seq", `Int 0); ("ts", `Float 1.0);
                     ("event", event);
                   ])
               events) );
        ("has_more", `Bool has_more);
        ("next_since_seq", next_since_seq);
        ("next_since_offset", `Int 0);
      ]
  in
  let decode json = Wire_chat_journal.decode_page ~operation_id:"op-1" json in
  let text_delta fields =
    `Assoc (("type", `String "text_delta") :: ("delta", `String "x") :: fields)
  in
  let owner = `Assoc [ ("content_generation", `Int 1); ("stream_scope", `Int 0) ] in
  ignore (expect_ok "a plain page" (decode (page [ text_delta [] ])));
  ignore
    (expect_err "another schema"
       (decode (page ~schema:"masc.keeper_chat_events.v1" [])));
  ignore (expect_err "another operation" (decode (page ~operation_id:"op-2" [])));
  ignore
    (expect_err "an event type the server does not journal"
       (decode (page [ `Assoc [ ("type", `String "brand_new_event") ] ])));
  ignore
    (expect_err "an owner sent both ways"
       (decode
          (page [ text_delta [ ("response", owner); ("stream_scope", `Int 0) ] ])));
  ignore
    (expect_err "a response with a third index"
       (decode
          (page
             [
               text_delta
                 [
                   ( "response",
                     `Assoc
                       [
                         ("content_generation", `Int 1);
                         ("stream_scope", `Int 0);
                         ("index", `Int 0);
                       ] );
                 ];
             ])));
  ignore
    (expect_err "more pages without a seq" (decode (page ~has_more:true [])));
  (* Only the older format wrote a bare scope, on model text: it is not
     server text. *)
  ignore
    (expect_err "a bare scope"
       (decode (page [ text_delta [ ("stream_scope", `Int 3) ] ])));
  match
    decode (page ~has_more:true ~next_since_seq:(`Int 4) [ text_delta [] ])
  with
  | Ok
      {
        events =
          [ Wire_chat_journal.Text_delta { owner = Wire_chat_journal.Server_text; _ } ];
        next = Some { last_seq = 4; next_offset = 0 };
      } ->
      ()
  | Ok _ -> Alcotest.fail "server text and the cursor pair were misread"
  | Error detail -> Alcotest.failf "a server text page was refused: %s" detail

(* A Discord row lists channel and server rows with the stance each one
   carries. *)
let test_connector_server_rows_decode () =
  let discord ~bindings =
    parse_json
      (Printf.sprintf
         {|{"data":{"gateConnectors":[{"connectorId":"discord",
            "displayName":"Discord","connection":"CONNECTED","error":null,
            "bindings":%s,"gateway":null}]}}|}
         bindings)
  in
  let read targets =
    Printf.sprintf
      {|{"__typename":"GateConnectorBindingsRead","targets":%s}|} targets
  in
  let decode_bindings json =
    match Wire_runtime.decode_connectors json with
    | Ok [ row ] -> Ok row.configured_bindings
    | Ok _ -> Error "expected one connector"
    | Error message -> Error message
  in
  (match
     decode_bindings
       (discord
          ~bindings:
            (read
               {|[{"kind":"CHANNEL","id":"C1","keeperName":"alpha",
                   "stance":{"trigger":null,"unmentioned":"WAKE"}},
                  {"kind":"SERVER","id":"S1","keeperName":"beta",
                   "stance":{"trigger":"all","unmentioned":"IGNORE"}},
                  {"kind":"CHANNEL","id":"C2","keeperName":"gamma",
                   "stance":{"trigger":null,"unmentioned":"PASSIVE"}}]|}))
   with
   | Ok
       (Some
         (Wire_runtime.Bindings_read
          [
            {
              target = Wire_runtime.Channel_target "C1";
              keeper_name = "alpha";
              stance =
                Some { trigger = None; unmentioned = Wire_runtime.Unmentioned_wake };
            };
            {
              target = Wire_runtime.Server_target "S1";
              keeper_name = "beta";
              stance =
                Some
                  {
                    trigger = Some "all";
                    unmentioned = Wire_runtime.Unmentioned_ignore;
                  };
            };
            {
              target = Wire_runtime.Channel_target "C2";
              keeper_name = "gamma";
              stance =
                Some
                  { trigger = None; unmentioned = Wire_runtime.Unmentioned_passive };
            };
          ])) ->
       ()
   | Ok _ -> Alcotest.fail "the rows must give channel and server targets"
   | Error message -> Alcotest.fail message);
  (match
     decode_bindings
       (discord
          ~bindings:
            (read
               {|[{"kind":"GUILD","id":"S1","keeperName":"beta",
                   "stance":{"trigger":null,"unmentioned":"WAKE"}}]|}))
   with
   | Ok _ -> Alcotest.fail "an unknown target kind must not decode"
   | Error _ -> ());
  (match
     decode_bindings
       (discord
          ~bindings:
            (read
               {|[{"kind":"SERVER","id":"S1","keeperName":"beta",
                   "stance":{"trigger":null,"unmentioned":"SHOUT"}}]|}))
   with
   | Ok _ -> Alcotest.fail "an unknown unmentioned stance must not decode"
   | Error _ -> ());
  (match
     decode_bindings
       (discord
          ~bindings:
            {|{"__typename":"GateConnectorBindingsUnreadable",
               "reason":"store broken"}|})
   with
   | Ok (Some (Wire_runtime.Bindings_unreadable reason)) ->
       Alcotest.(check string) "an unreadable store keeps its reason"
         "store broken" reason
   | Ok (Some (Wire_runtime.Bindings_read _) | None) ->
       Alcotest.fail "an unreadable store must not read as no bindings"
   | Error message -> Alcotest.fail message);
  (* A connector that keeps no binding rows (Slack) answers null, which is
     not an empty list of rows. *)
  (match decode_bindings (discord ~bindings:"null") with
   | Ok None -> ()
   | Ok (Some (Wire_runtime.Bindings_read _ | Wire_runtime.Bindings_unreadable _)) ->
       Alcotest.fail "null bindings must read as a connector without rows"
   | Error message -> Alcotest.fail message);
  let slack_gateway config_state =
    parse_json
      (Printf.sprintf
         {|{"data":{"gateConnectors":[{"connectorId":"slack",
            "displayName":"Slack","connection":"OFFLINE","error":null,
            "bindings":null,
            "gateway":{"state":"DISCONNECTED","botTokenPresent":null,
              "configState":%s,
              "triggerPolicy":"mention_or_thread","lastReadyAt":null,
              "directory":null}}]}}|}
         config_state)
  in
  let decode_config_state json =
    match Wire_runtime.decode_connectors json with
    | Ok [ { Wire_runtime.gateway = Some gw; _ } ] -> Ok gw.Wire_runtime.config_state
    | Ok [ { Wire_runtime.gateway = None; _ } ]
    | Ok []
    | Ok (_ :: _ :: _) ->
        Error "expected one connector with gateway"
    | Error message -> Error message
  in
  (match decode_config_state (slack_gateway {|{"state":"ENABLED","reason":null}|}) with
   | Ok Wire_runtime.Config_enabled -> ()
   | Ok (Wire_runtime.Config_disabled | Wire_runtime.Config_invalid _) ->
       Alcotest.fail "expected Config_enabled"
   | Error message -> Alcotest.fail message);
  (match decode_config_state (slack_gateway {|{"state":"DISABLED","reason":null}|}) with
   | Ok Wire_runtime.Config_disabled -> ()
   | Ok (Wire_runtime.Config_enabled | Wire_runtime.Config_invalid _) ->
       Alcotest.fail "expected Config_disabled"
   | Error message -> Alcotest.fail message);
  (match
     decode_config_state
       (slack_gateway {|{"state":"INVALID","reason":"slack.enabled must be a boolean"}|})
   with
   | Ok (Wire_runtime.Config_invalid "slack.enabled must be a boolean") -> ()
   | Ok (Wire_runtime.Config_enabled | Wire_runtime.Config_disabled | Wire_runtime.Config_invalid _) ->
       Alcotest.fail "expected Config_invalid with reason"
   | Error message -> Alcotest.fail message);
  (* A gateway always carries its config state; an answer without one, or an
     INVALID one without a reason, is refused. *)
  List.iter
    (fun config_state ->
      match decode_config_state (slack_gateway config_state) with
      | Error (_ : string) -> ()
      | Ok (Wire_runtime.Config_enabled | Wire_runtime.Config_disabled | Wire_runtime.Config_invalid _) ->
          Alcotest.failf "configState %s must be rejected" config_state)
    [ {|{"state":"INVALID","reason":null}|}; "null" ]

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
            overview =
              {
                evaluator_status = HEALTHY;
                fallback_ratio = Some 0.05;
                last_signal_at = Some 1795253900.0;
              };
            calibration =
              {
                total_verdicts = 20;
                approve_count = 16;
                reject_count = 4;
                labeled_count = 10;
                false_positive_count = 1;
                false_negative_count = 0;
                agreement_rate = Some 0.90;
                fallback_count = 1;
                distinct_runtime_count = 2;
                verdicts_with_generator_runtime = 18;
                distinct_runtime_rate = Some 0.85;
                recent_fallback_reasons = [ "timeout" ];
                unreadable_record_count = 0;
              };
            recent_verdicts =
              [
                {
                  timestamp = 1795253900.0;
                  task_id = "task-1";
                  task_title = "Ship Wave 3";
                  agent_name = "alpha";
                  gate = STRUCTURED_TOOL;
                  decision = APPROVE;
                  reason = "";
                  evaluator_runtime = "opus";
                  fallback_reason = None;
                  notes_hash = valid_hash;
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
  Alcotest.(check string) "harness evaluator_status" "healthy" hh.evaluator_status;
  Alcotest.(check string) "harness gate" "structured_tool"
    (List.hd hh.recent_verdicts).gate;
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
  let act_events, next_seq =
    expect_ok "decode_activity_events_page"
      (Wire_infra.decode_activity_events_page
         (parse_json {|{ "events": [{ "seq": 10, "ts_ms": 1795254000000, "ts_iso": "2026-11-23T08:00:00Z", "kind": "keeper.turn_completed", "actor": { "id": "alpha", "kind": "keeper" }, "subject": { "id": "task-1" }, "tags": ["turn"], "payload": { "ok": true } }], "next_after_seq": 10 }|}))
  in
  Alcotest.(check int) "1 activity event" 1 (List.length act_events);
  Alcotest.(check int) "next_after_seq" 10 next_seq;
  let rtrace =
    expect_ok "decode_runtime_trace"
      (Wire_infra.decode_runtime_trace
         (parse_json {|{ "keeper": "alpha", "trace_id": "tr-9", "turn_id": 42, "health": "healthy", "manifest_returned_rows": 5, "receipt_returned_rows": 2 }|}))
  in
  Alcotest.(check string) "runtime trace id" "tr-9" rtrace.trace_id;
  let kslog =
    expect_ok "decode_keeper_sandbox_logs"
      (Wire_keeper_metrics.decode_keeper_sandbox_logs
         (parse_json {|{ "keeper": "alpha", "backend": "microvm", "state": "ok", "tail": 200, "instances": [{ "instance_id": "vm-1", "instance_name": "alpha-vm", "running": true, "stdout": "ready\n", "stderr": "" }] }|}))
  in
  Alcotest.(check int) "1 sandbox log instance" 1 (List.length kslog.instances);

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
         (parse_json {|[{ "path": "lib", "label": "lib", "depth": 0, "parent": "", "hasChildren": true, "diff": "M" }, { "path": "lib/main.ml", "label": "main.ml", "depth": 1, "parent": "lib", "hasChildren": false }]|}))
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
   | Wire_infra.Lsp_locations _ | Wire_infra.Lsp_hover_text _ | Wire_infra.Lsp_symbols _ ->
       Alcotest.fail "decode_lsp_answer: expected two places");
  (match
     expect_ok "decode_lsp_answer (hover)"
       (Wire_infra.decode_lsp_answer
          (parse_json {|{ "ok": true, "data": { "question": "hover", "text": "val run : unit -> string" } }|}))
   with
   | Wire_infra.Lsp_hover_text (Some text) ->
       Alcotest.(check string) "lsp hover text" "val run : unit -> string" text
   | Wire_infra.Lsp_hover_text None | Wire_infra.Lsp_locations _ | Wire_infra.Lsp_symbols _ ->
       Alcotest.fail "decode_lsp_answer: expected hover text");
  (match
     expect_ok "decode_lsp_answer (hover with nothing to say)"
       (Wire_infra.decode_lsp_answer
          (parse_json {|{ "ok": true, "data": { "question": "hover", "text": null } }|}))
   with
   | Wire_infra.Lsp_hover_text None -> ()
   | Wire_infra.Lsp_hover_text (Some _) | Wire_infra.Lsp_locations _ | Wire_infra.Lsp_symbols _ ->
       Alcotest.fail "decode_lsp_answer: a null hover is None");
  (* An outline: symbols with their kind, a name place to jump to, the last
     line of the whole symbol, and children when the server nests them. *)
  let symbols json =
    match expect_ok "decode_lsp_answer (symbols)" (Wire_infra.decode_lsp_answer (parse_json json)) with
    | Wire_infra.Lsp_symbols symbols -> symbols
    | Wire_infra.Lsp_locations _ | Wire_infra.Lsp_hover_text _ ->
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
  let g_bl =
    expect_ok "decode_git_blame (live bare array)"
      (Wire_infra.decode_git_blame
         (parse_json {|[{ "file_path": "lib/main.ml", "line_start": 1, "line_end": 10, "keeper_id": "alpha", "timestamp_ms": 1795254000000, "kind": "edit" }]|}))
  in
  Alcotest.(check int) "1 git blame span" 1 (List.length g_bl);
  let g_log =
    expect_ok "decode_git_log"
      (Wire_infra.decode_git_log
         (parse_json {|{ "commits": [{ "hash": "abcdef123456", "timestamp_ms": 1795254000000, "author": "builder", "subject": "add code view" }] }|}))
  in
  Alcotest.(check int) "1 git log commit" 1 (List.length g_log);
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

  (* Surface 4: Memory Health, Ledger, Context, Facts Tree, Journal *)
  let mhf =
    expect_ok "decode_keeper_memory_health_fleet"
      (Wire_keeper_memory_health.decode_keeper_memory_health_fleet
         (parse_json {|{ "schema": "keeper.memory_os.current_health.v19", "generated_at": 1795254000.0, "keepers": [{ "keeper_id": "alpha", "revision": 5, "updated_at": 1795254000.0, "facts": 30, "observed_facts": 20, "derived_facts": 10, "support_invalidations": 1, "snapshot_bytes": 4096, "added": 2, "removed": 0, "snapshot_present": true, "age_bins": null, "facts_by_hour": [], "librarian_failures": 0, "vision_ingest_errors": 0, "read_error": null, "source_revision": 1, "source_facts": 3, "source_invalidations": 0, "source_snapshot_bytes": 512, "source_snapshot_present": true, "source_read_error": null, "alerts": [{ "severity": "warn", "code": "stale_digest", "target": "alpha", "label": "Stale", "message": "digest lag" }] }] }|}))
  in
  let total_facts, _, total_alerts, warn_alerts, _ =
    Wire_keeper_memory_health.memory_health_fleet_totals mhf
  in
  Alcotest.(check int) "fleet memory total_facts" 30 total_facts;
  Alcotest.(check int) "fleet memory total_alerts" 1 total_alerts;
  Alcotest.(check int) "fleet memory warn_alerts" 1 warn_alerts;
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
  let kmj =
    expect_ok "decode_keeper_memory_journal (live List change fields)"
      (Wire_keeper_memory_journal.decode_keeper_memory_journal
         (parse_json {|{ "keeper": "alpha", "returned": 1, "undecodable_lines": 0, "entries": [{ "structural_id": "j-1", "ok": true, "outcome": "committed", "recorded_at": 1795253900.0, "revision": 5, "source": { "kind": "explicit_write", "trace_id": "tr-1" }, "change": { "added": [{ "memory_id": "m-1", "claim": "c1" }, { "memory_id": "m-2", "claim": "c2" }], "removed": [], "retained": 10, "invalidated": [{ "fact": { "memory_id": "m-0" }, "missing_premise_ids": ["p-1"] }] } }], "activity": { "events": [{ "identity": "ev-1", "recorded_at": 1795253900.0, "revision": 5, "kind": "fact_added", "before": [], "after": [{ "claim": "use result types" }] }], "notes": ["clean run"] } }|}))
  in
  Alcotest.(check int) "1 journal entry" 1 (List.length kmj.entries);
  Alcotest.(check int) "journal change.added list length = 2" 2
    (List.hd kmj.entries).added;
  Alcotest.(check int) "journal change.invalidated list length = 1" 1
    (List.hd kmj.entries).invalidated;
  Alcotest.(check int) "1 journal activity event" 1
    (List.length kmj.activity_events);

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
  let oa_accounts =
    expect_ok "decode_oauth_attached_tools (accounts)"
      (Wire_keeper_oauth.decode_oauth_attached_tools
         (parse_json {|{ "keeper": "alpha", "providers": [{ "provider": "google", "provider_label": "Google", "attached": true, "app_state": { "kind": "on_file" }, "accounts": [{ "account": "default", "tool_count": 2, "discovered_at": 1.0 }, { "account": "work", "problem": "unreadable" }] }] }|}))
  in
  let accounts_of json =
    List.concat_map
      (fun (p : Wire_keeper_oauth.oauth_attached_provider) ->
        match p.accounts with
        | Wire_keeper_oauth.Accounts_unlisted problem -> [ "unlisted:" ^ problem ]
        | Wire_keeper_oauth.Accounts_listed accounts ->
            List.map
              (function
                | Wire_keeper_oauth.Account_held { account; tool_count } ->
                    Printf.sprintf "%s:%d" account tool_count
                | Wire_keeper_oauth.Account_unreadable { account; problem } ->
                    account ^ ":" ^ problem)
              accounts)
      json.Wire_keeper_oauth.providers
  in
  Alcotest.(check (list string)) "each account is read with its state"
    [ "default:2"; "work:unreadable" ] (accounts_of oa_accounts);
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
  let ghi =
    expect_ok "decode_github_identity (live host_process_credential_only)"
      (Wire_keeper_oauth.decode_github_identity
         (parse_json {|{ "keeper": "alpha", "hostname": "github.com", "config_dir": "/tmp/gh", "projected_token_env_names": ["GH_TOKEN"], "stored": { "authenticated": true, "login": "bot-alpha", "scopes": ["repo"] }, "effective": { "authenticated": true, "login": "bot-alpha", "scopes": ["repo"] }, "effective_probe_scope": "host_process_credential_only", "checked_at_unix": 1795254000.0 }|}))
  in
  Alcotest.(check (option string)) "github login" (Some "bot-alpha") ghi.effective.login;
  let acat =
    expect_ok "decode_addon_package_catalog (live lane.toml)"
      (Wire_runtime.decode_addon_package_catalog
         (* Installed packages only: no folder rows, no parent, every package carries its id (#56655). *)
         (parse_json {|{ "root": "/ws/.masc/packages", "entries": [{ "kind": "package", "manifest_path": "/ws/.masc/packages/browser/lane.toml", "id": "browser", "title": "Browser Lane", "revision": "1.2.0", "description": "Web automation", "ui_category": "browser" }, { "kind": "issue", "path": "/ws/.masc/packages/broken/lane.toml", "message": "unknown key nope" }] }|}))
  in
  Alcotest.(check int) "2 catalog entries" 2 (List.length acat.entries);
  let aprev =
    expect_ok "decode_addon_package_preview (live observe/derive/act)"
      (Wire_runtime.decode_addon_package_preview
         (parse_json {|{ "manifest_path": "addons/browser/lane.toml", "package": { "id": "browser", "revision": "1.2.0", "title": "Browser Lane", "ui_category": "browser", "exported_tools": ["browser_open"], "contributions": ["observe", "derive", "act"] }, "execution": { "kind": "host_process" } }|}))
  in
  Alcotest.(check string) "addon preview id" "browser" aprev.id;
  let cnames =
    expect_ok "decode_connector_names_page"
      (Wire_runtime.decode_connector_names_page ~scope:Wire_runtime.Channel_names
         (parse_json {|{ "data": { "gateConnectorNames": { "connectorId": "slack-eng", "total": 2, "hasMore": false, "mappings": [{ "id": "C01ENG", "name": "engineering" }, { "id": "C02OPS", "name": "ops" }] } } }|}))
  in
  Alcotest.(check int) "2 connector channel names" 2 (List.length cnames.mappings);
  Alcotest.(check bool) "the page carries the scope the query asked for" true
    (cnames.kind = Wire_runtime.Channel_names);
  (match
     Wire_runtime.decode_connector_names_page ~scope:Wire_runtime.Server_names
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

let test_ui_bus_concurrent_no_lost_wakeup () =
  (* P0-1 regression: cross-domain publish_stream/publish_snapshot + drain_up_to
     must NEVER leave wake_pending = true with an empty bus. *)
  let bell = Atomic.make false in
  let wake_count = Atomic.make 0 in
  let bus =
    Ui_bus.create ~stream_capacity:64 ~key_equal:String.equal
      ~key_hash:Hashtbl.hash
      ~on_wake:(fun () ->
        Atomic.set bell true;
        Atomic.incr wake_count)
      ()
  in
  (* 1. Deterministic partial-drain re-arming & empty-drain wake_pending reset *)
  Ui_bus.publish_stream bus 1;
  Ui_bus.publish_stream bus 2;
  Alcotest.(check bool) "initial publish rings bell" true (Atomic.get bell);
  Atomic.set bell false;
  let first = Ui_bus.drain_up_to ~max_items:1 bus in
  Alcotest.(check int) "partial drain takes 1 item" 1 (List.length first);
  Alcotest.(check bool) "partial drain with more items re-rings bell" true
    (Atomic.get bell);
  Atomic.set bell false;
  let second = Ui_bus.drain_up_to ~max_items:4 bus in
  Alcotest.(check int) "second drain takes remaining 1 item" 1
    (List.length second);
  Alcotest.(check bool) "bus empty after full drain" true (Ui_bus.is_empty bus);
  Alcotest.(check bool) "full drain does not spuriously ring bell" false
    (Atomic.get bell);
  Ui_bus.publish_snapshot bus ~key:"k" 42;
  Alcotest.(check bool) "next publish after full drain rings bell" true
    (Atomic.get bell);
  ignore (Ui_bus.drain bus : (string, int, int) Ui_bus.item list);
  Atomic.set bell false;

  (* 2. Cross-domain stress interleaving publish_* (Domain 2) vs drain_up_to
     (Domain 1), simulating app.ml's Wake_bell.drain_mask + drain_bus loop. *)
  let producer_done = Atomic.make false in
  let producer =
    Domain.spawn (fun () ->
        for i = 1 to 4000 do
          if i mod 3 = 0 then Ui_bus.publish_snapshot bus ~key:"snap" i
          else Ui_bus.publish_stream bus i;
          if i mod 17 = 0 then Domain.cpu_relax ()
        done;
        Atomic.set producer_done true)
  in
  let drained_total = ref 0 in
  let rec consume () =
    Atomic.set bell false;
    let batch = Ui_bus.drain_up_to ~max_items:8 bus in
    drained_total := !drained_total + List.length batch;
    if Atomic.get producer_done && Ui_bus.is_empty bus then begin
      (* One final drain_up_to guarantees wake_pending = false under t.mu. *)
      let tail = Ui_bus.drain_up_to ~max_items:32 bus in
      drained_total := !drained_total + List.length tail
    end
    else begin
      if batch = [] then Domain.cpu_relax ();
      consume ()
    end
  in
  consume ();
  Domain.join producer;
  Alcotest.(check bool) "drained items across domains" true (!drained_total > 0);
  Alcotest.(check bool) "bus is empty at quiescence" true (Ui_bus.is_empty bus);
  (* Critical P0-1 assertion: if wake_pending were stuck true while bus is empty,
     this fresh publish would NOT fire on_wake! *)
  Atomic.set bell false;
  Ui_bus.publish_stream bus 999_999;
  Alcotest.(check bool) "fresh stream publish after concurrent drain wakes UI"
    true (Atomic.get bell);
  ignore (Ui_bus.drain_up_to ~max_items:32 bus : (string, int, int) Ui_bus.item list);
  Atomic.set bell false;
  Ui_bus.publish_snapshot bus ~key:"after" 1;
  Alcotest.(check bool) "fresh snapshot publish after concurrent drain wakes UI"
    true (Atomic.get bell);
  ignore (Ui_bus.drain bus : (string, int, int) Ui_bus.item list)

let test_revalidated_get () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 8.0 @@ fun () ->
  try Eio.Switch.run @@ fun sw ->
    let listener = Eio.Net.listen ~sw ~backlog:4 env#net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
    let port = match Eio.Net.listening_addr listener with
      | `Tcp (_, port) -> port | `Unix _ -> Alcotest.fail "expected loopback" in
    let old = {|W/"first"|} and fresh = {|W/"second"|} in
    let serve ?(before_reply = fun () -> ()) (expected, status, tag, cache_control, body) = Eio.Switch.run @@ fun conn ->
      let rec accept_request () =
        let flow, _ = Eio.Net.accept ~sw:conn listener in
        let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
        match Eio.Buf_read.line reader with
        | _request_line -> flow, reader
        | exception End_of_file ->
          (* The HTTP pool may probe TCP reachability before its first GET. *)
          Eio.Flow.close flow;
          accept_request () in
      let flow, reader = accept_request () in
      let rec conditional found =
        match String.trim (Eio.Buf_read.line reader) with
        | "" -> found
        | line ->
          match String.split_on_char ':' line with
          | [name; value] when String.lowercase_ascii name = "if-none-match" ->
            conditional (Some (String.trim value))
          | _ -> conditional found in
      Alcotest.(check (option string)) "sent validator" expected (conditional None);
      before_reply ();
      Eio.Flow.copy_string (Printf.sprintf
        "HTTP/1.1 %s\r\nETag: %s\r\nCache-Control: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
        status tag cache_control (String.length body) body) flow in
    let modified = "200 OK" and unchanged = "304 Not Modified" in
    let no_store = "private, no-store" and unavailable = "503 Service Unavailable" in
    let late, mark_late = Eio.Promise.create () and release, resume = Eio.Promise.create () in
    let retrying, mark_retrying = Eio.Promise.create () and filled, resume_retry = Eio.Promise.create () in
    let slow, mark_slow = Eio.Promise.create () in
    let timed_retry, mark_timed_retry = Eio.Promise.create () in
    let timeout = 0.6 in
    Eio.Fiber.fork ~sw (fun () ->
      List.iter serve [ None, modified, old, "no-cache", "first";
        Some old, unchanged, old, "no-cache", "";
        Some old, unchanged, fresh, "no-cache", "";
        None, modified, fresh, "no-cache", "second";
        Some fresh, "401 Unauthorized", fresh, "no-cache", "{}";
        Some fresh, modified, fresh, no_store, "private";
        None, modified, "*", "no-cache", "unvalidated";
        None, modified, old, "no-cache", "old";
        Some old, unchanged, old, no_store, "";
        None, unavailable, old, "no-cache", "{}";
        None, modified, old, "no-cache", "recovered" ];
      Eio.Fiber.fork ~sw (fun () -> serve (Some old, unchanged, old, no_store, "")
        ~before_reply:(fun () -> Eio.Promise.resolve mark_late (); Eio.Promise.await release));
      Eio.Promise.await late;
      List.iter serve [ Some old, modified, fresh, "no-cache", "replacement";
        None, unavailable, old, "no-cache", "{}";
        Some fresh, unchanged, fresh, "no-cache", "";
        Some fresh, unchanged, old, "no-cache", "" ];
      Eio.Fiber.fork ~sw (fun () -> serve (None, modified, fresh, "no-cache", "late body")
        ~before_reply:(fun () -> Eio.Promise.resolve mark_retrying (); Eio.Promise.await filled));
      Eio.Promise.await retrying;
      List.iter serve [ None, modified, old, "no-cache", "concurrent";
        Some old, modified, old, no_store, "uncacheable";
        None, modified, fresh, "no-cache", "latest" ];
      Eio.Fiber.fork ~sw (fun () -> serve (None, modified, old, "no-cache", "")
        ~before_reply:(fun () -> Eio.Promise.resolve mark_slow (); Eio.Fiber.await_cancel ()));
      Eio.Promise.await slow;
      let delay () = Eio.Time.sleep env#clock (timeout *. 0.65) in
      serve ~before_reply:delay (Some fresh, unchanged, old, "no-cache", "");
      serve ~before_reply:(fun () -> Eio.Promise.resolve mark_timed_retry (); delay ())
        (None, modified, old, "no-cache", "late"));
    let io = Io_domain.start ~sw ~env in
    let ep = Http_client.make_endpoint ~host:"127.0.0.1" ~port () in
    let slot = Http_client.revalidation_slot () in
    let get ?(slot = slot) ?(timeout_sec = 3.) () =
      Http_client.get_revalidated ~io ~clock:env#clock ~timeout_sec ~slot ep ~path:"/tasks" in
    let stored expected = function
      | Ok (Http_client.Body (body, remember)) ->
        Alcotest.(check string) "fresh body" expected body;
        remember (Some body)
      | _ -> Alcotest.fail "expected a fresh response" in
    let unchanged_body expected = function
      | Ok (Http_client.Unchanged body) -> Alcotest.(check string) "validated body" expected body
      | _ -> Alcotest.fail "expected the validated value" in
    let http_error status = function
      | Error (Http_client.Http_error error) -> Alcotest.(check int) "HTTP error" status error.status
      | _ -> Alcotest.fail "expected an HTTP error" in
    stored "first" (get ());
    unchanged_body "first" (get ());
    stored "second" (get ());
    http_error 401 (get ());
    stored "private" (get ());
    stored "unvalidated" (get ());
    stored "old" (get ());
    http_error 503 (get ());
    stored "recovered" (get ());
    (* The pending 304 belongs to the pre-replacement value. *)
    let earlier = Eio.Fiber.fork_promise ~sw (fun () -> get ()) in
    Eio.Promise.await late;
    stored "replacement" (get ());
    Eio.Promise.resolve resume ();
    http_error 503 (Eio.Promise.await_exn earlier);
    unchanged_body "replacement" (get ());
    (* While the unconditional request is out, a separate read fills and
       empties the slot. The late body is for its caller alone. *)
    let earlier_body = Eio.Fiber.fork_promise ~sw (fun () -> get ()) in
    Eio.Promise.await retrying;
    stored "concurrent" (get ());
    stored "uncacheable" (get ());
    Eio.Promise.resolve resume_retry ();
    stored "late body" (Eio.Promise.await_exn earlier_body);
    stored "latest" (get ());
    let response_timeout = function
      | Error (Http_client.Transport (Timeout_detail
          { phase = Timeout_response; after_sec = Some seconds; path = Some "/tasks" })) -> seconds
      | _ -> Alcotest.fail "expected a response timeout for the Tasks path" in
    let first_timeout = 0.15 in
    Alcotest.(check (float 0.000001)) "first GET keeps its timeout diagnostic" first_timeout
      (response_timeout (get ~slot:(Http_client.revalidation_slot ()) ~timeout_sec:first_timeout ()));
    ignore (response_timeout (get ~timeout_sec:timeout ()) : float);
    Alcotest.(check bool) "the fallback GET exhausted the shared timeout" true
      (Eio.Promise.is_resolved timed_retry);
    Eio.Switch.fail sw Exit
  with Exit -> ()

let gzip_compress_fixture data =
  let length = String.length data in
  let input = De.bigstring_create De.io_buffer_size in
  let output = De.bigstring_create De.io_buffer_size in
  let window = De.Lz77.make_window ~bits:15 in
  let queue = De.Queue.create 0x1000 in
  let encoded = Buffer.create (max 64 (length / 4)) in
  let consumed = ref 0 in
  let refill buffer =
    let take = min (Bigstringaf.length buffer) (length - !consumed) in
    Bigstringaf.blit_from_string data ~src_off:!consumed buffer ~dst_off:0 ~len:take;
    consumed := !consumed + take;
    take
  in
  let flush buffer written =
    Buffer.add_string encoded (Bigstringaf.substring buffer ~off:0 ~len:written)
  in
  Gz.Higher.compress ~level:4 ~w:window ~q:queue ~refill ~flush ()
    (Gz.Higher.configuration Gz.Unix (fun () -> 0l))
    input output;
  Buffer.contents encoded

let test_get_raw_etag_and_gzip () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 8.0 @@ fun () ->
  try Eio.Switch.run @@ fun sw ->
    let listener =
      Eio.Net.listen ~sw ~backlog:8 env#net
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr listener with
      | `Tcp (_, port) -> port
      | `Unix _ -> Alcotest.fail "expected loopback"
    in
    let plain_patchbay =
      {|{"data":{"patchbay":{"items":["a","b","c","d","e","f","g","h","i","j"]}}}|}
    in
    let gz_patchbay = gzip_compress_fixture plain_patchbay in
    let plain_goals_v1 = {|{"data":{"goals":[{"id":"g1","rev":1}]}}|} in
    let plain_goals_v2 = {|{"data":{"goals":[{"id":"g1","rev":2}]}}|} in
    let gz_goals_v2 = gzip_compress_fixture plain_goals_v2 in
    let plain_goals_ws2 = {|{"data":{"goals":[{"id":"ws2"}]}}|} in
    let plain_goals_tok2 = {|{"data":{"goals":[{"id":"tok2"}]}}|} in
    let png_bytes = "\x89PNG\r\n\x1a\nfake-binary-attachment" in
    let tag_p1 = {|W/"pb-1"|} in
    let tag_g1 = {|W/"g-1"|} in
    let tag_g2 = {|W/"g-2"|} in
    let tag_stale = {|W/"g-stale"|} in
    let pre_started, mark_pre_started = Eio.Promise.create () in
    let pre_release, release_pre = Eio.Promise.create () in
    let serve ?(before_reply = fun () -> ()) ~expected_path ~expected_inm
        ~expected_accept_gzip ~status ?etag ?(cache_control = "private, no-cache")
        ?(gzip_header = false) body =
      Eio.Switch.run @@ fun conn ->
      let rec accept_request () =
        let flow, _ = Eio.Net.accept ~sw:conn listener in
        let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
        match Eio.Buf_read.line reader with
        | request_line -> flow, reader, request_line
        | exception End_of_file ->
            Eio.Flow.close flow;
            accept_request ()
      in
      let flow, reader, request_line = accept_request () in
      let observed_path =
        match String.split_on_char ' ' request_line with
        | _ :: req_path :: _ -> req_path
        | [] | [_] -> ""
      in
      Alcotest.(check string) "request path" expected_path observed_path;
      let rec read_headers inm has_gzip content_length =
        match String.trim (Eio.Buf_read.line reader) with
        | "" -> inm, has_gzip, content_length
        | line -> (
            match String.index_opt line ':' with
            | None -> read_headers inm has_gzip content_length
            | Some idx ->
                let name =
                  String.lowercase_ascii (String.trim (String.sub line 0 idx))
                in
                let value =
                  String.trim
                    (String.sub line (idx + 1) (String.length line - idx - 1))
                in
                let inm =
                  if String.equal name "if-none-match" then Some value else inm
                in
                let has_gzip =
                  has_gzip
                  || (String.equal name "accept-encoding"
                      && String.equal (String.lowercase_ascii value) "gzip")
                in
                let content_length =
                  if String.equal name "content-length" then
                    Option.value ~default:content_length (int_of_string_opt value)
                  else content_length
                in
                read_headers inm has_gzip content_length)
      in
      let inm, has_gzip, content_length = read_headers None false 0 in
      if content_length > 0 then
        ignore (Eio.Buf_read.take content_length reader : string);
      Alcotest.(check (option string)) ("If-None-Match on " ^ expected_path)
        expected_inm inm;
      Alcotest.(check bool) ("Accept-Encoding: gzip on " ^ expected_path)
        expected_accept_gzip has_gzip;
      before_reply ();
      let etag_line =
        match etag with
        | None -> ""
        | Some t -> Printf.sprintf "ETag: %s\r\n" t
      in
      let enc_line =
        if gzip_header then "Content-Encoding: gzip\r\n" else ""
      in
      let len_line =
        if String.starts_with ~prefix:"304" status then ""
        else Printf.sprintf "Content-Length: %d\r\n" (String.length body)
      in
      Eio.Flow.copy_string
        (Printf.sprintf
           "HTTP/1.1 %s\r\n%s%sCache-Control: %s\r\n%sConnection: close\r\n\r\n%s"
           status etag_line enc_line cache_control len_line body)
        flow
    in
    Eio.Fiber.fork ~sw (fun () ->
      (* 1. Initial gzipped GET /graphql?op=patchbay -> cached under tag_p1 *)
      serve ~expected_path:"/graphql?op=patchbay" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_p1
        ~gzip_header:true gz_patchbay;
      (* 2. Repeat GET /graphql?op=patchbay -> sends If-None-Match, gets 304 (even with Content-Encoding: gzip) *)
      serve ~expected_path:"/graphql?op=patchbay" ~expected_inm:(Some tag_p1)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_p1
        ~gzip_header:true "";
      (* 3. Initial GET /graphql?op=goals -> cached under tag_g1 *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g1
        plain_goals_v1;
      (* 4. In-flight pre-mutation GET /graphql?op=goals stalls while POST runs *)
      Eio.Fiber.fork ~sw (fun () ->
        serve
          ~before_reply:(fun () ->
            Eio.Promise.resolve mark_pre_started ();
            Eio.Promise.await pre_release)
          ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g1)
          ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_stale
          plain_goals_v1);
      Eio.Promise.await pre_started;
      (* 5. POST /api/v1/goals/mutate advances mutation_gen without clearing ETags *)
      serve ~expected_path:"/api/v1/goals/mutate" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" {|{"ok":true}|};
      (* 6. Unrelated /graphql?op=patchbay still sends tag_p1 and hits 304 *)
      serve ~expected_path:"/graphql?op=patchbay" ~expected_inm:(Some tag_p1)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_p1 "";
      (* 7. Mutated /graphql?op=goals sends tag_g1, gets gzipped 200 + tag_g2 *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g1)
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        ~gzip_header:true gz_goals_v2;
      (* 8. After late pre-mutation GET settles with tag_stale, next GET MUST send tag_g2 *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g2)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_g2 "";
      (* 9. Caller with tighter max_body_bytes bypasses oversized cached body *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" plain_goals_v2;
      (* 10. Workspace guard change clears ETag cache immediately *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        plain_goals_ws2;
      (* 11. Credential change clears ETag cache immediately *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        plain_goals_tok2;
      (* 12. Explicit If-None-Match header bypasses cache *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some {|W/"manual"|})
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g2
        plain_goals_tok2;
      (* 13. Mismatched 304 falls back to unconditional GET *)
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:(Some tag_g2)
        ~expected_accept_gzip:true ~status:"304 Not Modified" ~etag:tag_g1 "";
      serve ~expected_path:"/graphql?op=goals" ~expected_inm:None
        ~expected_accept_gzip:true ~status:"200 OK" ~etag:tag_g1
        plain_goals_v1;
      (* 14. Binary get_attachment_bytes sends NO Accept-Encoding: gzip and bypasses ETag cache *)
      serve ~expected_path:"/api/v1/attachments/att-1" ~expected_inm:None
        ~expected_accept_gzip:false ~status:"200 OK" ~etag:tag_p1 png_bytes;
      serve ~expected_path:"/api/v1/attachments/att-1" ~expected_inm:None
        ~expected_accept_gzip:false ~status:"200 OK" ~etag:tag_p1 png_bytes);
    let io = Io_domain.start ~sw ~env in
    let guard_ws1 =
      { Http_client.expected_instance = Some "inst-1"
      ; expected_workspace = Some "ws-1" }
    in
    let guard_ws2 =
      { Http_client.expected_instance = Some "inst-1"
      ; expected_workspace = Some "ws-2" }
    in
    let ep_a =
      Http_client.make_endpoint ~host:"127.0.0.1" ~port
        ~bearer_token:"tok-a" ~guard:guard_ws1 ()
    in
    let ep_ws2 = Http_client.with_guard ep_a guard_ws2 in
    let ep_b =
      Http_client.with_credential ep_ws2 (Http_client.Bearer_token "tok-b")
    in
    let expect_ok label expected = function
      | Ok body -> Alcotest.(check string) label expected body
      | Error err ->
          Alcotest.failf "%s failed: %s" label (Http_client.http_error_to_string err)
    in
    expect_ok "gzipped patchbay 200" plain_patchbay
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=patchbay");
    expect_ok "patchbay 304 reuse" plain_patchbay
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=patchbay");
    expect_ok "goals v1 200" plain_goals_v1
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals");
    let pre_flight =
      Eio.Fiber.fork_promise ~sw (fun () ->
        Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals")
    in
    Eio.Promise.await pre_started;
    expect_ok "POST mutation" {|{"ok":true}|}
      (Http_client.post_raw ~io ~clock:env#clock ~content_type:"application/json"
         ~body:"{}" ep_a ~path:"/api/v1/goals/mutate");
    expect_ok "unrelated patchbay stays 304 after POST" plain_patchbay
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=patchbay");
    expect_ok "mutated goals refreshes via gzipped 200" plain_goals_v2
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals");
    Eio.Promise.resolve release_pre ();
    expect_ok "late pre-mutation flight returns its own body" plain_goals_v1
      (Eio.Promise.await_exn pre_flight);
    expect_ok "late pre-mutation flight did not poison ETag cache" plain_goals_v2
      (Http_client.get_raw ~io ~clock:env#clock ep_a ~path:"/graphql?op=goals");
    (match
       Http_client.get_raw ~io ~clock:env#clock ~max_body_bytes:8 ep_a
         ~path:"/graphql?op=goals"
     with
     | Error (Http_client.Transport (Health.Protocol_error _)) -> ()
     | Ok body -> Alcotest.failf "expected max_body_bytes refusal, got %s" body
     | Error err ->
         Alcotest.failf "expected Protocol_error for max_body_bytes, got %s"
           (Http_client.http_error_to_string err));
    expect_ok "workspace switch clears ETag cache" plain_goals_ws2
      (Http_client.get_raw ~io ~clock:env#clock ep_ws2 ~path:"/graphql?op=goals");
    expect_ok "credential switch clears ETag cache" plain_goals_tok2
      (Http_client.get_raw ~io ~clock:env#clock ep_b ~path:"/graphql?op=goals");
    expect_ok "explicit If-None-Match bypasses cache" plain_goals_tok2
      (Http_client.get_raw ~io ~clock:env#clock
         ~extra_headers:[ "If-None-Match", {|W/"manual"|} ] ep_b
         ~path:"/graphql?op=goals");
    expect_ok "mismatched 304 falls back to unconditional GET" plain_goals_v1
      (Http_client.get_raw ~io ~clock:env#clock ep_b ~path:"/graphql?op=goals");
    expect_ok "attachment read 1" png_bytes
      (Http_client.get_attachment_bytes ~io ~clock:env#clock ep_b
         ~path:"/api/v1/attachments/att-1");
    expect_ok "attachment read 2 stays unconditional & uncompressed" png_bytes
      (Http_client.get_attachment_bytes ~io ~clock:env#clock ep_b
         ~path:"/api/v1/attachments/att-1");
    Eio.Switch.fail sw Exit
  with Exit -> ()

let test_timeout_diagnostics_and_sanitization () =
  (* 1. sanitize_timeout_path strips query strings & fragments cleanly *)
  Alcotest.(check string) "strip query string"
    "/api/v1/dashboard/tools"
    (Http_client.sanitize_timeout_path
       "/api/v1/dashboard/tools?token=secret&limit=20");
  Alcotest.(check string) "strip fragment"
    "/api/v1/dashboard/tools"
    (Http_client.sanitize_timeout_path "/api/v1/dashboard/tools#frag");
  Alcotest.(check string) "strip query + fragment"
    "/api/v1/keepers/alpha/chat/stream"
    (Http_client.sanitize_timeout_path
       "  /api/v1/keepers/alpha/chat/stream?token=secret&limit=20#frag  ");
  Alcotest.(check string) "strip fragment before query"
    "/api/v1/board"
    (Http_client.sanitize_timeout_path "/api/v1/board#sec?token=secret");
  Alcotest.(check string) "preserve clean path"
    "/api/v1/infra/sandboxes"
    (Http_client.sanitize_timeout_path "/api/v1/infra/sandboxes");
  Alcotest.(check string) "query-only becomes empty"
    ""
    (Http_client.sanitize_timeout_path "?token=secret");
  Alcotest.(check string) "fragment-only becomes empty"
    ""
    (Http_client.sanitize_timeout_path "#frag");
  Alcotest.(check string) "empty and whitespace become empty"
    ""
    (Http_client.sanitize_timeout_path "   \t\r\n  ");
  Alcotest.(check string) "full http URL strips host and query"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path "http://host:8935/api/v1/tools?token=abc");
  Alcotest.(check string) "https URL with userinfo strips credentials, query and fragment"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path
       "https://user:s3cr3t@host:8443/api/v1/tools?token=abc#frag");
  Alcotest.(check string) "pathless URL with userinfo returns empty (zero credential leak)"
    ""
    (Http_client.sanitize_timeout_path
       "https://user:s3cr3t@host:8443?token=abc");
  Alcotest.(check string) "root-only URL with userinfo returns slash"
    "/"
    (Http_client.sanitize_timeout_path "https://user:s3cr3t@host:8443/?token=abc");
  Alcotest.(check string) "protocol-relative URL strips userinfo and host"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path "//user:s3cr3t@host/api/v1/tools");
  Alcotest.(check string) "pathless protocol-relative URL returns empty"
    ""
    (Http_client.sanitize_timeout_path "//user:s3cr3t@host?token=abc");
  Alcotest.(check string) "custom RFC 3986 scheme strips authority"
    "/api/v1/tools"
    (Http_client.sanitize_timeout_path "masc+http-1.0://user:pass@host/api/v1/tools#f");
  Alcotest.(check string) "ASCII control bytes stripped from path and URL"
    "/api/v1/tools/clean"
    (Http_client.sanitize_timeout_path
       "https://user\r\n:pass@host/api/v1/\x1btools\x00/clean\r\n\x7f?token=abc");

  (* 2. Health.is_timeout, equal_timeout_phase, equal_transport_error *)
  Alcotest.(check bool) "Health.Timeout is_timeout" true
    (Health.is_timeout Health.Timeout);
  let all_phases =
    [
      Health.Timeout_connect;
      Health.Timeout_connect_cooldown;
      Health.Timeout_response;
      Health.Timeout_stream_header;
      Health.Timeout_stream_idle;
    ]
  in
  List.iter
    (fun phase ->
      let err =
        Health.Timeout_detail
          { phase; after_sec = Some 5.0; path = Some "/api/v1/test" }
      in
      Alcotest.(check bool) "Timeout_detail is_timeout" true
        (Health.is_timeout err);
      Alcotest.(check bool) "equal_timeout_phase reflexive" true
        (Health.equal_timeout_phase phase phase);
      Alcotest.(check bool) "equal_transport_error reflexive" true
        (Health.equal_transport_error err err);
      Alcotest.(check bool) "Timeout_detail distinct from legacy Timeout" false
        (Health.equal_transport_error err Health.Timeout))
    all_phases;
  Alcotest.(check bool) "Connect_refused not timeout" false
    (Health.is_timeout Health.Connect_refused);
  Alcotest.(check bool) "Http_status 504 not transport timeout" false
    (Health.is_timeout (Health.Http_status 504));
  Alcotest.(check bool) "Stream_eof not timeout" false
    (Health.is_timeout Health.Stream_eof);
  Alcotest.(check bool) "Other_io not timeout" false
    (Health.is_timeout (Health.Other_io "timeout"));
  Alcotest.(check bool) "distinct phases not equal" false
    (Health.equal_timeout_phase Health.Timeout_connect Health.Timeout_response);

  (* 3. All 5 Pool failure variants map accurately & sanitize paths *)
  let origin : Masc_http_client.Pool.origin =
    { scheme = "http"; host = "127.0.0.1"; port = 8935 }
  in
  let check_te label expected actual =
    Alcotest.(check bool) label true
      (Health.equal_transport_error expected actual)
  in
  let te_connect =
    Http_client.transport_error_of_failure
      ~path:"/api/v1/dashboard/tools?token=secret&limit=20#frag"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Connect_failed
            {
              origin;
              failure = Masc_http_client.Pool.Establishment_timeout;
              retry = Masc_http_client.Pool.Retry_in 5.0;
            }))
  in
  check_te "Connect_failed Establishment_timeout"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_connect;
         after_sec = Some 5.0;
         path = Some "/api/v1/dashboard/tools";
       })
    te_connect;

  let te_cooldown =
    Http_client.transport_error_of_failure
      ~path:"/api/v1/infra/sandboxes?token=secret"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Connect_held_back
            {
              origin;
              failure = Masc_http_client.Pool.Establishment_timeout;
              retry_in_seconds = 5.0;
            }))
  in
  check_te "Connect_held_back Establishment_timeout (5.0s)"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_connect_cooldown;
         after_sec = Some 5.0;
         path = Some "/api/v1/infra/sandboxes";
       })
    te_cooldown;

  let te_cooldown_rem =
    Http_client.transport_error_of_failure ~path:"/api/v1/infra/sandboxes"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Connect_held_back
            {
              origin;
              failure = Masc_http_client.Pool.Establishment_timeout;
              retry_in_seconds = 2.4;
            }))
  in
  check_te "Connect_held_back preserves remaining retry_in_seconds"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_connect_cooldown;
         after_sec = Some 2.4;
         path = Some "/api/v1/infra/sandboxes";
       })
    te_cooldown_rem;

  let te_response =
    Http_client.transport_error_of_failure ~streaming:false
      ~path:"/api/v1/dashboard/tools?keeper=alpha"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Timed_out { after_seconds = 30.0 }))
  in
  check_te "Timed_out non-streaming -> Timeout_response"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_response;
         after_sec = Some 30.0;
         path = Some "/api/v1/dashboard/tools";
       })
    te_response;

  let te_stream_hdr =
    Http_client.transport_error_of_failure ~streaming:true
      ~path:"/api/v1/keepers/chat/stream?token=secret"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Timed_out { after_seconds = 45.0 }))
  in
  check_te "Timed_out streaming -> Timeout_stream_header"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_stream_header;
         after_sec = Some 45.0;
         path = Some "/api/v1/keepers/chat/stream";
       })
    te_stream_hdr;

  let te_stream_idle =
    Http_client.transport_error_of_failure ~streaming:true
      ~path:"/mcp?sse_kind=observer&token=secret#frag"
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Idle_timed_out { after_seconds = 120.0 }))
  in
  check_te "Idle_timed_out -> Timeout_stream_idle"
    (Health.Timeout_detail
       {
         phase = Health.Timeout_stream_idle;
         after_sec = Some 120.0;
         path = Some "/mcp";
       })
    te_stream_idle;

  (* Non-timeout connect failures stay Connect_refused *)
  check_te "Connect_held_back Tcp_failure stays Connect_refused"
    Health.Connect_refused
    (Http_client.transport_error_of_failure ~path:"/health"
       (Masc_http_client.Request_failed
          (Masc_http_client.Pool.Connect_held_back
             {
               origin;
               failure = Masc_http_client.Pool.Tcp_failure (Failure "refused");
               retry_in_seconds = 3.0;
             })));

  (* 5. End-to-end loopback timeout test on real Io_domain + Pool:
     proves send_raw -> Timeout_response and post_stream ?header_timeout_sec ->
     Timeout_stream_header with sanitized path (no leaked query/fragment). *)
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
  try
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    let listener =
      Eio.Net.listen ~sw ~backlog:4 env#net
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr listener with
      | `Tcp (_, p) -> p
      | `Unix _ -> Alcotest.fail "expected TCP listener"
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
        let rec accept_loop () =
          let flow, _ = Eio.Net.accept ~sw listener in
          Eio.Fiber.fork ~sw (fun () ->
              try
                let br = Eio.Buf_read.of_flow flow ~max_size:4096 in
                ignore (Eio.Buf_read.line br : string);
                Eio.Time.sleep clock 4.0;
                Eio.Flow.close flow
              with
              | Eio.Cancel.Cancelled _ as ex -> raise ex
              | _ -> ());
          accept_loop ()
        in
        accept_loop ());
    let io = Io_domain.start ~sw ~env in
    let ep = Http_client.make_endpoint ~host:"127.0.0.1" ~port () in
    (match
       Http_client.get_raw ~io ~clock ~timeout_sec:0.08 ep
         ~path:"/api/v1/dashboard/tools?token=secret#frag"
     with
    | Error
        (Http_client.Transport
           (Health.Timeout_detail
              {
                phase = Health.Timeout_response;
                after_sec = Some s;
                path = Some p;
              })) ->
        Alcotest.(check (float 0.01)) "response timeout sec" 0.08 s;
        Alcotest.(check string) "sanitized response path"
          "/api/v1/dashboard/tools" p
    | Error err ->
        Alcotest.failf "expected Timeout_response, got %s"
          (Http_client.http_error_to_string err)
    | Ok _ -> Alcotest.fail "expected response timeout error");
    let t_start = Clock.Mono.now () in
    (match
       Http_client.post_stream ~io ~clock ~idle_timeout_sec:5.0
         ~header_timeout_sec:0.08 ~content_type:"application/json" ~body:"{}"
         ~on_response:(fun ~status:_ ~headers:_ -> ())
         ~on_chunk:(fun _ -> ())
         ep ~path:"/api/v1/keepers/chat/stream?token=secret#frag"
     with
    | Error
        (Http_client.Transport
           (Health.Timeout_detail
              {
                phase = Health.Timeout_stream_header;
                after_sec = Some s;
                path = Some p;
              })) ->
        let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t_start in
        Alcotest.(check (float 0.01)) "stream header timeout sec" 0.08 s;
        Alcotest.(check string) "sanitized stream path"
          "/api/v1/keepers/chat/stream" p;
        Alcotest.(check bool)
          (Printf.sprintf "header_timeout_sec enforced quickly (%.3fs < 1.5s)"
             elapsed)
          true (elapsed < 1.5)
    | Error err ->
        Alcotest.failf "expected Timeout_stream_header, got %s"
          (Http_client.http_error_to_string err)
    | Ok () -> Alcotest.fail "expected stream header timeout error");
    Eio.Switch.fail sw Exit
  with Exit -> ()

let test_wave4_layer1_wire_codecs () =
  (* 1. AG-UI retry, checkpoint, native tool progress, stream protocol error *)
  let retry =
    expect_ok "decode KEEPER_PROVIDER_RETRY"
      (Wire_fleet.decode_chat_stream_chunk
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
  | Wire_fleet.Chunk_provider_retry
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
      (Wire_fleet.decode_chat_stream_chunk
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
  | Wire_fleet.Chunk_continuation_checkpoint
      {
        operation_id = Some "op-1";
        message = "saved after tool batch";
        request_id = Some "req-7";
      } ->
      ()
  | _ -> Alcotest.fail "expected Chunk_continuation_checkpoint");
  let prog =
    expect_ok "decode KEEPER_NATIVE_TOOL_PROGRESS"
      (Wire_fleet.decode_chat_stream_chunk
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
  | Wire_fleet.Chunk_native_tool_progress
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
  Alcotest.(check bool) "note pending" true note.pending;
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

(* RFC board-attention-failure-reaches-the-keeper D6: one Keeper's
   Board-attention counts as [Query.keeperBoardAttention] answers them. *)
let test_board_attention_status_wire () =
  let path = Wire_runtime.keeper_board_attention_status_path ~keeper:" alpha 1 " in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "the trimmed keeper name travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables="
          ^ Wire_common.percent_encode {|{"keeper":"alpha 1"}|})
       path);
  let status =
    expect_ok "decode_board_attention_status"
      (Wire_runtime.decode_board_attention_status
         (parse_json
            {|{"data":{"keeperBoardAttention":{"keepers":[{"keeperName":"alpha","waiting":{"count":2,"oldestCreatedAt":1.0},
               "failed":null,
               "held":[{"reason":"EXACT_COMPLETION_FAILED","count":1,"latestBlockedAt":4.0}]}],
               "errors":[{"__typename":"KeeperBoardAttentionRowsUnreadable","keeperName":"beta","ledger":"CANDIDATE","rows":3},
                         {"__typename":"KeeperBoardAttentionLedgerUnavailable","keeperName":"gamma","ledger":"PARTITION"}]}}}|}))
  in
  let expected : Wire_runtime.board_attention_status =
    { keepers =
        [ { keeper_name = "alpha"
          ; waiting = Some { count = 2; oldest_created_at = 1.0 }
          ; failed = None
          ; held =
              [ { reason = Wire_runtime.Board_attention_exact_completion_failed
                ; count = 1
                ; latest_blocked_at = 4.0
                } ]
          } ]
    ; errors =
        [ { keeper_name = "beta"
          ; ledger = Wire_runtime.Board_attention_candidate_ledger
          ; problem = Wire_runtime.Board_attention_rows_unreadable 3
          }
        ; { keeper_name = "gamma"
          ; ledger = Wire_runtime.Board_attention_partition_ledger
          ; problem = Wire_runtime.Board_attention_ledger_unavailable
          } ]
    }
  in
  Alcotest.(check bool) "the status decodes as the server answers it" true
    (status = expected);
  Alcotest.(check string) "a held reason is shown as the ledger's kind name"
    "exact_completion_failed"
    (Wire_runtime.board_attention_held_reason_to_string
       Wire_runtime.Board_attention_exact_completion_failed);
  (match
     Wire_runtime.decode_board_attention_status
       (parse_json {|{"data":{"keeperBoardAttention":{"keepers":[{"keeperName":"alpha","waiting":null,"held":[]}],"errors":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a missing section must not read as none");
  (match
     Wire_runtime.decode_board_attention_status
       (parse_json
          {|{"data":{"keeperBoardAttention":{"keepers":[],"errors":[{"__typename":"KeeperBoardAttentionRowsUnreadable","keeperName":"beta","ledger":"CANDIDATE","rows":-1}]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a negative row count must not decode");
  (match
     Wire_runtime.decode_board_attention_status
       (parse_json
          {|{"data":{"keeperBoardAttention":{"keepers":[],"errors":[{"__typename":"Gone","keeperName":"beta"}]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown read problem must fail to decode");
  match
    Wire_runtime.decode_board_attention_status
      (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an answer with errors and no data must fail to decode"

let test_keeper_turn_records_wire () =
  let variables ~keeper ~limit =
    "&variables="
    ^ Wire_common.percent_encode
        (Printf.sprintf {|{"keeper":"%s","limit":%d}|} keeper limit)
  in
  let path ~keeper ~limit = Wire_fleet.keeper_turn_records_path ~keeper ~limit in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (path ~keeper:"alpha" ~limit:60));
  Alcotest.(check bool) "the trimmed Keeper and the limit travel as variables"
    true
    (String.ends_with ~suffix:(variables ~keeper:"alpha" ~limit:60)
       (path ~keeper:" alpha " ~limit:60));
  Alcotest.(check bool) "a limit above the server's 500 is clamped" true
    (String.ends_with ~suffix:(variables ~keeper:"alpha" ~limit:500)
       (path ~keeper:"alpha" ~limit:900));
  Alcotest.(check bool) "a limit below one is clamped" true
    (String.ends_with ~suffix:(variables ~keeper:"alpha" ~limit:1)
       (path ~keeper:"alpha" ~limit:0));
  let answer rows =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperTurnRecords":{"keeper":"alpha","skippedRows":2,"rows":[%s]}}}|}
         rows)
  in
  let row ~turn ~tokens ~scope ~provenance ~window ~provider =
    Printf.sprintf
      {|{"absoluteTurn":%d,"inputTokens":%s,"usageScope":"%s","inputProvenance":%s,"contextWindow":%s,"providerContextWindow":%s}|}
      turn tokens scope provenance window provider
  in
  let rows =
    String.concat ","
      [
        row ~turn:5 ~tokens:"40000" ~scope:"PER_REQUEST"
          ~provenance:{|"MEASURED_REQUEST"|} ~window:"200000" ~provider:"null";
        row ~turn:6 ~tokens:"null" ~scope:"TURN_TOTAL"
          ~provenance:{|"CONTEXT_ESTIMATE"|} ~window:"null" ~provider:"100000";
        row ~turn:7 ~tokens:"1" ~scope:"CONVERSATION_CUMULATIVE"
          ~provenance:{|"AGENT_HELD_CONTEXT"|} ~window:"200000" ~provider:"null";
        row ~turn:8 ~tokens:"null" ~scope:"UNAVAILABLE" ~provenance:"null"
          ~window:"null" ~provider:"null";
      ]
  in
  let decoded =
    expect_ok "decode_keeper_turn_records"
      (Wire_fleet.decode_keeper_turn_records (answer rows))
  in
  let expected : Wire_fleet.keeper_turn_records =
    {
      keeper = "alpha";
      skipped_rows = 2;
      rows =
        [
          {
            absolute_turn = 5;
            input_tokens = Some 40_000;
            usage_scope = Usage_per_request;
            input_provenance = Some Input_measured_request;
            context_window = Some 200_000;
            provider_context_window = None;
          };
          {
            absolute_turn = 6;
            input_tokens = None;
            usage_scope = Usage_turn_total;
            input_provenance = Some Input_context_estimate;
            context_window = None;
            provider_context_window = Some 100_000;
          };
          {
            absolute_turn = 7;
            input_tokens = Some 1;
            usage_scope = Usage_conversation_cumulative;
            input_provenance = Some Input_agent_held_context;
            context_window = Some 200_000;
            provider_context_window = None;
          };
          {
            absolute_turn = 8;
            input_tokens = None;
            usage_scope = Usage_scope_unavailable;
            input_provenance = None;
            context_window = None;
            provider_context_window = None;
          };
        ];
    }
  in
  Alcotest.(check bool) "the rows decode as the server answers them, in order"
    true (decoded = expected);
  let refuses name json =
    match Wire_fleet.decode_keeper_turn_records json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " must not decode")
  in
  refuses "a blank Keeper"
    (parse_json
       {|{"data":{"keeperTurnRecords":{"keeper":" ","skippedRows":0,"rows":[]}}}|});
  refuses "a negative skipped count"
    (parse_json
       {|{"data":{"keeperTurnRecords":{"keeper":"alpha","skippedRows":-1,"rows":[]}}}|});
  refuses "a usage scope the TUI does not know"
    (answer
       (row ~turn:1 ~tokens:"1" ~scope:"PER_TOKEN" ~provenance:"null"
          ~window:"null" ~provider:"null"));
  refuses "an input provenance the TUI does not know"
    (answer
       (row ~turn:1 ~tokens:"1" ~scope:"PER_REQUEST" ~provenance:{|"GUESSED"|}
          ~window:"null" ~provider:"null"));
  refuses "a row with no usage scope"
    (answer {|{"absoluteTurn":1,"inputTokens":null,"inputProvenance":null,"contextWindow":null,"providerContextWindow":null}|});
  refuses "an answer with no rows"
    (parse_json
       {|{"data":{"keeperTurnRecords":{"keeper":"alpha","skippedRows":0}}}|});
  refuses "an answer with errors and no data"
    (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})

let test_keeper_checkpoints_wire () =
  let path = Wire_keeper_checkpoints.keeper_checkpoints_read_path in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (path ~keeper:"alpha"));
  Alcotest.(check bool) "the trimmed Keeper travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables=" ^ Wire_common.percent_encode {|{"keeper":"alpha"}|})
       (path ~keeper:" alpha "));
  Alcotest.(check string) "a purge or delete still POSTs to the route"
    "/api/v1/keepers/alpha/checkpoints"
    (Wire_keeper_checkpoints.keeper_checkpoints_path ~keeper:"alpha");
  let summary ~id ~kind ~size =
    Printf.sprintf
      {|{"snapshotId":"%s","sourceKind":"%s","createdAt":1795252000.5,"messageCount":42,"systemPromptPresent":true,"latestPreview":"hello","sizeBytes":%s}|}
      id kind size
  in
  let load_error ~status ~kind ~detail =
    Printf.sprintf {|{"status":"%s","kind":"%s","detail":%s}|} status kind detail
  in
  let answer ~current_status ~current ~current_error ~history ~history_errors =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperCheckpoints":{"keeper":"alpha","traceId":" tr-1 ","currentStatus":"%s","current":%s,"currentError":%s,"history":[%s],"historyErrors":[%s]}}}|}
         current_status current current_error history history_errors)
  in
  let decoded =
    expect_ok "decode_keeper_checkpoints"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints
         (answer ~current_status:"AVAILABLE"
            ~current:(summary ~id:"tr-1.json" ~kind:"AGENT_CORE_CURRENT" ~size:"8192")
            ~current_error:"null"
            ~history:
              (summary ~id:"tr-1-1795251000000.json" ~kind:"AGENT_CORE_HISTORY"
                 ~size:"null")
            ~history_errors:
              ({|{"snapshotId":"tr-1-1795250000000.json","sizeBytes":12,"error":|}
              ^ load_error ~status:"UNAVAILABLE" ~kind:"PARSE_ERROR"
                  ~detail:{|"invalid checkpoint"|}
              ^ "}")))
  in
  let expected : Wire_keeper_checkpoints.keeper_checkpoints_inventory =
    {
      keeper = "alpha";
      trace_id = "tr-1";
      current_status = "available";
      current =
        Some
          {
            snapshot_id = "tr-1.json";
            source_kind = "agent_core_current";
            is_current = true;
            status = "available";
            created_at = Some 1795252000.5;
            message_count = Some 42;
            system_prompt_present = Some true;
            latest_preview = Some "hello";
            size_bytes = Some 8192;
            error_kind = None;
            error_detail = None;
          };
      current_error_kind = None;
      current_error_detail = None;
      history =
        [
          {
            snapshot_id = "tr-1-1795251000000.json";
            source_kind = "agent_core_history";
            is_current = false;
            status = "available";
            created_at = Some 1795252000.5;
            message_count = Some 42;
            system_prompt_present = Some true;
            latest_preview = Some "hello";
            size_bytes = None;
            error_kind = None;
            error_detail = None;
          };
        ];
      history_errors =
        [
          {
            snapshot_id = "tr-1-1795250000000.json";
            source_kind = "agent_core_history";
            is_current = false;
            status = "unavailable";
            created_at = None;
            message_count = None;
            system_prompt_present = None;
            latest_preview = None;
            size_bytes = Some 12;
            error_kind = Some "parse_error";
            error_detail = Some "invalid checkpoint";
          };
        ];
    }
  in
  Alcotest.(check bool) "the rows decode as the server answers them" true
    (decoded = expected);
  let missing =
    expect_ok "an absent canonical"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints
         (answer ~current_status:"MISSING" ~current:"null" ~current_error:"null"
            ~history:"" ~history_errors:""))
  in
  Alcotest.(check (triple string (option string) (option string)))
    "an absent canonical is missing and names no error"
    ("missing", None, None)
    (missing.current_status, missing.current_error_kind,
     missing.current_error_detail);
  let unavailable =
    expect_ok "an unreadable canonical"
      (Wire_keeper_checkpoints.decode_keeper_checkpoints
         (answer ~current_status:"UNAVAILABLE" ~current:"null"
            ~current_error:
              (load_error ~status:"UNAVAILABLE" ~kind:"SUPERSEDED_VERSION"
                 ~detail:{|"expected 3, found 2"|})
            ~history:"" ~history_errors:""))
  in
  Alcotest.(check (triple string (option string) (option string)))
    "an unreadable canonical keeps its kind and detail"
    ("unavailable", Some "superseded_version", Some "expected 3, found 2")
    (unavailable.current_status, unavailable.current_error_kind,
     unavailable.current_error_detail);
  let refuses name json =
    match Wire_keeper_checkpoints.decode_keeper_checkpoints json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " must not decode")
  in
  refuses "a status the TUI does not know"
    (answer ~current_status:"GONE" ~current:"null" ~current_error:"null"
       ~history:"" ~history_errors:"");
  refuses "a source kind the TUI does not know"
    (answer ~current_status:"AVAILABLE"
       ~current:(summary ~id:"tr-1.json" ~kind:"DISK" ~size:"1")
       ~current_error:"null" ~history:"" ~history_errors:"");
  refuses "an error kind the TUI does not know"
    (answer ~current_status:"UNAVAILABLE" ~current:"null"
       ~current_error:
         (load_error ~status:"UNAVAILABLE" ~kind:"BAD_DISK" ~detail:"null")
       ~history:"" ~history_errors:"");
  refuses "a blank snapshot id"
    (answer ~current_status:"AVAILABLE"
       ~current:(summary ~id:" " ~kind:"AGENT_CORE_CURRENT" ~size:"1")
       ~current_error:"null" ~history:"" ~history_errors:"");
  refuses "a negative size"
    (answer ~current_status:"AVAILABLE"
       ~current:(summary ~id:"tr-1.json" ~kind:"AGENT_CORE_CURRENT" ~size:"-1")
       ~current_error:"null" ~history:"" ~history_errors:"");
  refuses "an answer with no history"
    (parse_json
       {|{"data":{"keeperCheckpoints":{"keeper":"alpha","traceId":"t","currentStatus":"MISSING","current":null,"currentError":null,"historyErrors":[]}}}|});
  refuses "an answer with errors and no data"
    (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})

let test_keeper_metrics_wire () =
  let path = Wire_keeper_metrics.keeper_metrics_path in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" (path ~keeper:"alpha"));
  Alcotest.(check bool) "the trimmed Keeper travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables=" ^ Wire_common.percent_encode {|{"keeper":"alpha"}|})
       (path ~keeper:" alpha "));
  let point ~channel ~cost ~message_count =
    Printf.sprintf
      {|{"tsUnix":1795254000.5,"traceId":"tr-9","channel":"%s","latencyMs":840,"costUsd":%s,"workKind":"turn","toolCallCount":2,"toolsUsed":["masc_board_post","tool_read"],"messageCount":%s}|}
      channel cost message_count
  in
  let answer ?(samples = 5) ?(top_tools = {|{"tool":"masc_board_post","count":4}|})
      ~series () =
    parse_json
      (Printf.sprintf
         {|{"data":{"keeperMetrics":{"keeper":"alpha","summary":{"samplePoints":%d,"turnPoints":3,"heartbeatPoints":2,"proactivePoints":1,"toolCallCount":9,"topTools":[%s]},"series":[%s],"scannedRows":50,"skippedRows":2}}}|}
         samples top_tools series)
  in
  let decoded =
    expect_ok "decode_keeper_metrics"
      (Wire_keeper_metrics.decode_keeper_metrics
         (answer
            ~series:
              (point ~channel:"REACTIVE" ~cost:"0.02" ~message_count:"7"
              ^ ","
              ^ point ~channel:"SCHEDULED_AUTONOMOUS" ~cost:"null"
                  ~message_count:"null")
            ()))
  in
  let expected : Wire_keeper_metrics.keeper_metrics_snapshot =
    {
      keeper = "alpha";
      sample_points = 5;
      turn_points = 3;
      heartbeat_points = 2;
      proactive_points = 1;
      tool_call_count = 9;
      scanned_rows = 50;
      skipped_rows = 2;
      top_tools = [ ("masc_board_post", 4) ];
      series =
        [
          {
            ts_unix = 1795254000.5;
            trace_id = "tr-9";
            channel = "turn";
            latency_ms = 840;
            cost_usd = Some 0.02;
            work_kind = "turn";
            tool_call_count = 2;
            tools_used = [ "masc_board_post"; "tool_read" ];
            message_count = Some 7;
          };
          {
            ts_unix = 1795254000.5;
            trace_id = "tr-9";
            channel = "scheduled_autonomous";
            latency_ms = 840;
            cost_usd = None;
            work_kind = "turn";
            tool_call_count = 2;
            tools_used = [ "masc_board_post"; "tool_read" ];
            message_count = None;
          };
        ];
    }
  in
  Alcotest.(check bool) "the window decodes as the server answers it" true
    (decoded = expected);
  let empty =
    expect_ok "an empty window"
      (Wire_keeper_metrics.decode_keeper_metrics
         (answer ~samples:0 ~top_tools:"" ~series:"" ()))
  in
  Alcotest.(check (triple int int int)) "an empty window has no points"
    (0, 0, 0)
    (empty.sample_points, List.length empty.series, List.length empty.top_tools);
  let refuses name json =
    match Wire_keeper_metrics.decode_keeper_metrics json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (name ^ " must not decode")
  in
  refuses "a channel the TUI does not know"
    (answer
       ~series:(point ~channel:"PROACTIVE" ~cost:"null" ~message_count:"null")
       ());
  refuses "a negative sample count"
    (answer ~samples:(-1) ~series:"" ());
  refuses "a blank top tool name"
    (answer ~top_tools:{|{"tool":" ","count":1}|} ~series:"" ())

let test_keeper_tool_stats_wire () =
  let path = Wire_keeper_tool_calls.keeper_tool_stats_path ~keeper:" alpha " ~window_hours:500 () in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "the trimmed keeper name and the clamped window travel as variables" true
    (String.ends_with
       ~suffix:
         ("&variables="
          ^ Wire_common.percent_encode {|{"keeper":"alpha","windowHours":168}|})
       path);
  Alcotest.(check bool) "the window defaults to a day" true
    (String.ends_with
       ~suffix:
         ("&variables="
          ^ Wire_common.percent_encode {|{"keeper":"alpha","windowHours":24}|})
       (Wire_keeper_tool_calls.keeper_tool_stats_path ~keeper:"alpha" ()));
  let stats =
    expect_ok "decode_keeper_tool_stats"
      (Wire_keeper_tool_calls.decode_keeper_tool_stats
         (parse_json
            {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":24,"totalEntries":18,"health":"fresh","staleReason":null,
               "tools":[{"name":"masc_board_post","callCount":10,"successCount":9,"failureCount":1,"avgDurationMs":42,"p95DurationMs":110,"maxDurationMs":200,"lastUsedAt":"2026-11-23T05:00:00Z"}],
               "timeline":[{"hour":"2026-11-23T05:00:00Z","callCount":6,"errorCount":1}]}}}|}))
  in
  let expected : Wire_keeper_tool_calls.keeper_tool_stats =
    { keeper = "alpha"
    ; window_hours = 24
    ; total_entries = 18
    ; health = Some "fresh"
    ; stale_reason = None
    ; tools =
        [ { name = "masc_board_post"
          ; call_count = 10
          ; success_count = 9
          ; failure_count = 1
          ; avg_duration_ms = 42
          ; p95_duration_ms = 110
          ; max_duration_ms = 200
          ; last_used_at = "2026-11-23T05:00:00Z"
          } ]
    ; timeline = [ { hour = "2026-11-23T05:00:00Z"; call_count = 6; error_count = 1 } ]
    }
  in
  Alcotest.(check bool) "the statistics decode as the server answers them" true
    (stats = expected);
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":0,"health":"coverage_gap","staleReason":"store behind",
             "tools":[],"timeline":[]}}}|})
   with
   | Ok { health = Some "coverage_gap"; stale_reason = Some "store behind"; tools = []; _ } -> ()
   | Ok _ | Error _ -> Alcotest.fail "a stale source decodes with its reason");
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":-1,"health":"fresh","staleReason":null,"tools":[],"timeline":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a negative total must not decode");
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":1,"health":"fresh","staleReason":null,
             "tools":[{"name":" ","callCount":1,"successCount":1,"failureCount":0,"avgDurationMs":1,"p95DurationMs":1,"maxDurationMs":1,"lastUsedAt":""}],"timeline":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a blank tool name must not decode");
  (match
     Wire_keeper_tool_calls.decode_keeper_tool_stats
       (parse_json
          {|{"data":{"keeperToolStats":{"keeper":"alpha","windowHours":1,"totalEntries":1,"health":"fresh","staleReason":null,"tools":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a missing timeline must not read as an empty one");
  match
    Wire_keeper_tool_calls.decode_keeper_tool_stats
      (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an answer with errors and no data must fail to decode"

let test_keeper_waiting_inventory_wire () =
  let path = Wire_runtime.keeper_waiting_inventory_path ~keeper:" alpha 1 " in
  Alcotest.(check bool) "the read is a GET of /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "the trimmed keeper name travels as a variable" true
    (String.ends_with
       ~suffix:
         ("&variables=" ^ Wire_common.percent_encode {|{"keeper":"alpha 1"}|})
       path);
  let inventory =
    expect_ok "decode_keeper_waiting_inventory"
      (Wire_runtime.decode_keeper_waiting_inventory
         (parse_json
            {|{"data":{"keeperWaitingInventory":{"keeperCount":2,"waitingKeeperCount":1,"rowCount":1,"totalRowCount":2,"oldestAgeSeconds":15.0,
               "rows":[{"keeperName":"alpha","source":"hitl_pending","waitingOn":"appr-1","what":"Waiting for approval","wakeProducer":"hitl_resolution_hook","since":1795250000.0,"dueAt":null,"nextAction":"resolve"},
                       {"keeperName":null,"source":"schedule_waiting","waitingOn":"sched-1","what":"","wakeProducer":"schedule_runner","since":null,"dueAt":1795260000.5,"nextAction":""}]}}}|}))
  in
  let expected : Wire_runtime.keeper_waiting_inventory =
    { keeper_count = 2
    ; waiting_keeper_count = 1
    ; row_count = 1
    ; total_row_count = 2
    ; oldest_age_seconds = Some 15.0
    ; rows =
        [ { keeper_name = Some "alpha"
          ; source = "hitl_pending"
          ; waiting_on = "appr-1"
          ; what = "Waiting for approval"
          ; wake_producer = "hitl_resolution_hook"
          ; since = Some 1795250000.0
          ; due_at = None
          ; next_action = "resolve"
          }
        ; { keeper_name = None
          ; source = "schedule_waiting"
          ; waiting_on = "sched-1"
          ; what = ""
          ; wake_producer = "schedule_runner"
          ; since = None
          ; due_at = Some 1795260000.5
          ; next_action = ""
          } ]
    }
  in
  Alcotest.(check bool) "the inventory decodes as the server answers it" true
    (inventory = expected);
  (match
     Wire_runtime.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":0,"waitingKeeperCount":0,"rowCount":0,"totalRowCount":0,"oldestAgeSeconds":null,"rows":[]}}}|})
   with
   | Ok { oldest_age_seconds = None; rows = []; _ } -> ()
   | Ok _ | Error _ -> Alcotest.fail "an empty inventory decodes with no oldest age");
  (match
     Wire_runtime.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":1,"waitingKeeperCount":0,"rowCount":-1,"totalRowCount":0,"oldestAgeSeconds":null,"rows":[]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a negative row count must not decode");
  (match
     Wire_runtime.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":1,"waitingKeeperCount":1,"rowCount":1,"totalRowCount":1,"oldestAgeSeconds":null,
             "rows":[{"keeperName":"alpha","source":" ","waitingOn":"appr-1","what":"w","wakeProducer":"p","since":null,"dueAt":null,"nextAction":"n"}]}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a blank source must not decode");
  (match
     Wire_runtime.decode_keeper_waiting_inventory
       (parse_json
          {|{"data":{"keeperWaitingInventory":{"keeperCount":1,"waitingKeeperCount":1,"rowCount":0,"totalRowCount":0}}}|})
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a missing rows list must not read as an empty one");
  match
    Wire_runtime.decode_keeper_waiting_inventory
      (parse_json {|{"errors":[{"message":"caller is not authorized for this Keeper"}]}|})
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an answer with errors and no data must fail to decode"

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
                        "keeperName": "alpha",
                        "toolName": "Bash",
                        "inputHash": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                        "sequence": 3,
                        "waitingSec": 12.5,
                        "inputPreview": "{\"cmd\":\"git push\"}",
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
                        "toolName": "Bash",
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
  Alcotest.(check int) "audit still received" 1 (List.length partial.recent_resolved);
  Alcotest.(check bool) "audit scan did not cover the window" true
    partial.recent_resolved_partial;
  let rm = List.hd snap.retry_meta in
  Alcotest.(check (option string)) "summary_judgment" (Some "require_human") rm.summary_judgment;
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
      (Wire_runtime.decode_tool_quality (parse_json (tq_json "WINDOW_HOURS")))
  in
  Alcotest.(check int) "tool quality total" 100 tq.total;
  Alcotest.(check string) "window sampling reads as window_hours"
    "window_hours" tq.sampling_mode;
  Alcotest.(check int) "tool quality failure categories" 1
    (List.length tq.failure_categories);
  (match Wire_runtime.decode_tool_quality (parse_json (tq_json "RECENT_N")) with
   | Ok recent ->
       Alcotest.(check string) "recent sampling reads as recent_n" "recent_n"
         recent.sampling_mode
   | Error msg -> Alcotest.fail msg);
  (match Wire_runtime.decode_tool_quality (parse_json (tq_json "BOGUS")) with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "an unknown sampling must fail to decode");
  Alcotest.(check bool) "tool quality path carries the window variable" true
    (String.ends_with ~suffix:"&variables=%7B%22windowHours%22%3A24.0%7D"
       (Wire_runtime.tool_quality_path ~window_hours:24));
  let hdrs = Wire_runtime.mcp_headers ~method_:"tools/call" ~tool_name:"masc_status" () in
  Alcotest.(check (option string)) "MCP-Protocol-Version" (Some "2026-07-28")
    (List.assoc_opt "MCP-Protocol-Version" hdrs);
  Alcotest.(check (option string)) "Mcp-Method" (Some "tools/call")
    (List.assoc_opt "Mcp-Method" hdrs);
  Alcotest.(check (option string)) "Mcp-Name" (Some "masc_status")
    (List.assoc_opt "Mcp-Name" hdrs);
  let mcp_tools =
    expect_ok "decode_mcp_tools_list"
      (Wire_runtime.decode_mcp_tools_list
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
      (Wire_runtime.decode_mcp_tools_call_result ~tool_name:"masc_status"
         (parse_json
            {|{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"healthy"}],"isError":false}}|}))
  in
  Alcotest.(check bool) "mcp call ok" false mcp_res.is_error;
  Alcotest.(check (list string)) "mcp call text" [ "healthy" ] mcp_res.content_texts;
  let mcp_err =
    expect_ok "decode_mcp_tools_call_result jsonrpc error"
      (Wire_runtime.decode_mcp_tools_call_result ~tool_name:"masc_status"
         (parse_json
            {|{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"bad params"}}|}))
  in
  Alcotest.(check bool) "mcp call error flagged" true mcp_err.is_error

let test_wave4_layer3_wire_codecs () =
  (* 1. Skills snapshot hands the editor the reference in the published shape *)
  let sk_snap =
    expect_ok "decode_skills_snapshot rebuilds reference_json"
      (Wire_runtime.decode_skills_snapshot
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
  (* 2. Skill editor sources, tools, loaded, preview, outcome, refresh *)
  let sources =
    expect_ok "decode_skill_editor_sources"
      (Wire_runtime.decode_skill_editor_sources
         (parse_json {|{"status":"ready","sources":[{"source_id":"workspace"},{"source_id":"local"}]}|}))
  in
  Alcotest.(check (list string)) "writable sources" [ "workspace"; "local" ] sources;
  let tools =
    expect_ok "decode_skill_editor_tools"
      (Wire_runtime.decode_skill_editor_tools
         (parse_json
            {|{"schema":"masc.skill-authoring-tools/v1","tools":[{"name":"masc_status","description":"Status","execution":"concurrent"}]}|}))
  in
  Alcotest.(check int) "authoring tools count" 1 (List.length tools);
  let loaded =
    expect_ok "decode_skill_editor_loaded"
      (Wire_runtime.decode_skill_editor_loaded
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
    (Wire_runtime.skill_access_to_string loaded.access);
  let prev =
    expect_ok "decode_skill_editor_preview"
      (Wire_runtime.decode_skill_editor_preview
         (parse_json
            {|{"ok":true,"status":"valid","preview":{"profile":{"kind":"instruction","activation_tool":"skill_demo","execution":"inline","context":{"body_bytes":42}},"diagnostics":["warn1"]}}|}))
  in
  Alcotest.(check (list string)) "preview diagnostics" [ "warn1" ] prev.diagnostics;
  let outcome =
    expect_ok "decode_skill_editor_outcome"
      (Wire_runtime.decode_skill_editor_outcome
         (parse_json
            {|{"status":"deleted_and_published","snapshot_revision":"snap-2","recovery_id":"rec-1","audit_status":"audit_call_returned"}|}))
  in
  Alcotest.(check string) "outcome status" "deleted_and_published" outcome.status;
  let refresh =
    expect_ok "decode_skill_refresh_receipt"
      (Wire_runtime.decode_skill_refresh_receipt
         (parse_json {|{"ok":true,"snapshot_revision":"snap-3","publication":"published"}|}))
  in
  Alcotest.(check string) "refresh publication" "published" refresh.publication;
  let del_body =
    Wire_runtime.encode_skill_delete_body ~reference_json:loaded.reference_json
      ~confirmed:true
  in
  Alcotest.(check bool) "delete body carries confirmed=true" true
    (match del_body with
    | `Assoc fs -> List.assoc_opt "confirmed" fs = Some (`Bool true)
    | _ -> false);
  (* 3. Async requests *)
  let async_snap =
    expect_ok "decode_async_requests"
      (Wire_runtime.decode_async_requests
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
                      "status": { "__typename": "AsyncRequestInFlight", "phase": "RUNNING" },
                      "workerOwnership": "RUNTIME_OWNED",
                      "submittedAt": 1795250000.0,
                      "completedAt": null,
                      "elapsedSec": 3.5
                    }
                  ],
                  "recordErrors": 0
                }
              }
            }|}))
  in
  (match async_snap.state with
  | Wire_runtime.Async_ready c ->
      Alcotest.(check int) "async active" 1 c.active
  | Wire_runtime.Async_unavailable _ ->
      Alcotest.fail "expected Async_ready for status=ready");
  Alcotest.(check int) "async rows" 1 (List.length async_snap.requests);
  let async_unavail =
    expect_ok "decode_async_requests unavailable"
      (Wire_runtime.decode_async_requests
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
  | Wire_runtime.Async_unavailable { status; error_detail } ->
      Alcotest.(check string) "unavailable status" "unavailable" status;
      Alcotest.(check (option string)) "unavailable detail"
        (Some "directory_read_failed: disk full") error_detail
  | Wire_runtime.Async_ready _ ->
      Alcotest.fail "unavailable broker must not fabricate Async_ready zeros");
  (* 4. Prompts *)
  let prompts =
    expect_ok "decode_prompts_catalog"
      (Wire_runtime.decode_prompts_catalog
         (parse_json
            {|{
              "data": {
                "prompts": {
                  "prompts": [
                    {
                      "key": "keeper.system",
                      "category": "keeper",
                      "operatorSurface": "PRIMARY",
                      "description": "Base prompt",
                      "effective": "Hello {{name}}",
                      "fileValue": "Default",
                      "overrideValue": "Hello {{name}}",
                      "filePath": null,
                      "source": "OVERRIDE",
                      "hasOverride": true,
                      "overrideDefaultMoved": false,
                      "charCount": 14,
                      "templateVariables": ["name"]
                    }
                  ],
                  "heldBack": [
                    { "key": "keeper.old", "bytes": 12, "reason": "unknown prompt" }
                  ]
                }
              }
            }|}))
  in
  Alcotest.(check int) "prompts count" 1 (List.length prompts.prompts);
  Alcotest.(check bool) "prompt has_override" true (List.hd prompts.prompts).has_override;
  Alcotest.(check (pair string string)) "enum values read as the words the TUI shows"
    ("primary", "override")
    ( (List.hd prompts.prompts).operator_surface
    , (List.hd prompts.prompts).source );
  Alcotest.(check (list (pair string int))) "held back overrides"
    [ ("keeper.old", 12) ]
    (List.map
       (fun (h : Wire_runtime.prompt_held_back) -> (h.key, h.bytes))
       prompts.held_back);
  let prompt_set_body =
    Wire_runtime.encode_prompt_set ~key:"keeper.system" ~value:"New text"
  in
  Alcotest.(check bool) "prompt set action" true
    (match prompt_set_body with
    | `Assoc fs -> List.assoc_opt "action" fs = Some (`String "set")
    | _ -> false);
  (* 5. Presets *)
  let presets =
    expect_ok "decode_presets_listing"
      (Wire_runtime.decode_presets_listing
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
       (fun (p : Wire_runtime.preset_manifest) -> (p.name, p.override_count))
       presets.presets);
  Alcotest.(check (list (pair string string))) "unreadable presets"
    [ ("broken", "bad toml") ]
    (List.map
       (fun (u : Wire_runtime.preset_unreadable) -> (u.name, u.reason))
       presets.unreadable);
  let pdet =
    expect_ok "decode_preset_detail"
      (Wire_runtime.decode_preset_detail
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
                    { "job": "librarian_exact", "onNow": false, "lacks": null },
                    { "job": "verifier_exact", "onNow": true, "lacks": "ABLE_ACCOUNT" }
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
  Alcotest.(check bool) "a job a restore turns on again and one it stops" true
    (pdet.jobs_back_to_default
    = Some
        [ { Wire_runtime.job = "librarian_exact"; on_now = false; lacks = None }
        ; { job = "verifier_exact"; on_now = true; lacks = Some Lacks_able_account }
        ]);
  let prep =
    expect_ok "decode_preset_restore_report"
      (Wire_runtime.decode_preset_restore_report
         (parse_json
            {|{
              "ok": true,
              "report": {
                "restored": "baseline",
                "autosave": "_autosave",
                "prompt_overrides": { "applied": ["a"], "skipped": [] },
                "instructions": {
                  "applied": ["alpha"],
                  "skipped": [{ "key": "beta", "reason": "no keeper TOML" }]
                },
                "runtime": {
                  "status": "committed",
                  "commit": {
                    "durability": "unconfirmed",
                    "durability_detail": "fsync: EIO",
                    "warnings": [{ "code": "lock", "detail": "not released" }]
                  },
                  "exact_output_registry": { "status": "kept", "reason": "busy" },
                  "comments_lost": true
                }
              }
            }|}))
  in
  Alcotest.(check bool) "preset restore says what is not as it should be" true
    (prep.runtime_outcome
    = Wire_runtime.Preset_runtime_committed
        {
          comments_lost = true;
          warnings =
            [
              Preset_disk_unconfirmed "fsync: EIO";
              Preset_commit_warning { code = "lock"; detail = "not released" };
              Preset_jobs_kept "busy";
            ];
        });
  Alcotest.(check (list (pair string string))) "and what it skipped"
    [ ("beta", "no keeper TOML") ]
    prep.skipped;
  (* 6. Runtime params *)
  let params =
    expect_ok "decode_runtime_params"
      (Wire_runtime.decode_runtime_params
         (parse_json
            {|{
              "data": {
                "runtimeParams": [
                  {
                    "key": "keeper.max_turns",
                    "current": { "__typename": "RuntimeParamIntValue", "intValue": 16 },
                    "default": { "__typename": "RuntimeParamIntValue", "intValue": 8 },
                    "hasOverride": true,
                    "meta": { "description": "Max turns", "valueType": "int", "choices": [] }
                  }
                ]
              }
            }|}))
  in
  Alcotest.(check int) "runtime params count" 1 (List.length params.parameters);
  Alcotest.(check bool) "runtime param values keep their JSON shape" true
    ((List.hd params.parameters).current = `Int 16
     && (List.hd params.parameters).default = `Int 8);
  Alcotest.(check bool) "runtime param overridden" true
    (List.hd params.parameters).has_override

let test_wave4_layer4_wire_codecs () =
  let valid_sha = String.make 64 'a' in
  let set lane =
    match Wire_runtime.set_routing_action ~lane ~runtime_ids:["r1"; "r2"]
            ~expected_source_revision:(Some valid_sha) with
    | Ok action -> Wire_runtime.encode_runtime_routing_action action
    | Error detail -> Alcotest.fail detail
  in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "named route preserves ordered candidates and CAS" true
    (member "runtime_ids" (set "fast") = `List [`String "r1"; `String "r2"]
     && member "expected_source_revision" (set "fast") = `String valid_sha);
  Alcotest.(check bool) "media_failover is no longer a special lane and routes as normal named lane" true
    (member "runtime_ids" (set "media_failover") = `List [`String "r1"; `String "r2"]
     && member "expected_source_revision" (set "media_failover") = `String valid_sha);
  (* 1. Runtime routing CRUD & CAS revision guard *)
  let j_set_ok =
    Wire_runtime.encode_runtime_routing_action
      (Wire_runtime.Route_set_named
         {
           lane = "fast";
           runtime_ids = [ "r1"; "r2" ];
           expected_source_revision = Some valid_sha;
         })
  in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "routing lane" "fast" (j_set_ok |> member "lane" |> to_string);
  Alcotest.(check string) "routing action" "set" (j_set_ok |> member "action" |> to_string);
  Alcotest.(check string) "routing CAS sha kept" valid_sha
    (j_set_ok |> member "expected_source_revision" |> to_string);
  let j_set_bad_sha =
    Wire_runtime.encode_runtime_routing_action
      (Wire_runtime.Route_set_named
         {
           lane = "fast";
           runtime_ids = [ "r1" ];
           expected_source_revision = Some "not-a-sha";
         })
  in
  Alcotest.(check bool) "invalid CAS sha omitted" true
    (j_set_bad_sha |> member "expected_source_revision" = `Null);
  let j_move =
    Wire_runtime.encode_runtime_routing_action
      (Wire_runtime.Route_exact_move
         { lane_id = "verifier"; runtime_id = "slot-2"; direction = `First })
  in
  Alcotest.(check string) "exact move lane prefix" "exact/verifier"
    (j_move |> member "lane" |> to_string);
  Alcotest.(check string) "exact move action" "move"
    (j_move |> member "action" |> to_string);
  Alcotest.(check string) "exact move direction" "first"
    (j_move |> member "direction" |> to_string);
  (* 2. Raw preview, exact run detail & verifiers *)
  let pv =
    expect_ok "decode_runtime_raw_preview"
      (Wire_runtime.decode_runtime_raw_preview
         (parse_json {|{"ok":true,"can_save":true,"runtime_validation":"ok"}|}))
  in
  Alcotest.(check bool) "raw preview ok && can_save" true (pv.ok && pv.can_save);
  let rd =
    expect_ok "decode_exact_lane_run_detail"
      (Wire_runtime.decode_exact_lane_run_detail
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
      (Wire_runtime.decode_exact_lane_run_detail_read
         (`Assoc ["data", `Assoc ["laneRun", run]]))
  in
  List.iter (fun field ->
    Alcotest.(check bool) "changed row requires a fresh read" true
      (with_error field "SNAPSHOT_CHANGED"
       = Wire_runtime.Lane_run_detail_changed { run_id = rd.run_id }))
    ["inputAvailability"; "outputAvailability"];
  Alcotest.(check bool) "one missing payload keeps the usable side" true
    (with_error "outputAvailability" "MISSING_COMPLETION"
     |> function
     | Wire_runtime.Lane_run_detail_found d -> d.input_json = rd.input_json && d.output_json = None
     | Wire_runtime.Lane_run_detail_changed _ | Wire_runtime.Lane_run_detail_ambiguous _
     | Wire_runtime.Lane_run_detail_not_found _ -> false);
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let vr =
    expect_ok "decode_verification_runs"
      (Wire_runtime.decode_verification_runs
         (parse_json
            {|{"data":{"verificationRuns":{"__typename":"VerificationRunsSnapshot","generatedAt":"2026-11-24T00:00:00Z",
               "runs":[{"verificationId":"vr-1","taskId":"t-1","authorityActor":"verifier-1",
                        "startedAt":1700000000.0,
                        "state":{"__typename":"VerificationRunCompleted",
                                 "evaluatorRuntime":"judge-rt","elapsedSeconds":1.5,
                                 "outcome":{"__typename":"VerificationOutcomeRejected","reason":"mismatch"}}}]}}}|}))
  in
  Alcotest.(check int) "verification runs count" 1 vr.count;
  Alcotest.(check string) "verification run status" "rejected"
    (List.hd vr.runs).status;
  Alcotest.(check (option string)) "verification run detail" (Some "mismatch")
    (List.hd vr.runs).detail;
  (* Hand JSON kept: atdgen writes unions as ["Tag", {...}], not the GraphQL [__typename] wire shape this decode normalizes. *)
  let gvr =
    expect_ok "decode_goal_verification_runs"
      (Wire_runtime.decode_goal_verification_runs
         (parse_json
            {|{"data":{"goalVerificationRuns":{"generatedAt":"2026-11-24T00:00:00Z",
               "rows":[{"__typename":"GoalVerificationReviewRun","runId":"gvr-1","goalId":"g-1",
                        "authorityActor":"goal-verifier","startedAt":1700000001.0,
                        "state":{"__typename":"GoalVerificationRunCompleted",
                                 "evaluatorRuntime":"judge-rt","elapsedSeconds":2.0,
                                 "evaluatedVerdict":{"reason":"proof verified"},
                                 "outcome":{"__typename":"GoalVerificationOutcomeCommitted","committed":true}}},
                       {"__typename":"GoalVerificationScanSkipped","runId":"gvr-skip",
                        "startedAt":1700000002.0,
                        "unavailable":{"reason":"SCHEMA_REJECTED"}}]}}}|}))
  in
  Alcotest.(check int) "goal verification runs count" 2 gvr.count;
  Alcotest.(check string) "goal verification review status" "committed"
    (List.hd gvr.runs).status;
  Alcotest.(check (option string)) "goal verification review detail"
    (Some "proof verified") (List.hd gvr.runs).detail;
  Alcotest.(check string) "goal verification skipped status" "scan_skipped"
    (List.nth gvr.runs 1).status;
  Alcotest.(check (option string)) "goal verification skipped detail"
    (Some "schema_rejected") (List.nth gvr.runs 1).detail;
  (* 3. Lane Add-ons operator codecs *)
  let decl_create =
    Wire_runtime.encode_addon_declaration_save ~mode:`Create ~file_name:"demo.toml"
      ~source_text:"id = \"demo\"" ~expected_source_revision:(Some valid_sha)
  in
  Alcotest.(check bool) "addon decl create omits expected_source_revision" true
    (decl_create |> member "expected_source_revision" = `Null);
  let decl_save =
    Wire_runtime.encode_addon_declaration_save ~mode:`Save ~file_name:"demo.toml"
      ~source_text:"id = \"demo\"" ~expected_source_revision:(Some valid_sha)
  in
  Alcotest.(check string) "addon decl save includes valid sha" valid_sha
    (decl_save |> member "expected_source_revision" |> to_string);
  let act_body =
    Wire_runtime.encode_lane_addon_action ~instance_id:"inst-1"
      ~expected_incarnation:"inst-1" ~request_id:"tui-addon-1"
      ~action:(`Assoc [ ("op", `String "ping") ])
  in
  Alcotest.(check string) "addon act expected_incarnation" "inst-1"
    (act_body |> member "expected_incarnation" |> to_string);
  let asks =
    expect_ok "decode_lane_addon_asks"
      (Wire_runtime.decode_lane_addon_asks
         (parse_json
            {|{"asks":[{"declaration_id":"decl-1","title":"Demo","ask_id":"ask-1","asked_at":1700000002.0,
               "questions":[{"question_id":"q-1","header":"Approval","prompt":"Confirm?","mode":"single"}],"resolution":{"state":"open"}}]}|}))
  in
  Alcotest.(check int) "addon asks count" 1 (List.length asks);
  Alcotest.(check bool) "addon ask resolution state" true
    (match (List.hd asks).resolution with Wire_approvals.Ask_open -> true | _ -> false);
  let answers = parse_json
      {|[{"question_id":"q-1","response":{"kind":"chose","choice_ids":["yes"]}},
          {"question_id":"q-2","response":{"kind":"wrote","text":"note"}},
          {"question_id":"q-3","response":{"kind":"skipped"}}]|} in
  let decoded = expect_ok "decode structured slash answers" (Wire_approvals.decode_ask_answers answers) in
  let answer_request = Wire_runtime.encode_lane_addon_ask_answer
      ~declaration_id:"decl-1" ~ask_id:"ask-1" ~answers:decoded () in
  Alcotest.(check string) "slash and modal use the same answer shape"
    (Yojson.Safe.to_string answers) (Yojson.Safe.to_string (member "answers" answer_request));
  Alcotest.(check bool) "answers reject unknown response kinds" true
    (Result.is_error (Wire_approvals.decode_ask_answers
        (parse_json {|[{"question_id":"q-1","response":{"kind":"choose"}}]|})));
  (* 4. Browser operator codecs *)
  let sc_req =
    Wire_runtime.encode_browser_scene_request ~client_id:"cl-1" ~tab_id:7
      ~view:`Regions
  in
  Alcotest.(check string) "browser scene lane" "live"
    (sc_req |> member "lane" |> to_string);
  Alcotest.(check int) "browser scene tabId" 7
    (sc_req |> member "tabId" |> to_int);
  let sc =
    expect_ok "decode_browser_scene_response"
      (Wire_runtime.decode_browser_scene_response
         (parse_json
            {|{"documentId":"doc-1","tabId":7,"url":"https://example.com","title":"Ex",
               "viewport":{"width":1280,"height":720,"scrollX":0,"scrollY":0},
               "view":"regions","truncated":false,
               "nodes":[{"nodeId":"n1","kind":"button","tag":"button","text":"Go","clickable":true,"editable":false}]}|}))
  in
  Alcotest.(check int) "browser scene nodes" 1 (List.length sc.nodes);
  Alcotest.(check (float 0.01)) "browser scene viewport width" 1280.0 sc.width;
  let sh =
    expect_ok "decode_browser_screenshot_response"
      (Wire_runtime.decode_browser_screenshot_response
         (parse_json
            {|{"ok":true,"data":{"tabId":7,"url":"https://example.com","title":"Ex","mimeType":"image/png","data":"AAAA"}}|}))
  in
  Alcotest.(check int) "browser screenshot base64 len" 4 sh.base64_bytes;
  let op =
    expect_ok "decode_browser_op_receipt"
      (Wire_runtime.decode_browser_op_receipt
         (parse_json {|{"ok":true,"action":"click","status":"done"}|}))
  in
  Alcotest.(check bool) "browser op receipt ok" true op.ok;
  let op_inner_err =
    expect_ok "decode_browser_op_receipt inner isError"
      (Wire_runtime.decode_browser_op_receipt
         (parse_json
            {|{"ok":true,"data":{"isError":true,"content":[{"type":"text","text":"tab closed"}]}}|}))
  in
  Alcotest.(check bool) "browser op inner isError marks ok=false" false
    op_inner_err.ok;
  Alcotest.(check (option string)) "browser op inner error text" (Some "tab closed")
    op_inner_err.error

let test_keeper_lifecycle_wire_codecs () =
  (* Path encoding including special characters *)
  Alcotest.(check string) "boot path plain"
    "/api/v1/keepers/alpha-1/boot"
    (Wire_fleet.keeper_lifecycle_path ~keeper:"alpha-1" Wire_fleet.Keeper_boot);
  Alcotest.(check string) "boot path percent-encodes special chars"
    "/api/v1/keepers/ops%20team%2F1%25/boot"
    (Wire_fleet.keeper_lifecycle_path ~keeper:"ops team/1%"
       Wire_fleet.Keeper_boot);
  Alcotest.(check string) "shutdown path percent-encodes special chars"
    "/api/v1/keepers/ops%20team%2F1/shutdown"
    (Wire_fleet.keeper_lifecycle_path ~keeper:"ops team/1"
       Wire_fleet.Keeper_shutdown);
  Alcotest.(check string) "directive path percent-encodes special chars"
    "/api/v1/keepers/ops%20team%2F1/directive"
    (Wire_fleet.keeper_lifecycle_path ~keeper:"ops team/1"
       Wire_fleet.Keeper_wakeup);
  (* Directive body encoding with & without expected_workspace *)
  let ws = ("/tmp/ws", "/tmp/ws/.masc") in
  let wake_no_ws =
    Wire_fleet.encode_keeper_lifecycle_body Wire_fleet.Keeper_wakeup
  in
  Alcotest.(check string) "wakeup without ws"
    {|{"action":"wakeup"}|} (Yojson.Safe.to_string wake_no_ws);
  let pause_ws =
    Wire_fleet.encode_keeper_lifecycle_body ~expected_workspace:ws
      Wire_fleet.Keeper_pause
  in
  Alcotest.(check string) "pause action" "pause"
    (match Yojson.Safe.Util.member "action" pause_ws with
    | `String s -> s
    | _ -> "");
  Alcotest.(check bool) "pause carries expected_workspace" true
    (match Yojson.Safe.Util.member "expected_workspace" pause_ws with
    | `Assoc _ -> true
    | _ -> false);
  let resume_ws =
    Wire_fleet.encode_keeper_lifecycle_body ~expected_workspace:ws
      (Wire_fleet.Keeper_resume { operator_operation_id = "op-123" })
  in
  Alcotest.(check string) "resume action" "resume"
    (match Yojson.Safe.Util.member "action" resume_ws with
    | `String s -> s
    | _ -> "");
  Alcotest.(check string) "resume operator_operation_id" "op-123"
    (match Yojson.Safe.Util.member "operator_operation_id" resume_ws with
    | `String s -> s
    | _ -> "");
  (* Lifecycle reply decoding: 200 ok, already_live, already_absent, 202 partial, ok=false error, invalid *)
  let r_live =
    expect_ok "decode already_live"
      (Wire_fleet.decode_keeper_lifecycle_reply
         (parse_json
            {|{"ok":true,"action":"boot","name":"alpha","already_live":true}|}))
  in
  Alcotest.(check bool) "already_live ok" true r_live.ok;
  Alcotest.(check bool) "already_live true" true r_live.already_live;
  Alcotest.(check bool) "already_absent false" false r_live.already_absent;
  let r_absent =
    expect_ok "decode already_absent"
      (Wire_fleet.decode_keeper_lifecycle_reply
         (parse_json
            {|{"ok":true,"action":"shutdown","name":"alpha","already_absent":true}|}))
  in
  Alcotest.(check bool) "already_absent true" true r_absent.already_absent;
  let r_202 =
    expect_ok "decode 202 partial resume"
      (Wire_fleet.decode_keeper_lifecycle_reply
         (parse_json
            {|{"ok":false,"action":"resume","operation":"resume_owner","name":"alpha","committed":true,"error":"projection timeout"}|}))
  in
  Alcotest.(check bool) "202 ok=false" false r_202.ok;
  Alcotest.(check bool) "202 committed=true" true r_202.committed;
  Alcotest.(check (option string)) "202 error preserved"
    (Some "projection timeout") r_202.error;
  let r_err =
    expect_ok "decode ok=false error"
      (Wire_fleet.decode_keeper_lifecycle_reply
         (parse_json {|{"ok":false,"error":"keeper is operator-paused"}|}))
  in
  Alcotest.(check bool) "err ok=false" false r_err.ok;
  Alcotest.(check bool) "err committed=false" false r_err.committed;
  Alcotest.(check (option string)) "err reason"
    (Some "keeper is operator-paused") r_err.error;
  Alcotest.(check bool) "rejects payload without ok" true
    (Result.is_error
       (Wire_fleet.decode_keeper_lifecycle_reply
          (parse_json {|{"action":"boot","name":"alpha"}|})));
  (* HTTP 202 Accepted is classified as Ok body (never dropped as HTTP error) *)
  let ep = Http_client.make_endpoint ~host:"127.0.0.1" ~port:8935 () in
  let body_202 =
    {|{"ok":false,"action":"resume","name":"alpha","committed":true,"error":"lane offline"}|}
  in
  match Http_client.classify_response ep ~status:202 ~body:body_202 with
  | Ok raw -> Alcotest.(check string) "202 body preserved verbatim" body_202 raw
  | Error err ->
      Alcotest.failf "expected HTTP 202 to succeed, got %s"
        (Http_client.http_error_to_string err)

let test_unfold_json_strings_bounded () =
  (* 1. Shallow JSON-in-string unfolds cleanly. *)
  let shallow = `Assoc [ ("payload", `String {|{"ok":true}|}) ] in
  (match Wire_keeper_tool_calls.unfold_json_strings shallow with
  | `Assoc [ ("payload", `Assoc [ ("ok", `Bool true) ]) ] -> ()
  | _ -> Alcotest.fail "expected shallow JSON string to unfold");
  (* 2. Oversized JSON-in-string (>128 KB) stays untouched as a String. *)
  let big_inner = {|{"blob":"|} ^ String.make 140_000 'a' ^ {|"}|} in
  (match Wire_keeper_tool_calls.unfold_json_strings (`String big_inner) with
  | `String s -> Alcotest.(check int) "oversized string preserved" (String.length big_inner) (String.length s)
  | _ -> Alcotest.fail "expected oversized JSON string to remain folded");
  (* 3. Deeply nested JSON-in-string stops unfolding past depth cap. *)
  let deep =
    let rec nest n acc =
      if n <= 0 then acc
      else nest (n - 1) (Yojson.Safe.to_string (`Assoc [ ("v", `String acc) ]))
    in
    `String (nest 8 {|{"leaf":1}|})
  in
  let rec max_depth = function
    | `Assoc fields ->
        1 + List.fold_left (fun acc (_, v) -> max acc (max_depth v)) 0 fields
    | `List items ->
        1 + List.fold_left (fun acc v -> max acc (max_depth v)) 0 items
    | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> 0
  in
  Alcotest.(check bool) "deep nested unfold bounded by depth cap" true
    (max_depth (Wire_keeper_tool_calls.unfold_json_strings deep) <= 5);
  (* 4. Wide list of >64 JSON strings stops unfolding once budget is spent. *)
  let many =
    `List (List.init 80 (fun i -> `String (Printf.sprintf {|{"i":%d}|} i)))
  in
  match Wire_keeper_tool_calls.unfold_json_strings many with
  | `List items ->
      let unfolded_count =
        List.fold_left
          (fun acc -> function `Assoc _ -> acc + 1 | _ -> acc)
          0 items
      in
      Alcotest.(check bool) "wide unfold bounded to <= 64 calls" true
        (unfolded_count > 0 && unfolded_count <= 64)
  | _ -> Alcotest.fail "expected list result from unfold_json_strings"

(* The run of failed turns is a whole count above zero and its start: a
   timestamp, or null for a streak restored after a restart. Any other shape
   is no streak -- not a streak of zero, and not one whose start is not
   known. *)
let test_keeper_diagnostics_turn_failure_streak () =
  let row ~name ?(phase = "") ~streak () =
    `Assoc
      [ "name", `String name
      ; ( "observation"
        , `Assoc
            [ "__typename", `String "KeeperRosterReady"
            ; "group", `Null
            ; "meta", `Assoc [ "sandboxProfile", `String "docker" ]
            ; "phase", `String phase
            ; "health", `String "healthy"
            ; "paused", `Bool false
            ; "nextAction", `Null
            ; "lastFailure", `Null
            ; "runtimeBlockerSummary", `Null
            ; "runtimeBlockerSignature", `Null
            ; "attention", `Assoc [ "state", `String "CLEAR" ]
            ; "runtimeLaneObservationJson", `Null
            ; ( "runtimePathRest"
              , `Assoc
                  [ "status", `String "SERVING"
                  ; "runtimeId", `String ""
                  ; "releaseAt", `Null
                  ; "releaseBasis", `Null
                  ] )
            ; "operatorDisposition", `Null
            ; "operatorDispositionReason", `Null
            ; "failingSince", `Null
            ; "turnFailureStreak", streak
            ; "recentTurns", `Null
            ; "keepaliveRunning", `Bool true
            ; "activationMode", `String "autonomous"
            ; "runtimeId", `String "claude-sonnet"
            ; ( "context"
              , `Assoc
                  [ "contextRatio", `Null
                  ; "contextTokens", `Null
                  ; "contextMax", `Null
                  ; "provenance", `String "UNAVAILABLE"
                  ; "estimatedContextRatio", `Null
                  ; "metricsUnavailableReason", `String "context_measurement_missing"
                  ; "observedAt", `Null
                  ; "absoluteTurn", `Null
                  ] )
            ; "candleBalanceMilli", `Null
            ] )
      ]
  in
  let wrap rows =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keepers"
              , `Assoc
                  [ "observerInstanceId", `String "obs-streak"
                  ; "members", `List rows
                  ; "total", `Int (List.length rows)
                  ; "truncated", `Bool false
                  ; "name", `Null
                  ; "candle", `Null
                  ] )
            ] )
      ]
  in
  let roster_json =
    wrap
      [ row ~name:"restored"
          ~streak:(`Assoc [ "count", `Int 63; "since", `Null ]) ()
      ; row ~name:"started"
          ~streak:(`Assoc [ "count", `Int 1; "since", `Float 1795253000.0 ]) ()
      ; row ~name:"zero" ~phase:"running"
          ~streak:(`Assoc [ "count", `Int 0; "since", `Float 1795253000.0 ]) ()
      ; row ~name:"negative" ~phase:"running"
          ~streak:(`Assoc [ "count", `Int (-1); "since", `Null ]) ()
      ; row ~name:"null" ~phase:"running" ~streak:`Null ()
      ; row ~name:"only-zero"
          ~streak:(`Assoc [ "count", `Int 0; "since", `Null ]) ()
      ]
  in
  let extras =
    expect_ok "decode_keepers_roster_extras turn failure streak"
      (Wire_fleet.decode_keepers_roster_extras roster_json)
  in
  let streak_of name =
    Option.bind (List.assoc_opt name extras.diagnostics)
      (fun (d : Wire_fleet.keeper_diagnostics) -> d.turn_failure_streak)
  in
  Alcotest.(check bool) "a restored streak keeps its count and has no start" true
    (streak_of "restored" = Some { Wire_fleet.count = 63; since_unix = None });
  Alcotest.(check bool) "a streak with a start" true
    (streak_of "started" = Some { Wire_fleet.count = 1; since_unix = Some 1795253000.0 });
  List.iter
    (fun name ->
      Alcotest.(check bool) (name ^ " is no streak") true (streak_of name = None);
      Alcotest.(check bool) (name ^ " keeps its other diagnostics") true
        (List.mem_assoc name extras.diagnostics))
    [ "zero"; "negative"; "null" ];
  Alcotest.(check bool) "a streak alone makes a diagnostics row" true
    (List.mem_assoc "restored" extras.diagnostics);
  Alcotest.(check bool) "a count of zero alone makes none" false
    (List.mem_assoc "only-zero" extras.diagnostics);
  List.iter
    (fun (label, bad_streak) ->
      match
        Wire_fleet.decode_keepers_roster_extras
          (wrap [ row ~name:label ~phase:"running" ~streak:bad_streak () ])
      with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail ("expected malformed streak to fail decode: " ^ label))
    [ ("fraction", `Assoc [ "count", `Float 2.5; "since", `Null ])
    ; ("text", `Assoc [ "count", `String "3"; "since", `Null ])
    ; ("whole-float", `Assoc [ "count", `Float 3.0; "since", `Null ])
    ; ("no-count", `Assoc [ "since", `Float 1795253000.0 ])
    ; ("bad-since", `Assoc [ "count", `Int 2; "since", `Bool true ])
    ; ("bare-number", `Int 63)
    ]

let test_layer2_keeper_diagnostics_runtime_standings_and_observer () =
  (* 1. Keeper roster extras: diagnostics, path rest, walk failures, truncation, turn breakdown *)
  let now_unix = 1795254000.0 in
  let slot_ts = (int_of_float now_unix / 1800) * 1800 in
  let lane_obs_json =
    Yojson.Safe.to_string
      (`Assoc
        [ "state", `String "observed"
        ; ( "evidence"
          , `Assoc
              [ ( "failures"
                , `List
                    [ `Assoc
                        [ "attempt", `Int 1
                        ; "runtime_id", `String "claude-sonnet-4"
                        ; "dispatch", `String "http"
                        ; "summary", `String "HTTP 429 rate limited"
                        ; ( "api_candidate_fault"
                          , `Assoc
                              [ "kind", `String "binding"
                              ; "fact", `String "rate_limit"
                              ] )
                        ]
                    ] )
              ; ( "terminal"
                , `Assoc
                    [ "kind", `String "candidate"
                    ; "attempt", `Int 1
                    ; "runtime_id", `String "claude-sonnet-4"
                    ; "dispatch", `String "http"
                    ; "summary", `String "HTTP 429 rate limited"
                    ] )
              ] )
        ])
  in
  let roster_json =
    `Assoc
      [ ( "data"
        , `Assoc
            [ ( "keepers"
              , `Assoc
                  [ "observerInstanceId", `String "obs-diag"
                  ; "total", `Int 10
                  ; "truncated", `Bool true
                  ; "name", `Null
                  ; "candle", `Null
                  ; ( "members"
                    , `List
                        [ `Assoc
                            [ "name", `String "alpha"
                            ; ( "observation"
                              , `Assoc
                                  [ "__typename", `String "KeeperRosterReady"
                                  ; "group", `Null
                                  ; "meta", `Assoc [ "sandboxProfile", `String "docker" ]
                                  ; "phase", `String "running"
                                  ; "health", `String "failing"
                                  ; "paused", `Bool false
                                  ; "nextAction", `String "Check provider auth"
                                  ; ( "lastFailure"
                                    , `Assoc
                                        [ "cause", `String "HTTP 401 unauthorized"
                                        ; "atUnix", `Float 1795253500.0
                                        ] )
                                  ; "runtimeBlockerSummary", `String "All candidates resting"
                                  ; "runtimeBlockerSignature", `String "quota_rest_all"
                                  ; "attention", `Assoc [ "state", `String "BLOCKED" ]
                                  ; "runtimeLaneObservationJson", `String lane_obs_json
                                  ; ( "runtimePathRest"
                                    , `Assoc
                                        [ "status", `String "RESTING"
                                        ; "runtimeId", `String "claude-sonnet-4"
                                        ; "releaseAt", `Float 1795254600.0
                                        ; "releaseBasis", `String "quota_reset"
                                        ] )
                                  ; "operatorDisposition", `String "operator_action_required"
                                  ; "operatorDispositionReason", `String "awaiting key rotation"
                                  ; "failingSince", `Float 1795253000.0
                                  ; ( "turnFailureStreak"
                                    , `Assoc
                                        [ "count", `Int 4
                                        ; "since", `Float 1795253000.0
                                        ] )
                                  ; ( "recentTurns"
                                    , `Assoc
                                        [ "knownSince", `Float (Float.of_int (slot_ts - 1800))
                                        ; ( "slots"
                                          , `List
                                              [ `Assoc
                                                  [ "startsAt", `Int slot_ts
                                                  ; "ok", `Int 4
                                                  ; "rested", `Int 2
                                                  ; "failed", `Int 1
                                                  ; "scheduled", `Int 5
                                                  ; "reacted", `Int 1
                                                  ; "chat", `Int 1
                                                  ; "own", `Int 0
                                                  ; "unknown", `Int 0
                                                  ]
                                              ] )
                                        ] )
                                  ; "keepaliveRunning", `Bool true
                                  ; "activationMode", `String "autonomous"
                                  ; "runtimeId", `String "claude-sonnet-4"
                                  ; ( "context"
                                    , `Assoc
                                        [ "contextRatio", `Null
                                        ; "contextTokens", `Null
                                        ; "contextMax", `Null
                                        ; "provenance", `String "UNAVAILABLE"
                                        ; "estimatedContextRatio", `Null
                                        ; "metricsUnavailableReason", `String "context_measurement_missing"
                                        ; "observedAt", `Null
                                        ; "absoluteTurn", `Null
                                        ] )
                                  ; "candleBalanceMilli", `Null
                                  ] )
                            ]
                        ] )
                  ] )
            ] )
      ]
  in
  let extras =
    expect_ok "decode_keepers_roster_extras diagnostics"
      (Wire_fleet.decode_keepers_roster_extras roster_json)
  in
  Alcotest.(check (option int)) "roster_total = Some 10" (Some 10)
    extras.roster_total;
  Alcotest.(check bool) "roster_truncated = true" true extras.roster_truncated;
  let diag = List.assoc "alpha" extras.diagnostics in
  Alcotest.(check (option string)) "blocker summary decoded"
    (Some "All candidates resting") diag.runtime_blocker_summary;
  Alcotest.(check (option string)) "blocker signature decoded"
    (Some "quota_rest_all") diag.runtime_blocker_signature;
  Alcotest.(check (option string)) "last failure cause decoded"
    (Some "HTTP 401 unauthorized") diag.last_failure_cause;
  Alcotest.(check bool) "turn failure streak decoded with its start" true
    (diag.turn_failure_streak
    = Some { Wire_fleet.count = 4; since_unix = Some 1795253000.0 });
  Alcotest.(check int) "lane_failures decoded" 1 (List.length diag.lane_failures);
  Alcotest.(check bool) "runtime_path_rest status = resting" true
    (match diag.runtime_path_rest with
     | Some r -> String.equal r.status "resting" && Option.is_some r.release_at_unix
     | None -> false);
  let pulse = List.assoc "alpha" extras.turn_pulses in
  let ok_n, rested_n, failed_n =
    Wire_fleet.turn_outcome_breakdown_24h ~now_unix pulse
  in
  Alcotest.(check int) "24h ok" 4 ok_n;
  Alcotest.(check int) "24h rested" 2 rested_n;
  Alcotest.(check int) "24h failed" 1 failed_n;

  (* 2. Each runtime's standing is the server's: the TUI reads it whole and
     rejects a row it cannot read rather than drawing that runtime usable. *)
  let standing_runtime id standing =
    resolved_runtime_json ~id ~provider_id:"p" ~provider:"P" ~model:"m"
      ~standing ()
  in
  let quota_standing =
    resolved_standing_json "DEFERRED" ~cause:(`String "WINDOW")
      ~until:(`Assoc [ "at", `Float 1795257600.0; "by", `String "PROVIDER" ])
  in
  let resolved_json =
    runtime_resolved_answer
      ~default_runtime:(standing_runtime "rt-quota" quota_standing)
      ~runtimes:
        [ standing_runtime "rt-quota" quota_standing
        ; standing_runtime "rt-refused"
            (resolved_standing_json "BLOCKED_ACCOUNT"
               ~cause:(`String "CREDENTIAL"))
        ; standing_runtime "rt-attempt"
            (resolved_standing_json "BLOCKED" ~cause:(`String "CONNECTION"))
        ; standing_runtime "rt-ok" (resolved_standing_json "VERIFIED")
        ]
      ()
  in
  let standings =
    snd
      (expect_ok "decode_runtime_resolved standings"
         (Wire_runtime.decode_runtime_resolved resolved_json))
  in
  Alcotest.(check (list string)) "one standing per runtime id"
    [ "rt-quota"; "rt-refused"; "rt-attempt"; "rt-ok" ]
    (List.map fst standings);
  Alcotest.(check bool) "the window deferral keeps the time the provider stated"
    true
    (List.assoc "rt-quota" standings
    = { Wire_runtime_standing.state = Wire_runtime_standing.Deferred;
        cause = Some Wire_runtime_standing.Cause_window;
        until = Some (1795257600.0, Wire_runtime_standing.Until_by_provider) });
  List.iter
    (fun (id, held) ->
      Alcotest.(check bool) (id ^ " held back") held
        (Wire_runtime_standing.holds_calls_back (List.assoc id standings)))
    [ "rt-quota", true; "rt-refused", true; "rt-attempt", true; "rt-ok", false ];
  let rejects label json =
    match Wire_runtime.decode_runtime_resolved json with
    | Ok _ -> Alcotest.failf "%s: expected the read to fail" label
    | Error _ -> ()
  in
  let one_runtime r = runtime_resolved_answer ~runtimes:[ r ] () in
  rejects "a runtime without a standing"
    (one_runtime
       (resolved_runtime_json ~omit:[ "standing" ] ~id:"rt-a" ~provider_id:"p"
          ~provider:"P" ~model:"m" ()));
  rejects "a standing this client cannot read"
    (one_runtime (standing_runtime "rt-a" (resolved_standing_json "RESTING")));
  rejects "a default runtime without a standing"
    (runtime_resolved_answer
       ~default_runtime:
         (resolved_runtime_json ~omit:[ "standing" ] ~id:"rt-d"
            ~provider_id:"p" ~provider:"P" ~model:"m" ())
       ~runtimes:[] ());
  rejects "a transport this client cannot read"
    (one_runtime
       (resolved_runtime_json ~transport:"SSH" ~id:"rt-a" ~provider_id:"p"
          ~provider:"P" ~model:"m" ()));
  rejects "a credential state this client cannot read"
    (one_runtime
       (resolved_runtime_json ~credential_state:"BOGUS" ~id:"rt-a"
          ~provider_id:"p" ~provider:"P" ~model:"m" ()));
  rejects "a lane without candidates"
    (runtime_resolved_answer
       ~lanes:[ resolved_lane_json ~id:"empty" ~declared:true [] ]
       ~runtimes:[] ());
  Alcotest.(check (list string))
    "a default runtime outside the list comes first" [ "rt-d"; "rt-a" ]
    (List.map fst
       (snd
          (expect_ok "default runtime outside the list"
             (Wire_runtime.decode_runtime_resolved
                (runtime_resolved_answer
                   ~default_runtime:
                     (standing_runtime "rt-d" (resolved_standing_json "VERIFIED"))
                   ~runtimes:
                     [ standing_runtime "rt-a" (resolved_standing_json "VERIFIED") ]
                   ())))));

  (* 3. Observer distinguishes chat_operation vs non-chat waiting inventory events *)
  let chat_ev_json =
    parse_json
      {|{"type":"keeper_waiting_inventory_changed","keeper_name":"alpha","queue_kind":"chat_operation"}|}
  in
  let tool_ev_json =
    parse_json
      {|{"type":"keeper_waiting_inventory_changed","keeper_name":"alpha","queue_kind":"approval_detail"}|}
  in
  (match Wire_observer.event_of_json chat_ev_json with
   | Ok (Wire_observer.Keeper_chat_queue_changed "alpha") -> ()
   | _ -> Alcotest.fail "expected Keeper_chat_queue_changed for chat_operation");
  match Wire_observer.event_of_json tool_ev_json with
  | Ok
      (Wire_observer.Keeper_waiting_inventory_changed
         { keeper = "alpha"; queue_kind = "approval_detail" }) ->
      ()
  | _ ->
      Alcotest.fail
        "expected Keeper_waiting_inventory_changed for non-chat queue_kind"

let test_layer3_repos_pulls_observation_and_board_meta () =
  (* 1. Repository open PRs decoder against live Repository_pulls.snapshot_to_yojson *)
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
  Alcotest.(check string) "reader_state = ready" "ready" snap.reader_state;
  Alcotest.(check (option string)) "a ready reader has no detail" None snap.reader_detail;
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
  Alcotest.(check string) "token_unreadable state" "token_unreadable" unreadable.reader_state;
  Alcotest.(check (option string)) "the failed check is the detail" (Some "not_private")
    unreadable.reader_detail;
  Alcotest.(check (option string)) "a failed read shows its one line" (Some "GitHub HTTP 502")
    (List.hd unreadable.entries).failure_summary;
  Alcotest.(check int) "1 repo entry" 1 (List.length snap.entries);
  let e0 = List.hd snap.entries in
  Alcotest.(check int) "1 open PR" 1 (List.length e0.pulls);
  Alcotest.(check int) "PR #54666" 54666 (List.hd e0.pulls).number;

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

let test_tool_result_ready_and_trace_tools_dedup () =
  (* 1. KEEPER_TOOL_RESULT_READY preserves executionId / execution_id and optional toolCallName *)
  let ready_snake =
    expect_ok "KEEPER_TOOL_RESULT_READY snake_case"
      (Wire_fleet.decode_chat_stream_chunk
         (parse_json
            {|{
              "type": "CUSTOM",
              "timestamp": 1795252002.1,
              "name": "masc.KEEPER_TOOL_RESULT_READY",
              "value": {
                "toolStreamScope": 3,
                "toolCallBlockIndex": 2,
                "execution_id": "ex-ready-42",
                "toolCallName": "masc_read_file"
              },
              "metadata": {
                "masc": {
                  "threadId": "keeper:alpha-leader"
                }
              }
            }|}))
  in
  (match ready_snake with
  | Wire_fleet.Chunk_tool_end
      {
        tool_use_id = "scope-3-block-2";
        tool_name = Some "masc_read_file";
        execution_id = Some "ex-ready-42";
        ok = None;
        output_preview = None;
        _;
      } ->
      ()
  | _ ->
      Alcotest.fail
        "KEEPER_TOOL_RESULT_READY must decode execution_id and optional toolCallName without fabricating ok");

  (* 2. blocks[].trace[kind="tool"] decoding + cross-row execution_id dedup/enrichment *)
  let history_json =
    parse_json
      {|{
        "schema": "masc.keeper_chat_history.page.v2",
        "messages": [
          {
            "id": "m-tool-1",
            "role": "tool",
            "content": "",
            "ts": 1795252010.0,
            "execution_id": "ex-shared-1"
          },
          {
            "id": "m-asst-1",
            "role": "assistant",
            "content": "Checked both files.",
            "ts": 1795252011.0,
            "blocks": [
              {
                "t": "trace",
                "trace": [
                  {
                    "kind": "thinking",
                    "text": "planning"
                  },
                  {
                    "kind": "tool",
                    "name": "masc_read_file",
                    "tool_call_id": "call-shared-1",
                    "execution_id": "ex-shared-1",
                    "status": "ok",
                    "dur": "120ms",
                    "args": "{\"path\":\"README.md\"}",
                    "result": "file contents line 1"
                  },
                  {
                    "kind": "tool",
                    "name": "masc_grep",
                    "tool_call_id": "call-only-trace",
                    "execution_id": "ex-trace-only",
                    "status": "err",
                    "dur": "45ms",
                    "args": "{\"query\":\"foo\"}",
                    "result": "pattern not found"
                  },
                  {
                    "kind": "tool",
                    "name": "masc_grep",
                    "execution_id": "ex-trace-only",
                    "status": "err",
                    "args": "{\"query\":\"foo\"}"
                  }
                ]
              }
            ]
          }
        ],
        "has_more": false
      }|}
  in
  let page =
    expect_ok "decode_chat_history_page with blocks[].trace[kind=tool]"
      (Wire_fleet.decode_chat_history_page history_json)
  in
  Alcotest.(check int) "2 history messages decoded" 2 (List.length page.messages);
  let tool_msg = List.nth page.messages 0 in
  let asst_msg = List.nth page.messages 1 in
  Alcotest.(check (option string)) "Role_tool enriched tool_call_name from trace"
    (Some "masc_read_file") tool_msg.tool_call_name;
  Alcotest.(check (option string)) "Role_tool enriched tool_call_id from trace"
    (Some "call-shared-1") tool_msg.tool_call_id;
  Alcotest.(check string) "Role_tool enriched empty args content from trace"
    {|{"path":"README.md"}|} tool_msg.content;
  (match tool_msg.tool_meta with
  | Some { status = Some Wire_fleet.Trace_tool_ok; dur = Some "120ms"; result = Some "file contents line 1" } ->
      ()
  | _ ->
      Alcotest.fail "Role_tool must receive enriched tool_meta (status/dur/result) from matching trace step");
  Alcotest.(check int) "Role_assistant deduplicates sibling execution_id and duplicate trace step"
    1 (List.length asst_msg.trace_tools);
  let trace_only = List.hd asst_msg.trace_tools in
  Alcotest.(check string) "remaining trace tool name" "masc_grep" trace_only.name;
  Alcotest.(check (option string)) "remaining trace tool execution_id"
    (Some "ex-trace-only") trace_only.execution_id;
  Alcotest.(check (option string)) "remaining trace tool tool_call_id"
    (Some "call-only-trace") trace_only.tool_call_id;
  Alcotest.(check bool) "remaining trace tool status = Trace_tool_err" true
    (trace_only.status = Some Wire_fleet.Trace_tool_err);
  Alcotest.(check (option string)) "remaining trace tool dur"
    (Some "45ms") trace_only.dur;
  Alcotest.(check (option string)) "remaining trace tool args"
    (Some {|{"query":"foo"}|}) trace_only.args;
  Alcotest.(check (option string)) "remaining trace tool result"
    (Some "pattern not found") trace_only.result;
  (* 3. P2-5: reconcile_history_trace_tools prefers terminal ok/err over earlier pending *)
  let pending_then_settled =
    parse_json
      {|{
        "schema": "masc.keeper_chat_history.page.v2",
        "messages": [
          {
            "id": "m-asst-pending-settled",
            "role": "assistant",
            "content": "Done.",
            "ts": 1795252020.0,
            "blocks": [
              {
                "t": "trace",
                "trace": [
                  {
                    "kind": "tool",
                    "name": "bash",
                    "execution_id": "ex-term-1",
                    "status": "pending",
                    "args": "{\"cmd\":\"pwd\"}"
                  },
                  {
                    "kind": "tool",
                    "name": "bash",
                    "execution_id": "ex-term-1",
                    "status": "ok",
                    "dur": "9ms",
                    "result": "/repo"
                  },
                  {
                    "kind": "tool",
                    "name": "bash",
                    "execution_id": "ex-term-2",
                    "status": "pending"
                  },
                  {
                    "kind": "tool",
                    "name": "bash",
                    "execution_id": "ex-term-2",
                    "status": "err",
                    "dur": "3ms"
                  }
                ]
              }
            ]
          }
        ],
        "has_more": false
      }|}
  in
  let settled_page =
    expect_ok "decode_chat_history_page pending->settled merge"
      (Wire_fleet.decode_chat_history_page pending_then_settled)
  in
  let settled_tools = (List.hd settled_page.messages).trace_tools in
  Alcotest.(check int) "2 merged trace steps" 2 (List.length settled_tools);
  Alcotest.(check bool) "pending + ok resolves to Trace_tool_ok" true
    ((List.nth settled_tools 0).status = Some Wire_fleet.Trace_tool_ok);
  Alcotest.(check bool) "pending + err resolves to Trace_tool_err" true
    ((List.nth settled_tools 1).status = Some Wire_fleet.Trace_tool_err)

let test_r2_pr7_closed_sum_decoders () =
  (* 1. Wire_fleet start_reason / operator_disposition / next_action *)
  Alcotest.(check bool) "start_reason known roundtrip" true
    (Wire_fleet.equal_start_reason
       (Wire_fleet.start_reason_of_string " scheduled_automation_due ")
       Wire_fleet.Start_scheduled_automation_due);
  Alcotest.(check string) "start_reason unknown preserved" "future_reason"
    (Wire_fleet.start_reason_to_string
       (Wire_fleet.start_reason_of_string "future_reason"));
  (match Wire_fleet.operator_disposition_of_string "PASS" with
  | Wire_fleet.Disp_pass -> ()
  | Wire_fleet.Disp_skipped
  | Wire_fleet.Disp_user_cancelled
  | Wire_fleet.Disp_actionable _ ->
      Alcotest.fail "expected Disp_pass");
  (match Wire_fleet.operator_disposition_of_string "operator_action_required" with
  | Wire_fleet.Disp_actionable "operator_action_required" -> ()
  | Wire_fleet.Disp_pass
  | Wire_fleet.Disp_skipped
  | Wire_fleet.Disp_user_cancelled
  | Wire_fleet.Disp_actionable _ ->
      Alcotest.fail "expected Disp_actionable");
  (match Wire_fleet.next_action_of_string " direct_message " with
  | Wire_fleet.Action_direct_message -> ()
  | Wire_fleet.Action_none | Wire_fleet.Action_other _ ->
      Alcotest.fail "expected Action_direct_message");

  (* 2. Turn flow status *)
  (match Wire_turn_records.turn_flow_status_of_string "Succeeded" with
  | Wire_turn_records.Flow_ok "Succeeded" -> ()
  | Wire_turn_records.Flow_ok _
  | Wire_turn_records.Flow_failed _
  | Wire_turn_records.Flow_active _ ->
      Alcotest.fail "expected Flow_ok");
  (match Wire_turn_records.turn_flow_status_of_string "error" with
  | Wire_turn_records.Flow_failed "error" -> ()
  | Wire_turn_records.Flow_ok _
  | Wire_turn_records.Flow_failed _
  | Wire_turn_records.Flow_active _ ->
      Alcotest.fail "expected Flow_failed");
  Alcotest.(check string) "turn_flow_status preserves original raw text"
    "running"
    (Wire_turn_records.turn_flow_status_to_string
       (Wire_turn_records.turn_flow_status_of_string "running"));

  (* 3. Wire_config entity: the server's object, decoded to a closed sum *)
  Alcotest.(check bool) "a binding decodes with its provider and model" true
    (Wire_config.decode_entity
       (`Assoc
          [ ("kind", `String "binding"); ("provider", `String "claude_code");
            ("model", `String "gpt-5.6") ])
     = Ok (Wire_config.Entity_binding { provider = "claude_code"; model = "gpt-5.6" }));
  Alcotest.(check string) "a binding groups under its provider"
    "provider:claude_code"
    (Wire_config.entity_group_key
       (Wire_config.Entity_binding { provider = "claude_code"; model = "gpt-5.6" }));
  Alcotest.(check bool) "an unknown entity kind fails" true
    (Result.is_error
       (Wire_config.decode_entity
          (`Assoc [ ("kind", `String "custom_bucket"); ("id", `String "x") ])));
  Alcotest.(check bool) "an entity without its id fails" true
    (Result.is_error
       (Wire_config.decode_entity (`Assoc [ ("kind", `String "model") ])));
  (* The same field decodes without a title and fails with a lone one. *)
  let schema_with extra =
    `Assoc
      [ ("target", `String "runtime"); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            [ `Assoc
                [ ("id", `String "runtime_providers"); ("title", `String "Providers");
                  ( "fields",
                    `List
                      [ `Assoc
                          ([ ("table", `String "models.glm-5"); ("key", `String "max_context");
                             ("full_key", `String "models.glm-5.max_context");
                             ("type", `String "integer"); ("current_value", `Int 1);
                             ("default_value", `Null); ("provenance", `String "project");
                             ("value_state", `String "written_unshipped");
                             ("reload_scope", `String "next_turn"); ("secret", `Bool false);
                             ("writable", `Bool true) ]
                           @ extra) ] ) ] ] ) ]
  in
  Alcotest.(check bool) "a field without entity or title decodes" true
    (Result.is_ok (Wire_config.decode_config_schema_with_meta (schema_with [])));
  Alcotest.(check bool) "an entity title without an entity fails" true
    (Result.is_error
       (Wire_config.decode_config_schema_with_meta
          (schema_with [ ("entity_title", `String "glm-5") ])));
  (* Strict value_state parsing and shipped_value decoding *)
  List.iter
    (fun (raw, expected) ->
      Alcotest.(check bool) ("value_state_of_string " ^ raw) true
        (Option.equal Wire_config.equal_value_state
           (Wire_config.value_state_of_string raw)
           (Some expected));
      Alcotest.(check string) ("value_state_to_string " ^ raw) raw
        (Wire_config.value_state_to_string expected))
    [
      ("optional_unset", Wire_config.Optional_unset);
      ("inherited", Wire_config.Inherited);
      ("written_as_shipped", Wire_config.Written_as_shipped);
      ("written_unlike_shipped", Wire_config.Written_unlike_shipped);
      ("written_unshipped", Wire_config.Written_unshipped);
    ];
  List.iter
    (fun bad ->
      Alcotest.(check bool) ("value_state_of_string rejects " ^ bad) true
        (Option.is_none (Wire_config.value_state_of_string bad)))
    [ ""; "unknown"; "WRITTEN_UNSHIPPED"; "modified"; "default" ];
  let schema_with_vs vs_json shipped_extra =
    `Assoc
      [ ("target", `String "runtime"); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            [ `Assoc
                [ ("id", `String "runtime_providers"); ("title", `String "Providers");
                  ( "fields",
                    `List
                      [ `Assoc
                          ([ ("table", `String "models.glm-5"); ("key", `String "max_context");
                             ("full_key", `String "models.glm-5.max_context");
                             ("type", `String "integer"); ("current_value", `Int 2);
                             ("default_value", `Null); ("provenance", `String "project");
                             ("reload_scope", `String "next_turn"); ("secret", `Bool false);
                             ("writable", `Bool true) ]
                           @ vs_json @ shipped_extra) ] ) ] ] ) ]
  in
  Alcotest.(check bool) "missing value_state fails decode" true
    (Result.is_error (Wire_config.decode_config_schema (schema_with_vs [] [])));
  Alcotest.(check bool) "unknown value_state fails decode" true
    (Result.is_error
       (Wire_config.decode_config_schema
          (schema_with_vs [ ("value_state", `String "bogus") ] [])));
  let decoded_vs =
    expect_ok "written_unlike_shipped with shipped_value"
      (Wire_config.decode_config_schema
         (schema_with_vs
            [ ("value_state", `String "written_unlike_shipped") ]
            [ ("shipped_value", `Int 1) ]))
  in
  let decoded_f = List.hd (List.hd decoded_vs.sections).fields in
  Alcotest.(check bool) "decoded value_state matches written_unlike_shipped" true
    (Wire_config.equal_value_state decoded_f.value_state
       Wire_config.Written_unlike_shipped);
  Alcotest.(check bool) "decoded shipped_value matches Val_int 1" true
    (decoded_f.shipped_value = Some (Wire_config.Val_int 1));
  (* Secret field must reject raw unredacted string in shipped_value *)
  let bad_shipped_secret =
    `Assoc
      [ ("target", `String "runtime"); ("file_exists", `Bool true);
        ("file_sha256", `String "sha");
        ( "categories",
          `List
            [ `Assoc
                [ ("id", `String "runtime_providers"); ("title", `String "Providers");
                  ( "fields",
                    `List
                      [ `Assoc
                          [ ("table", `String "providers.a"); ("key", `String "api_key");
                            ("full_key", `String "providers.a.api_key");
                            ("type", `String "secret"); ("secret", `Bool true);
                            ("writable", `Bool true);
                            ( "current_value",
                              `Assoc
                                [ ("kind", `String "secret_state");
                                  ("configured", `Bool false);
                                  ("masked", `String "");
                                  ("source", `String "unset") ] );
                            ("default_value", `Null);
                            ("provenance", `String "project");
                            ("value_state", `String "written_unlike_shipped");
                            ("shipped_value", `String "sk-RAW-SHIPPED-LEAK");
                            ("reload_scope", `String "hot_reload") ] ] ) ] ] ) ]
  in
  Alcotest.(check bool) "raw secret in shipped_value fails decode" true
    (Result.is_error (Wire_config.decode_config_schema bad_shipped_secret));

  (* 4. Board sort cycle *)
  let cycled =
    let rec go n cur acc =
      if n <= 0 then List.rev acc
      else
        let nxt = Wire_board.next_board_sort cur in
        go (n - 1) nxt (Wire_board.board_sort_to_string nxt :: acc)
    in
    go 5 Wire_board.Sort_recent []
  in
  Alcotest.(check (list string)) "board_sort cycles all 5 canonical values"
    [ "hot"; "trending"; "updated"; "discussed"; "recent" ] cycled;
  Alcotest.(check bool) "board_sort rejects unknown string" true
    (Option.is_none (Wire_board.board_sort_of_string "bogus"));

  (* 5. Wire_runtime closed classifiers *)
  (match Wire_runtime.classify_window_provider_label "Weekly" with
  | Wire_runtime.Window_label_weekly -> ()
  | Wire_runtime.Window_label_session
  | Wire_runtime.Window_label_daily
  | Wire_runtime.Window_label_monthly
  | Wire_runtime.Window_label_other _ ->
      Alcotest.fail "expected Window_label_weekly");
  (match Wire_runtime.classify_setup_support "unsupported" with
  | Wire_runtime.Setup_unsupported -> ()
  | Wire_runtime.Setup_supported _ ->
      Alcotest.fail "expected Setup_unsupported");

  (* 6. Wire_infra closed classifiers *)
  (match Wire_infra.classify_pr_entry_state "read" with
  | Wire_infra.Pr_entry_read -> ()
  | Wire_infra.Pr_entry_failed | Wire_infra.Pr_entry_other _ ->
      Alcotest.fail "expected Pr_entry_read");
  (match Wire_infra.classify_pr_checks_state "failing" with
  | Wire_infra.Checks_failing -> ()
  | Wire_infra.Checks_passing
  | Wire_infra.Checks_running
  | Wire_infra.Checks_other _ ->
      Alcotest.fail "expected Checks_failing");
  (match Wire_infra.classify_pr_mergeable_state "conflicting" with
  | Wire_infra.Mergeable_conflicting -> ()
  | Wire_infra.Mergeable_other _ ->
      Alcotest.fail "expected Mergeable_conflicting");
  (match Wire_infra.classify_pr_review_state "approved" with
  | Wire_infra.Review_approved -> ()
  | Wire_infra.Review_changes_requested | Wire_infra.Review_other _ ->
      Alcotest.fail "expected Review_approved");
  (match Wire_infra.classify_pr_head_review_state "not_reviewed_on_head" with
  | Wire_infra.Head_not_reviewed -> ()
  | Wire_infra.Head_review_other _ ->
      Alcotest.fail "expected Head_not_reviewed");
  match Wire_infra.classify_pulls_reader_state "ready" with
  | Wire_infra.Reader_ready -> ()
  | Wire_infra.Reader_other _ -> Alcotest.fail "expected Reader_ready"

(* Query.dashboardTools reads [visibility] and [requiredPermission] on
   each inventory row. A null field is not reported; a string the TUI does not
   know is unreadable on that row only so the catalog still decodes every row;
   a non-string JSON kind fails ATD decode cleanly. The exact permission each
   server string reads as is checked against the server in
   test_server_wire_roundtrip. *)
let test_tools_dashboard_access_fields () =
  let tools_path = Wire_runtime.dashboard_tools_path () in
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
      ; "domain", `Null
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
                  [ "__typename", `String "DashboardToolsReady"
                  ; "totalCalls", `Int calls
                  ; "distinctToolsCalled", `Int (if calls = 0 then 0 else 1)
                  ; "registeredCount", `Int (List.length tools)
                  ; "tools", `List tools
                  ; "effectiveKeeperSurface", `Null
                  ; "volumeGcSummary", `Null
                  ; "keeperCleanupSummary", `Null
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
  let read rows = Wire_runtime.decode_tools_dashboard ~observed_at:t0 (wrap_ready ~calls:3 rows) in
  let zero = tool "alias" 1 (`Float 0.) and unknown = tool "owner" 0 `Null in
  let alias = List.hd (expect_ok "measured" (read [zero])).entries in
  Alcotest.(check (option (float 0.))) "a real zero p95" (Some 0.)
    (Observed.to_option (Wire_runtime.tool_p95 alias));
  Alcotest.(check (option (float 0.))) "a deferred call leaves the denominator" (Some 50.)
    (Observed.to_option (Wire_runtime.tool_failure_percent alias));
  let owner = List.hd (expect_ok "untimed" (read [unknown])).entries in
  Alcotest.(check bool) "calls remain known without a percentile" true
    (Observed.to_option (Wire_runtime.tool_calls owner) = Some 3
     && Wire_runtime.tool_p95 owner = Observed.absent);
  List.iter (fun rows -> ignore (expect_err "contradictory usage" (read rows)))
    [[zero; zero]; [zero; unknown]; [tool "alias" 4 (`Float 1.)]; [tool "alias" 0 (`Float 1.)];
     [tool "alias" 1 `Null]; [tool "alias" 1 (`Float (-1.))]];
  let dash =
    expect_ok "decode_tools_dashboard with per-tool access fields"
      (Wire_runtime.decode_tools_dashboard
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
        (fun (e : Wire_runtime.tool_catalog_entry) -> String.equal e.name name)
        dash.entries
    with
    | Some e -> e
    | None -> Alcotest.failf "row %s missing" name
  in
  let state = function
    | Wire_runtime.Field_reported _ -> "reported"
    | Wire_runtime.Field_not_reported -> "not reported"
    | Wire_runtime.Field_unreadable _ -> "unreadable"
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
  let unassigned = row "masc_board_probe" in
  Alcotest.(check bool) "a name prefix cannot supply a missing group" true
    (unassigned.domain = None && unassigned.family = None);
  check_states "masc_board_probe" ~visibility:"not reported" ~permission:"not reported";
  check_states "unknown" ~visibility:"unreadable" ~permission:"unreadable";
  Alcotest.(check bool) "default reads as Visibility_default" true
    ((row "listed").visibility
    = Wire_runtime.Field_reported Wire_runtime.Visibility_default);
  Alcotest.(check bool) "hidden reads as Visibility_hidden" true
    ((row "hidden").visibility
    = Wire_runtime.Field_reported Wire_runtime.Visibility_hidden);
  (match
     Wire_runtime.decode_tools_dashboard
       ~observed_at:(Clock.Mono.of_ns 10_000_000_000L)
       (wrap_ready
          [ mk_tool ~name:"wrong_kind" ~visibility:(`Bool true)
              ~permission:(`Int 3)
          ])
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "non-string visibility/permission must fail ATD decode")

(* The disk's level is the server's judgement. A used share the server calls
   fine is fine, and a judgement this build does not know, or none, is
   unread and alerts. *)
let test_host_storage_follows_the_server_judgement () =
  let disk status =
    `Assoc
      ((match status with Some s -> [ ("status", `String s) ] | None -> [])
      @ [
          ("storage_space_exhaustion_observations_total", `Int 0);
          ("filesystem", `Assoc [ ("capacity_percent", `Float 96.0) ]);
        ])
  in
  let parsed label status =
    match Wire_infra.parse_host_storage (disk status) with
    | Some hs -> hs
    | None -> Alcotest.fail ("expected host storage for " ^ label)
  in
  let fine = parsed "ok" (Some "ok") in
  Alcotest.(check bool) "96% the server calls fine is not alert" false
    (Wire_infra.host_storage_is_alert fine);
  Alcotest.(check bool) "96% the server calls fine is not critical" false
    (Wire_infra.host_storage_is_critical fine);
  let critical = parsed "critical" (Some "critical") in
  Alcotest.(check bool) "critical is critical" true
    (Wire_infra.host_storage_is_critical critical);
  let unread = parsed "unavailable" (Some "unavailable") in
  Alcotest.(check bool) "an unread disk alerts" true
    (Wire_infra.host_storage_is_alert unread);
  Alcotest.(check bool) "an unread disk is not critical" false
    (Wire_infra.host_storage_is_critical unread);
  let silent = parsed "no status" None in
  Alcotest.(check bool) "no judgement alerts" true
    (Wire_infra.host_storage_is_alert silent)

(* Whether an ENOSPC is recent is the server's call ([health_status]); the
   TUI does not time the window by its own clock. *)
let test_host_storage_enospc_recency_and_voice_rms () =
  let recent_json =
    `Assoc
      [
        ("status", `String "ok");
        ("health_status", `String "exhausted_enospc");
        ("storage_space_exhaustion_observations_total", `Int 2);
        ( "filesystem",
          `Assoc
            [
              ("mounted_on", `String "/data");
              ("available_bytes", `Int 50_000_000_000);
              ("total_bytes", `Int 100_000_000_000);
              ("capacity_percent", `Float 50.0);
            ] );
      ]
  in
  let stale_json =
    `Assoc
      [
        ("status", `String "ok");
        ("health_status", `String "healthy");
        ("storage_space_exhaustion_observations_total", `Int 3);
        ( "filesystem",
          `Assoc
            [
              ("mounted_on", `String "/data");
              ("available_bytes", `Int 60_000_000_000);
              ("total_bytes", `Int 100_000_000_000);
              ("capacity_percent", `Float 40.0);
            ] );
      ]
  in
  let high_cap_json =
    `Assoc
      [
        ("status", `String "warning");
        ("storage_space_exhaustion_observations_total", `Int 0);
        ( "filesystem",
          `Assoc
            [
              ("capacity_percent", `Float 88.0);
            ] );
      ]
  in
  (match Wire_infra.parse_host_storage recent_json with
  | None -> Alcotest.fail "expected recent host storage"
  | Some hs ->
      Alcotest.(check bool) "recent ENOSPC triggers critical" true
        (Wire_infra.host_storage_is_critical hs);
      Alcotest.(check bool) "recent ENOSPC triggers alert" true
        (Wire_infra.host_storage_is_alert hs));
  (match Wire_infra.parse_host_storage stale_json with
  | None -> Alcotest.fail "expected stale host storage"
  | Some hs ->
      Alcotest.(check int) "stale count preserved" 3 hs.enospc_observations;
      Alcotest.(check bool) "a count the server calls healthy is not recent" false
        (Wire_infra.host_storage_has_recent_enospc hs);
      Alcotest.(check bool) "stale ENOSPC on healthy disk is not critical" false
        (Wire_infra.host_storage_is_critical hs);
      Alcotest.(check bool) "stale ENOSPC on healthy disk is not alert" false
        (Wire_infra.host_storage_is_alert hs));
  (match Wire_infra.parse_host_storage high_cap_json with
  | None -> Alcotest.fail "expected high capacity host storage"
  | Some hs ->
      Alcotest.(check bool) "88% is alert" true
        (Wire_infra.host_storage_is_alert hs);
      Alcotest.(check bool) "88% is not critical" false
        (Wire_infra.host_storage_is_critical hs));
  (* Voice PCM16 RMS level & platform argv *)
  let silence = Bytes.make 64 '\000' in
  Alcotest.(check (float 1e-6)) "silence RMS is 0.0" 0.0
    (Voice_runner.rms_level_of_pcm16_le silence ~offset:0 ~len:64);
  let loud = Bytes.create 64 in
  for i = 0 to 31 do
    Bytes.set loud (i * 2) '\xff';
    Bytes.set loud ((i * 2) + 1) '\x7f'
  done;
  let loud_rms = Voice_runner.rms_level_of_pcm16_le loud ~offset:0 ~len:64 in
  Alcotest.(check bool) "full-scale PCM16 RMS is high and bounded <= 1.0" true
    (loud_rms > 0.9 && loud_rms <= 1.0);
  let pulse_argv =
    Voice_runner.build_record_argv_for_platform
      ~platform:Voice_runner.Audio_linux_pulse
      ~kind:Voice_runner.Recorder_ffmpeg
      ~bin_path:"/usr/bin/ffmpeg"
      ~device:None
      ~out_path:"/tmp/test.wav"
  in
  Alcotest.(check bool) "Linux pulse ffmpeg argv uses pulse format" true
    (Array.exists (String.equal "pulse") pulse_argv)

(* A Discord reply is text, files with or without text, or one voice message.
   The text-only request keeps the fields it had before files. *)
let test_discord_reply_body_wire () =
  let open Wire_discord_reply in
  let file ?(mime_type = "image/png") tag : Wire_attachment.t =
    let id = Printf.sprintf "att_%064d" tag in
    { id; attachment_id = id; sha256 = None;
      url = "/api/v1/attachments/" ^ id; mime_type;
      kind = Wire_attachment.Kind_image; bytes = 8; width = None;
      height = None; filename = None; origin = None; retention = None }
  in
  let workspace : Wire_common.expected_workspace =
    { base_path = "/workspace"; masc_root = "/workspace/.masc" }
  in
  let target =
    { keeper = "alpha"; chat_id = "row";
      origin =
        { guild_id = Some "100000"; channel_id = "100002";
          original_message_id = "100003" } }
  in
  let sent body =
    Yojson.Safe.to_string
      (encode ~workspace (Send { target; operation_id = "op"; body }))
  in
  let receipt outcome =
    decode (Status { target; operation_id = "op" })
      (`Assoc ([ "operation_id", `String "op"; "keeper_name", `String target.keeper;
                "chat_id", `String target.chat_id; "channel_id", `String target.origin.channel_id;
                "original_message_id", `String target.origin.original_message_id ] @ outcome))
  in
  let delivered id = receipt [ "state", `String "delivered"; "message_id", `String id ] in
  let maximum = "18446744073709551615" in
  Alcotest.(check bool) "largest unsigned message ID" true (delivered maximum = Ok (Delivered maximum));
  List.iter (fun id ->
    Alcotest.(check bool) "invalid receipt ID" true (Result.is_error (delivered id)))
    [ "0"; "0123"; "18446744073709551616" ];
  let receipt reason = receipt [ "state", `String "refused"; "reason", `String reason ] in
  Alcotest.(check bool) "a locally refused request never reached Discord" true
    (receipt "local_request_refused" = Ok (Refused Local_request_refused));
  Alcotest.(check bool) "a Discord rejection stays distinct" true
    (receipt "discord_rejected" = Ok (Refused Discord_rejected));
  let wire fields =
    Yojson.Safe.to_string
      (`Assoc
         ([ ("expected_workspace", Wire_common.encode_expected_workspace workspace);
            ("operation_id", `String "op");
            ("keeper_name", `String "alpha");
            ("chat_id", `String "row") ]
          @ fields))
  in
  let ids (files : Wire_attachment.t list) =
    `List
      (List.map (fun (f : Wire_attachment.t) -> `String f.attachment_id) files)
  in
  let refusal = function
    | Empty_reply -> "empty"
    | Too_many_files -> "too many"
    | Repeated_file f -> "repeated " ^ f.attachment_id
    | Voice_needs_one_file -> "voice needs one file"
    | Voice_carries_no_text -> "voice carries no text"
    | Voice_needs_audio f -> "voice needs audio " ^ f.attachment_id
  in
  let body ~content ~delivery files =
    match make_body ~content ~delivery files with
    | Ok body -> body
    | Error error -> Alcotest.failf "refused: %s" (refusal error)
  in
  let refused label expected ~content ~delivery files =
    match make_body ~content ~delivery files with
    | Ok _ -> Alcotest.failf "%s: accepted" label
    | Error error -> Alcotest.(check string) label expected (refusal error)
  in
  Alcotest.(check string) "text keeps its whitespace and names no file field"
    (wire [ ("content", `String "  reply  ") ])
    (sent (body ~content:"  reply  " ~delivery:As_files []));
  let first = file 1 and second = file 2 in
  Alcotest.(check string) "files keep their order beside the text"
    (wire
       [ ("content", `String "see");
         ("attachment_ids", ids [ first; second ]) ])
    (sent (body ~content:"see" ~delivery:As_files [ first; second ]));
  Alcotest.(check string) "blank text beside files is the empty string"
    (wire [ ("content", `String ""); ("attachment_ids", ids [ first ]) ])
    (sent (body ~content:"  \n " ~delivery:As_files [ first ]));
  List.iteri
    (fun index mime_type ->
      let sound = file ~mime_type (100 + index) in
      Alcotest.(check string) ("voice message of " ^ mime_type)
        (wire
           [ ("content", `String "");
             ("attachment_ids", ids [ sound ]);
             ("as_voice_message", `Bool true) ])
        (sent (body ~content:"  " ~delivery:As_voice_message [ sound ])))
    [ "audio/mpeg"; "audio/wav"; "audio/ogg"; "audio/mp4"; "audio/webm" ];
  let many count = List.init count (fun index -> file (index + 1)) in
  Alcotest.(check int) "the most files one reply carries" max_files
    (List.length
       (body_files (body ~content:"" ~delivery:As_files (many max_files))));
  refused "one file more than the limit" "too many" ~content:""
    ~delivery:As_files (many (max_files + 1));
  refused "blank text and no file" "empty" ~content:"   " ~delivery:As_files [];
  refused "the same attachment id twice" ("repeated " ^ first.attachment_id)
    ~content:"x" ~delivery:As_files [ first; second; first ];
  let sound = file ~mime_type:"audio/ogg" 3 in
  refused "voice without a file" "voice needs one file" ~content:""
    ~delivery:As_voice_message [];
  refused "voice with two files" "voice needs one file" ~content:""
    ~delivery:As_voice_message [ sound; file ~mime_type:"audio/wav" 4 ];
  refused "voice with text" "voice carries no text" ~content:"hi"
    ~delivery:As_voice_message [ sound ];
  let midi = file ~mime_type:"audio/midi" 5 in
  refused "MIDI is not sound" ("voice needs audio " ^ midi.attachment_id)
    ~content:"" ~delivery:As_voice_message [ midi ];
  refused "an image is not sound" ("voice needs audio " ^ first.attachment_id)
    ~content:"" ~delivery:As_voice_message [ first ]

let () =
  Alcotest.run "masc_tui_v2_protocol_net"
    [
      ( "protocol"
      , [
          Alcotest.test_case "wire_common" `Quick test_wire_common;
          Alcotest.test_case "discord reply body wire" `Quick
            test_discord_reply_body_wire;
          Alcotest.test_case "tool_result_ready_and_trace_tools_dedup" `Quick
            test_tool_result_ready_and_trace_tools_dedup;
          Alcotest.test_case "layer3_repos_pulls_observation_and_board_meta" `Quick
            test_layer3_repos_pulls_observation_and_board_meta;
          Alcotest.test_case "keeper_diagnostics_turn_failure_streak" `Quick
            test_keeper_diagnostics_turn_failure_streak;
          Alcotest.test_case "layer2_keeper_diagnostics_runtime_standings_and_observer"
            `Quick test_layer2_keeper_diagnostics_runtime_standings_and_observer;
          Alcotest.test_case "unfold_json_strings_bounded" `Quick
            test_unfold_json_strings_bounded;
          Alcotest.test_case "wire_fleet" `Quick test_wire_fleet;
          Alcotest.test_case "queued operation pages" `Quick test_chat_queue_pages;
          Alcotest.test_case "agui_chat_stream_and_history_provenance" `Quick
            test_agui_chat_stream_and_history_provenance;
          Alcotest.test_case "chat_history_speaker" `Quick
            test_chat_history_speaker;
          Alcotest.test_case "wire_chat_journal refusals" `Quick
            test_wire_chat_journal_refusals;
          Alcotest.test_case "goal, task, approval and candle wires" `Quick test_wire_work;
          Alcotest.test_case "verification outcomes and evidence reads" `Quick
            test_verification_outcome_and_evidence;
          Alcotest.test_case "board, wiki and memory wires" `Quick test_wire_knowledge;
          Alcotest.test_case "wiki lint embed kinds and tally" `Quick
            test_wiki_lint_embed_kinds_and_tally;
          Alcotest.test_case "wire_runtime" `Quick test_wire_runtime;
          Alcotest.test_case "account cost state: credit and quota windows" `Quick
            test_account_cost_state_credit_and_quota;
          Alcotest.test_case "wire_infra" `Quick test_wire_infra;
          Alcotest.test_case "wire_config" `Quick test_wire_config;
          Alcotest.test_case "wire_observer" `Quick test_wire_observer;
          Alcotest.test_case "wire_observer dataset names" `Quick
            test_wire_observer_dataset_names;
          Alcotest.test_case "wire_observer observation topic this build lacks"
            `Quick test_wire_observer_unknown_observation_topic;
          Alcotest.test_case "wire_observer keeper_chat_operation_event" `Quick
            test_wire_observer_keeper_chat_operation_event;
          Alcotest.test_case "wire_observer agent_core payload shapes" `Quick
            test_wire_observer_agent_core_payload_shapes;
          Alcotest.test_case "live_round1_board_and_planning" `Quick
            test_live_round1_wire_payloads;
          Alcotest.test_case "round2_wire_regressions_P1_1_3_4" `Quick
            test_round2_wire_regressions;
          Alcotest.test_case "round3_wire_config_unset_sentinels" `Quick
            test_round3_wire_config_unset_sentinels;
          Alcotest.test_case "v25_data_pipeline_decoders" `Quick
            test_v25_data_pipeline_decoders;
          Alcotest.test_case "keeper_efficiency_wire" `Quick
            test_keeper_efficiency_wire;
          Alcotest.test_case "P1-7 wire_fleet offline vs failing SSOT" `Quick
            test_p1_7_wire_fleet_offline_vs_failing_ssot;
          Alcotest.test_case "Memory OS internals, effort labels, capability keys & setup codecs" `Quick
            test_tui_memory_os_and_runtime_setup_codecs;
          Alcotest.test_case "Account removal preview codec" `Quick
            test_account_removal_preview_codec;
          Alcotest.test_case "Keeper memory facts, activity (8 kinds) & v19 health fleet codecs" `Quick
            test_keeper_memory_facts_activity_and_health_decoders;
          Alcotest.test_case "Feature Wave 1: Artifacts, Browser clients/tabs, Lane Addons & observer routing" `Quick
            test_feature_wave1_wire_decoders;
          Alcotest.test_case "Connector binding rows: Discord server targets, stances & unbind body" `Quick
            test_connector_server_rows_decode;
          Alcotest.test_case "Feature Wave 3: Harness, Verification Evidence, Code/Git, Memory, Keeper Logs & Identity, Addons Catalog, Connector Names" `Quick
            test_wave3_live_wire_codecs;
          Alcotest.test_case "Feature Wave 4 Layer 1: Turn Flow, Memory OS snapshot, Checkpoints, Operator Note & AG-UI Retry/Progress" `Quick
            test_wave4_layer1_wire_codecs;
          Alcotest.test_case "Feature Wave 4 Layer 2: HITL Gate Policy/Rules/Modes/Retry/Recovery, Tool Quality, Waiting Inventory & Stateless MCP 2026-07-28" `Quick
            test_wave4_layer2_wire_codecs;
          Alcotest.test_case "Board-attention status wire" `Quick
            test_board_attention_status_wire;
          Alcotest.test_case "Keeper waiting inventory wire" `Quick
            test_keeper_waiting_inventory_wire;
          Alcotest.test_case "Keeper tool stats wire" `Quick
            test_keeper_tool_stats_wire;
          Alcotest.test_case "Keeper turn records wire" `Quick
            test_keeper_turn_records_wire;
          Alcotest.test_case "Keeper checkpoints wire" `Quick
            test_keeper_checkpoints_wire;
          Alcotest.test_case "Keeper metrics wire" `Quick
            test_keeper_metrics_wire;
          Alcotest.test_case "Feature Wave 4 Layer 3: Skills Editor/CRUD, Async Requests, Prompts, Presets & Runtime Params" `Quick
            test_wave4_layer3_wire_codecs;
          Alcotest.test_case "Feature Wave 4 Layer 4: Runtime Lanes CRUD, Exact Run Detail, Verifiers, Add-ons & Browser Operator" `Quick
            test_wave4_layer4_wire_codecs;
          Alcotest.test_case "Keeper lifecycle wire codecs (paths, directives, 202 partial, replies)" `Quick
            test_keeper_lifecycle_wire_codecs;
          Alcotest.test_case "R2-PR7 closed sum wire decoders & classifiers" `Quick
            test_r2_pr7_closed_sum_decoders;
          Alcotest.test_case "Host storage ENOSPC recency & Voice RMS/Linux argv" `Quick
            test_host_storage_enospc_recency_and_voice_rms;
          Alcotest.test_case "Host storage level follows the server's judgement" `Quick
            test_host_storage_follows_the_server_judgement;
          Alcotest.test_case "tools dashboard: visibility and requiredPermission per row" `Quick
            test_tools_dashboard_access_fields;
          Alcotest.test_case "Connector location wire decoding (Wire_fleet & Wire_observer)" `Quick
            test_connector_location_wire_decoding;
        ] );
      ( "net"
      , [
          Alcotest.test_case "ui_bus_coalesce_and_512_gap" `Quick test_ui_bus;
          Alcotest.test_case "ui_bus retains final receipts through overflow" `Quick
            test_ui_bus_preserves_ordered_receipts;
          Alcotest.test_case "ui_bus_concurrent_no_lost_wakeup" `Quick
            test_ui_bus_concurrent_no_lost_wakeup;
          Alcotest.test_case "sse_hub_diff_and_http_409" `Quick
            test_sse_hub_and_http_client;
          Alcotest.test_case "timeout_diagnostics_and_sanitization" `Quick
            test_timeout_diagnostics_and_sanitization;
          Alcotest.test_case "conditional GET revalidates the stored response" `Quick test_revalidated_get;
          Alcotest.test_case "get_raw ETag 304, gzip decode, mutation & scope isolation" `Quick
            test_get_raw_etag_and_gzip;
          Alcotest.test_case "io_domain_isolation_and_shutdown" `Quick
            test_io_domain_isolation_and_shutdown;
          Alcotest.test_case "worker_pool_and_voice_runner" `Quick
            test_worker_and_voice_runner;
        ] );
    ]
