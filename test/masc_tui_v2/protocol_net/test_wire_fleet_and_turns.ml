open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_net
open Test_protocol_net_fixture

(* 2. Query.dashboardShell, Fleet_stream, turns, chat allowlist & history *)
let test_wire_fleet () =
  let shell_json =
    parse_json
      {|{
        "data": {
          "dashboardShell": {
            "generatedAt": "2026-11-21T18:04:28Z",
            "status": { "project": "masc-mcp", "version": "0.78.0" },
            "scorecard24h": {
              "tasksDone24h": 14,
              "tasksDone24hByAssignee": [
                { "assigneeName": "review-alpha", "done24h": 14 }
              ],
              "tasksDoneTotal": 120,
              "tasksInProgress": 3,
              "tasksClaimed": 1,
              "tasksAwaitingVerification": 2,
              "tasksTodo": 5,
              "tasksCancelled": 0,
              "verificationsPassed24h": null,
              "verificationsRejected24h": null,
              "boardPosts24h": null,
              "turns24h": null,
              "turns24hCoverage": {
                "asOf": 1795252000.0, "windowStart": 1795167000.0,
                "targetKeepers": 4, "invalidDeclarations": 1, "observedKeepers": 2,
                "completeKeepers": 1, "latestKnownSince": 1795251400.0, "observedTurns": 0, "slotTurns": null
              },
              "cost24hUsd": null
            },
            "keeperDirectory": { "groups": [
              { "group": "review", "keeperCount": 2, "keepers": ["review-alpha", "review-beta"] },
              { "group": "wkbl", "keeperCount": 1, "keepers": ["wkbl-growth"] },
              { "group": null, "keeperCount": 1, "keepers": ["unassigned"] }
            ] }
          }
        }
      }|}
  in
  let shell = expect_ok "dashboard shell" (Wire_dashboard_shell.decode_dashboard_shell ~observed_at:t0 shell_json) in
  Alcotest.(check (option int)) "scorecard tasks_done_24h" (Some 14)
    (Observed.to_option shell.scorecard_24h.tasks_done_24h);
  let partial = Option.get (Observed.to_option shell.scorecard_24h.turns_coverage) in
  Alcotest.(check (option int)) "partial zero is measured" (Some 0) partial.observed_turns;
  Alcotest.(check (option int)) "partial zero is not a total" None
    (Observed.to_option shell.scorecard_24h.turns_24h);
  Alcotest.(check int) "a rejected declaration stays visible" 1 partial.invalid_declarations;
  Alcotest.(check (list (option string))) "shell group identities"
    [ Some "review"; Some "wkbl"; None ]
    (List.map (fun (row : Wire_dashboard_shell.shell_group) -> row.group) (Option.get shell.groups));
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
            ; "bootRefusal", `Null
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
    (expect_ok "roster" (Wire_keepers_roster.decode_keepers_roster ~observed_at:t0 roster_json))
      .keepers
  in
  let companies = Keeper_companies.group_by_company keepers in
  Alcotest.(check (list string)) "company grouping uses server group only"
    [ "wkbl-startup"; "Other" ]
    (List.map (fun (c : Keeper_companies.company_group) -> c.company) companies);
  let other_group =
    List.find
      (fun (c : Keeper_companies.company_group) -> String.equal c.company "Other")
      companies
  in
  Alcotest.(check (list string)) "ungrouped dash-prefix keepers stay in Other"
    [ "review-alpha"; "review-beta"; "solo-scout" ]
    (List.map
       (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
       other_group.keepers);
  (* Real Fleet_stream events: snapshot, changed, unavailable_snapshot, degraded *)
  let fleet_snap =
    expect_ok "fleet snapshot"
      (Wire_fleet_stream.decode_fleet_stream_event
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
  | Wire_fleet_stream.Fleet_snapshot { revision = 3; degraded = None; _ } -> ()
  | Wire_fleet_stream.Fleet_snapshot _ | Wire_fleet_stream.Fleet_changed _
  | Wire_fleet_stream.Fleet_unavailable_snapshot _ | Wire_fleet_stream.Fleet_degraded _ ->
      Alcotest.fail "expected Fleet_snapshot");
  let fleet_unavail =
    expect_ok "fleet unavailable_snapshot"
      (Wire_fleet_stream.decode_fleet_stream_event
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
  | Wire_fleet_stream.Fleet_unavailable_snapshot
      { revision = 4; degradation = { reason = "store_unreadable"; _ }; _ } ->
      ()
  | Wire_fleet_stream.Fleet_snapshot _ | Wire_fleet_stream.Fleet_changed _
  | Wire_fleet_stream.Fleet_unavailable_snapshot _ | Wire_fleet_stream.Fleet_degraded _ ->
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
  let turns = expect_ok "keeper turns" (Wire_keeper_turns.decode_keeper_turns turns_json) in
  Alcotest.(check int) "2 turn rows" 2 (List.length turns);
  Alcotest.(check (option string)) "keeperTurns observerInstanceId" (Some "obs-1")
    (Wire_keeper_turns.keeper_turns_observer_instance_id turns_json);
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
       (Wire_keeper_turns.decode_keeper_turns turns_with_preview_json)
   with
  | [
      {
        keeper_name = "e-masc-the-leader";
        chat_control_token = Some "ctrl-9";
        state = Wire_keeper_turns.Turn_active turn;
      };
    ] -> (
      Alcotest.(check bool) "autonomous lane decoded" true
        (Wire_keeper_turns.equal_turn_lane turn.lane Wire_keeper_turns.Lane_proactive);
      Alcotest.(check (option string)) "turn_ref decoded" (Some "trace-1#15206")
        turn.turn_ref;
      match turn.preview with
      | Some prev -> (
          Alcotest.(check bool) "preview activity decoded" true
            (Wire_keeper_turns.equal_turn_preview_activity prev.activity
               Wire_keeper_turns.Preview_waiting);
          Alcotest.(check (option string)) "preview last_tool decoded"
            (Some "Execute") prev.last_tool;
          Alcotest.(check string) "preview text_tail decoded"
            "Checking test fixtures\nnext line" prev.text_tail;
          match prev.preparation with
          | Some prep ->
              Alcotest.(check bool) "preparation phase decoded" true
                (Wire_keeper_turns.equal_turn_preparation_phase prep.phase
                   Wire_keeper_turns.Prep_prompt);
              Alcotest.(check bool) "preparation state decoded" true
                (Wire_keeper_turns.equal_turn_preparation_state prep.state
                   Wire_keeper_turns.Prep_active)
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
    (Result.is_error (Wire_keeper_turns.decode_keeper_turns bad_activity_json));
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
    (Result.is_error (Wire_keeper_turns.decode_keeper_turns bad_prep_json));
  (* Strict allowlist on POST /api/v1/keepers/chat/stream *)
  let steer_json =
    Wire_chat_submit.encode_chat_submit_request
      {
        request_id = "op-123";
        keeper_name = "wkbl-growth";
        message = "Focus on Q4 launch";
        origin = Wire_chat_submit.Origin_bare;
        mode =
          Wire_chat_submit.Steer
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
    Wire_chat_submit.encode_chat_submit_request
      {
        request_id = "op-124";
        keeper_name = "wkbl-growth";
        message = "Queue me";
        origin = Wire_chat_submit.Origin_bare;
        mode = Wire_chat_submit.Follow_up;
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
      (Wire_chat_history.decode_chat_history
         (parse_json
            {|[{"id":"m-1","role":"user","content":"hi","ts":1795252000.0}]|}))
  in
  Alcotest.(check int) "1 chat msg" 1 (List.length hist);
  let page =
    expect_ok "chat history page"
      (Wire_chat_history.decode_chat_history_page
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

let test_p1_7_wire_fleet_offline_vs_failing_ssot () =
  let mk ~name ~health ~paused ~keepalive_running : Wire_keepers_roster.keeper_summary =
    {
      name;
      group = Some "MASC Core";
      company = "MASC Core";
      health;
      paused;
      keepalive_running;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "sonnet";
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
      mk ~name:"k-working" ~health:Wire_keepers_roster.Keeper_working ~paused:false
        ~keepalive_running:true;
      mk ~name:"k-healthy" ~health:Wire_keepers_roster.Keeper_healthy ~paused:false
        ~keepalive_running:true;
      mk ~name:"k-degraded" ~health:Wire_keepers_roster.Keeper_degraded ~paused:false
        ~keepalive_running:true;
      (* Live 8935 bug: failing keeper with keepalive_running=true MUST NOT inflate running_count *)
      mk ~name:"k-failing" ~health:Wire_keepers_roster.Keeper_failing ~paused:false
        ~keepalive_running:true;
      (* Ordinary stopped/offline keepers MUST NOT inflate failing_count or running_count *)
      mk ~name:"k-offline-1" ~health:Wire_keepers_roster.Keeper_offline ~paused:false
        ~keepalive_running:false;
      mk ~name:"k-offline-2" ~health:Wire_keepers_roster.Keeper_offline ~paused:false
        ~keepalive_running:true;
      mk ~name:"k-paused" ~health:Wire_keepers_roster.Keeper_paused ~paused:true
        ~keepalive_running:false;
      (* Verifier #243 finding 4: paused=true must match Fleet_store.fleet_health_counts precedence
         without double-counting into working_count or failing/offline into paused_count. *)
      mk ~name:"k-work-paused" ~health:Wire_keepers_roster.Keeper_working ~paused:true
        ~keepalive_running:true;
      mk ~name:"k-fail-paused" ~health:Wire_keepers_roster.Keeper_failing ~paused:true
        ~keepalive_running:false;
      mk ~name:"k-off-paused" ~health:Wire_keepers_roster.Keeper_offline ~paused:true
        ~keepalive_running:false;
    ]
  in
  let groups = Keeper_companies.group_by_company keepers in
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

let test_keeper_lifecycle_wire_codecs () =
  (* Path encoding including special characters *)
  Alcotest.(check string) "boot path plain"
    "/api/v1/keepers/alpha-1/boot"
    (Wire_keeper_lifecycle.keeper_lifecycle_path ~keeper:"alpha-1" Wire_keeper_lifecycle.Keeper_boot);
  Alcotest.(check string) "boot path percent-encodes special chars"
    "/api/v1/keepers/ops%20team%2F1%25/boot"
    (Wire_keeper_lifecycle.keeper_lifecycle_path ~keeper:"ops team/1%"
       Wire_keeper_lifecycle.Keeper_boot);
  Alcotest.(check string) "shutdown path percent-encodes special chars"
    "/api/v1/keepers/ops%20team%2F1/shutdown"
    (Wire_keeper_lifecycle.keeper_lifecycle_path ~keeper:"ops team/1"
       Wire_keeper_lifecycle.Keeper_shutdown);
  Alcotest.(check string) "directive path percent-encodes special chars"
    "/api/v1/keepers/ops%20team%2F1/directive"
    (Wire_keeper_lifecycle.keeper_lifecycle_path ~keeper:"ops team/1"
       Wire_keeper_lifecycle.Keeper_wakeup);
  let ws : Wire_common.expected_workspace = { base_path = "/tmp/ws"; masc_root = "/tmp/ws/.masc" } in
  let wake =
    Wire_keeper_lifecycle.encode_keeper_lifecycle_body ~expected_workspace:ws
      Wire_keeper_lifecycle.Keeper_wakeup
  in
  Alcotest.(check bool) "wakeup addresses the observed workspace" true
    (Yojson.Safe.Util.member "action" wake = `String "wakeup"
     && Yojson.Safe.Util.member "expected_workspace" wake = Wire_common.encode_expected_workspace ws);
  let pause_ws =
    Wire_keeper_lifecycle.encode_keeper_lifecycle_body ~expected_workspace:ws
      Wire_keeper_lifecycle.Keeper_pause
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
    Wire_keeper_lifecycle.encode_keeper_lifecycle_body ~expected_workspace:ws
      (Wire_keeper_lifecycle.Keeper_resume { operator_operation_id = "op-123" })
  in
  Alcotest.(check string) "resume action" "resume"
    (match Yojson.Safe.Util.member "action" resume_ws with
    | `String s -> s
    | _ -> "");
  Alcotest.(check string) "resume operator_operation_id" "op-123"
    (match Yojson.Safe.Util.member "operator_operation_id" resume_ws with
    | `String s -> s
    | _ -> "");
  let open Wire_keeper_lifecycle in
  let decode op body = decode_keeper_lifecycle_reply ~keeper:"alpha" ~op body in
  let receipt ?(name = "alpha") ?(ok = true) op fields =
    `Assoc (["ok", `Bool ok; "name", `String name; "action", `String (action_name op)] @ fields)
  in
  let confirmed op expected fields =
    Alcotest.(check bool) (action_name op ^ " confirms the server disposition") true
      (decode op (receipt op fields) = Ok expected)
  in
  let rejects op json = Alcotest.(check bool) (action_name op ^ " rejects an unmatched receipt")
      true (Result.is_error (decode op json)) in
  let live = ["already_live", `Bool true; "signalled", `Bool true] in
  confirmed Keeper_boot Already_live live;
  confirmed Keeper_boot Applied ["detail", `String "booted"];
  confirmed Keeper_up Applied ["detail", `Assoc []];
  let clear = Keeper_clear { reason = "new"; preserve_system_prompt = true } in
  let cleared =
    [ "name", `String "alpha"; "reason", `String "new"; "official_client_session_cleared", `Bool true;
      "writers_kept", `List []; "checkpoint_found", `Bool true ]
  in
  let history = [ "preserve_system_prompt", `Bool true; "cleared_message_count", `Int 2 ] in
  let removed =
    [ "undecodable_checkpoint_removed",
      `Assoc [ "checkpoint_path", `String "checkpoint"; "decode_error", `String "corrupt" ] ]
  in
  confirmed clear Applied [ "detail", `Assoc (cleared @ history) ];
  confirmed clear Unreadable_checkpoint_removed [ "detail", `Assoc (cleared @ removed) ];
  let replace key value fields = (key, value) :: List.remove_assoc key fields in
  let complete = cleared @ history in
  List.iter (fun detail -> rejects clear (receipt clear [ "detail", detail ]))
    [ `String "cleared"; `Null; `Assoc []; `Assoc (complete @ removed);
      `Assoc (replace "name" (`String "other") complete);
      `Assoc (replace "reason" (`String "different") complete);
      `Assoc (replace "cleared_message_count" (`Int (-1)) complete);
      `Assoc (replace "checkpoint_found" (`Bool false) complete);
      `Assoc (replace "official_client_session_cleared" (`Bool false) complete);
      `Assoc (replace "preserve_system_prompt" (`Bool false) complete) ];
  confirmed Keeper_reset Applied [];
  confirmed Keeper_wakeup Applied ["signalled", `Bool true];
  confirmed Keeper_shutdown Already_absent ["already_absent", `Bool true];
  let shutdown status = ["operation_id", `String "op-1"; "shutdown_status", `String status] in
  confirmed Keeper_shutdown (Shutdown_submitted "op-1") (shutdown "submitted");
  confirmed Keeper_shutdown (Shutdown_pending "op-1") (shutdown "already_pending");
  let projection phase = ["committed", `Bool true; "projection", `String phase] in
  confirmed Keeper_pause (Pause_committed None) (projection "unregistered");
  Alcotest.(check bool) "an observed pause can coincide with a draining lane" true
    (match decode Keeper_pause (receipt Keeper_pause (projection "draining")) with
     | Ok (Pause_committed (Some _)) -> true
     | _ -> false);
  let resume = Keeper_resume { operator_operation_id = "r-1" } in
  let commit id name =
    [ "operation", `String "resume_owner"; "commit_status", `String "already_committed"
    ; "receipt", `Assoc [ "keeper_name", `String name; "operation", `String "resume_owner"
                        ; "operator_operation_id", `String id; "expected_trace_id", `String "tr-1"
                        ; "requested_at", `Float 4. ] ]
  in
  let partial = ("error", `String "lane offline") :: projection "committed_followup_failed" in
  let body = receipt ~ok:false resume (commit "r-1" "alpha" @ partial) in
  Alcotest.(check bool) "a failed projection still identifies the committed operation"
    true (decode resume body = Ok (Projection_failed "lane offline"));
  Alcotest.(check bool) "a pause can also commit before projection fails"
    true (decode Keeper_pause (receipt ~ok:false Keeper_pause partial)
           = Ok (Projection_failed "lane offline"));
  Alcotest.(check bool) "a confirmed refusal differs from a lost response" true
    (decode Keeper_pause (receipt ~ok:false Keeper_pause
       ["committed", `Bool false; "error", `String "busy"]) = Ok (Rejected "busy"));
  Alcotest.(check bool) "resumed while restarting" true
    (match decode resume (receipt resume (commit "r-1" "alpha" @ projection "restarting")) with
     | Ok (Resume_committed _) -> true | _ -> false);
  List.iter (rejects Keeper_boot)
    [ `Assoc ["ok", `Bool true]; receipt ~name:"beta" Keeper_boot live
    ; receipt Keeper_shutdown live; receipt Keeper_boot ["already_live", `Bool true]
    ; receipt Keeper_boot ["signalled", `Bool true]
    ; receipt Keeper_boot (("error", `String "refused") :: live) ];
  List.iter (fun fields -> rejects Keeper_shutdown (receipt Keeper_shutdown fields))
    [ []; ["already_absent", `Bool false]; ["operation_id", `String "op-1"]
    ; ["shutdown_status", `String "submitted"]; shutdown "gone"
    ; ("already_absent", `Bool true) :: shutdown "submitted" ];
  List.iter (fun op ->
    rejects op (receipt ~ok:false op ["committed", `Bool false; "error", `String "busy"]))
    [Keeper_boot; Keeper_shutdown; Keeper_reset; Keeper_up; Keeper_wakeup;
     Keeper_clear { reason = "new"; preserve_system_prompt = true }; resume];
  rejects Keeper_wakeup (receipt Keeper_wakeup ["signalled", `Bool false]);
  rejects Keeper_pause (receipt Keeper_pause []);
  rejects Keeper_pause (receipt Keeper_pause (projection "running"));
  rejects Keeper_pause (receipt Keeper_pause (projection "unknown"));
  rejects Keeper_pause (receipt ~ok:false Keeper_pause (projection "committed_followup_failed"));
  rejects resume (receipt ~ok:false resume partial);
  rejects resume (receipt ~ok:false resume (commit "r-2" "alpha" @ partial));
  rejects resume (receipt resume (commit "r-1" "beta" @ projection "running"));
  rejects resume (receipt resume (commit "r-1" "alpha" @ projection "paused"));
  (* HTTP 202 Accepted is classified as Ok body (never dropped as HTTP error) *)
  let ep = Http_client.make_endpoint ~host:Host_address.(url_host_of_string loopback_peer) ~port:8935 () in
  let body_202 = Yojson.Safe.to_string body in
  match Http_client.classify_response ep ~status:202 ~body:body_202 with
  | Ok raw -> Alcotest.(check string) "202 body preserved verbatim" body_202 raw
  | Error err ->
      Alcotest.failf "expected HTTP 202 to succeed, got %s"
        (Http_client.http_error_to_string err)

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
            ; "bootRefusal", `Null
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
      (Wire_keepers_roster.decode_keepers_roster_extras roster_json)
  in
  let streak_of name =
    Option.bind (List.assoc_opt name extras.diagnostics)
      (fun (d : Wire_keeper_diagnostics.keeper_diagnostics) -> d.turn_failure_streak)
  in
  Alcotest.(check bool) "a restored streak keeps its count and has no start" true
    (streak_of "restored" = Some { Wire_keeper_diagnostics.count = 63; since_unix = None });
  Alcotest.(check bool) "a streak with a start" true
    (streak_of "started" = Some { Wire_keeper_diagnostics.count = 1; since_unix = Some 1795253000.0 });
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
        Wire_keepers_roster.decode_keepers_roster_extras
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

let test_layer2_keeper_diagnostics_and_observer () =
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
                                  ; "bootRefusal", `Null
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
      (Wire_keepers_roster.decode_keepers_roster_extras roster_json)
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
    = Some { Wire_keeper_diagnostics.count = 4; since_unix = Some 1795253000.0 });
  Alcotest.(check int) "lane_failures decoded" 1 (List.length diag.lane_failures);
  Alcotest.(check bool) "runtime_path_rest status = resting" true
    (match diag.runtime_path_rest with
     | Some r -> String.equal r.status "resting" && Option.is_some r.release_at_unix
     | None -> false);
  let pulse = List.assoc "alpha" extras.turn_pulses in
  let ok_n, rested_n, failed_n =
    Wire_turn_pulse.turn_outcome_breakdown_24h ~now_unix pulse
  in
  Alcotest.(check int) "24h ok" 4 ok_n;
  Alcotest.(check int) "24h rested" 2 rested_n;
  Alcotest.(check int) "24h failed" 1 failed_n;

  (* 2. Observer distinguishes chat_operation vs non-chat waiting inventory events *)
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

let test_tool_result_ready_and_trace_tools_dedup () =
  (* 1. KEEPER_TOOL_RESULT_READY preserves executionId / execution_id and optional toolCallName *)
  let ready_snake =
    expect_ok "KEEPER_TOOL_RESULT_READY snake_case"
      (Wire_chat_stream.decode_chat_stream_chunk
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
  | Wire_chat_stream.Chunk_tool_end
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
      (Wire_chat_history.decode_chat_history_page history_json)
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
  | Some { status = Some Wire_chat_history.Trace_tool_ok; dur = Some "120ms"; result = Some "file contents line 1" } ->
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
    (trace_only.status = Some Wire_chat_history.Trace_tool_err);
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
      (Wire_chat_history.decode_chat_history_page pending_then_settled)
  in
  let settled_tools = (List.hd settled_page.messages).trace_tools in
  Alcotest.(check int) "2 merged trace steps" 2 (List.length settled_tools);
  Alcotest.(check bool) "pending + ok resolves to Trace_tool_ok" true
    ((List.nth settled_tools 0).status = Some Wire_chat_history.Trace_tool_ok);
  Alcotest.(check bool) "pending + err resolves to Trace_tool_err" true
    ((List.nth settled_tools 1).status = Some Wire_chat_history.Trace_tool_err)

let test_company_grouping_uses_server_group_only () =
  let mk ~name ~group : Wire_keepers_roster.keeper_summary =
    {
      name;
      group;
      company = Option.value ~default:"Other" group;
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "sonnet";
      model_id = None;
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.unreported;
      last_turn_at_unix = None;
      active_turn = None;
    }
  in
  let keepers =
    [
      mk ~name:"foo-a" ~group:None;
      mk ~name:"foo-b" ~group:None;
      mk ~name:"foo-c" ~group:(Some "   ");
      mk ~name:"bar-1" ~group:(Some "  Team Bar  ");
      mk ~name:"baz-1" ~group:(Some "Alpha");
    ]
  in
  let groups = Keeper_companies.group_by_company keepers in
  Alcotest.(check (list string)) "named groups alphabetical, Other last, no synthetic prefix group"
    [ "Alpha"; "Team Bar"; "Other" ]
    (List.map (fun (g : Keeper_companies.company_group) -> g.company) groups);
  let members_of label =
    List.find
      (fun (g : Keeper_companies.company_group) -> String.equal g.company label)
      groups
    |> fun g ->
    List.map
      (fun (k : Wire_keepers_roster.keeper_summary) -> (k.name, k.company))
      g.keepers
  in
  Alcotest.(check (list (pair string string))) "Alpha keeps explicit server group"
    [ ("baz-1", "Alpha") ]
    (members_of "Alpha");
  Alcotest.(check (list (pair string string))) "Team Bar trims server group"
    [ ("bar-1", "Team Bar") ]
    (members_of "Team Bar");
  Alcotest.(check (list (pair string string)))
    "ungrouped and blank-group keepers sharing foo- prefix stay in Other"
    [ ("foo-a", "Other"); ("foo-b", "Other"); ("foo-c", "Other") ]
    (members_of "Other")

let suites =
  [ ( "fleet_and_turns"
    , [ Alcotest.test_case "keeper_diagnostics_turn_failure_streak" `Quick
            test_keeper_diagnostics_turn_failure_streak
      ; Alcotest.test_case "layer2_keeper_diagnostics_and_observer"
            `Quick test_layer2_keeper_diagnostics_and_observer
      ; Alcotest.test_case "dashboard shell, fleet stream, turn and chat wires" `Quick test_wire_fleet
      ; Alcotest.test_case "company grouping uses server group only" `Quick
            test_company_grouping_uses_server_group_only
      ; Alcotest.test_case "P1-7 offline vs failing SSOT" `Quick
            test_p1_7_wire_fleet_offline_vs_failing_ssot
      ; Alcotest.test_case "tool_result_ready_and_trace_tools_dedup" `Quick
            test_tool_result_ready_and_trace_tools_dedup
      ; Alcotest.test_case "Keeper lifecycle wire codecs (paths, directives, 202 partial, replies)" `Quick
            test_keeper_lifecycle_wire_codecs
      ] )
  ]
