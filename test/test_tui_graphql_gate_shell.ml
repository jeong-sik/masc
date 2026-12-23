(** End-to-end TUI GraphQL contract tests for [Query.dashboardShell],
    [Query.keeperAsks], and [Query.scheduledAutomation] (page + detail).

    Exercises the exact percent-encoded [GET /graphql?query=...] URLs built by
    [Wire_fleet.dashboard_shell_path], [Wire_approvals.keeper_asks_path],
    [Wire_schedules.schedules_path], [Wire_schedules.schedule_page_path], and
    [Wire_schedules.schedule_history_path] against live [Masc.Graphql_api.handle_query]
    and decodes the server's JSON responses through the TUI ATD decoders. *)

open Masc_tui_core
module Graphql_api = Masc.Graphql_api
module Graphql_dashboard_shell = Masc.Graphql_dashboard_shell
module Workspace = Masc.Workspace
module Keeper_ask = Masc.Keeper_ask
module Keeper_ask_store = Masc.Keeper_ask_store
module Surface_ref = Masc.Surface_ref
module Schedule_dispatch_receipt = Masc.Schedule_dispatch_receipt
module Wire_fleet = Masc_tui_protocol.Wire_fleet
module Wire_schedules = Masc_tui_protocol.Wire_schedules
module Wire_approvals = Masc_tui_protocol.Wire_approvals
module Shell_query = Masc_tui_protocol.Dashboard_shell_graphql_query
module Asks_query = Masc_tui_protocol.Keeper_asks_graphql_query
module Page_query = Masc_tui_protocol.Scheduled_automation_page_graphql_query
module Detail_query = Masc_tui_protocol.Scheduled_automation_detail_graphql_query

let observed_at = Clock.Mono.of_ns 1_000_000_000L
let runner_tick_sec = 1.0

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let store_ok label = function
  | Ok v -> v
  | Error err ->
      Alcotest.failf "%s: %s" label (Schedule_store.store_error_to_string err)

let expect_err label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_gate_shell_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  try Unix.realpath dir with Unix.Unix_error _ -> dir

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Dashboard_snapshot.reset_for_test ();
  Graphql_dashboard_shell.For_testing.reset_decode_cache ();
  Schedule_runner_status.reset_for_test ();
  Fun.protect
    ~finally:(fun () ->
      Dashboard_snapshot.reset_for_test ();
      Graphql_dashboard_shell.For_testing.reset_decode_cache ();
      Schedule_runner_status.reset_for_test ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None : string);
      f ~base_path ~config)

let exec_get_path ~config ?reads_keeper path =
  Alcotest.(check bool)
    "GET path uses /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool)
    "GET path fits 7500B URL budget" true
    (String.length path <= 7500);
  let uri = Uri.of_string path in
  let query =
    match Uri.get_query_param uri "query" with
    | Some q -> q
    | None -> Alcotest.failf "missing query param in %s" path
  in
  let operation_name = Uri.get_query_param uri "operationName" in
  let variables_json =
    Option.map Yojson.Safe.from_string (Uri.get_query_param uri "variables")
  in
  let resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ?reads_keeper ~allow_mutations:false ?operation_name ?variables_json
      ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK for %s, got 400: %s" path resp.body);
  Yojson.Safe.from_string resp.body

let is_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false

let contains_name ~name text =
  let n = String.length name and len = String.length text in
  let rec at i =
    i + n <= len
    && ((String.equal (String.sub text i n) name
         && (i = 0 || not (is_name_char text.[i - 1]))
         && (i + n = len || not (is_name_char text.[i + n])))
        || at (i + 1))
  in
  n > 0 && at 0

let read_first_existing candidates =
  match List.find_opt Sys.file_exists candidates with
  | Some path -> In_channel.with_open_bin path In_channel.input_all
  | None ->
      Alcotest.failf "file not found in candidates: %s"
        (String.concat ", " candidates)

let test_generated_queries_and_get_paths () =
  Alcotest.(check string) "shell operation_name" "TuiDashboardShellQuery"
    Shell_query.operation_name;
  Alcotest.(check string) "asks operation_name" "TuiKeeperAsksQuery"
    Asks_query.operation_name;
  Alcotest.(check string) "schedule page operation_name"
    "TuiScheduledAutomationPageQuery" Page_query.operation_name;
  Alcotest.(check string) "schedule detail operation_name"
    "TuiScheduledAutomationDetailQuery" Detail_query.operation_name;
  List.iter
    (fun (label, q) ->
      Alcotest.(check bool)
        (label ^ " selects no bare id field") false
        (contains_name ~name:"id" q))
    [ ("dashboardShell", Shell_query.compact_query)
    ; ("keeperAsks", Asks_query.compact_query)
    ; ("scheduledAutomation page", Page_query.compact_query)
    ; ("scheduledAutomation detail", Detail_query.compact_query)
    ];
  let shell_atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/dashboard_shell_graphql/dashboard_shell_graphql.atd"
      ; "lib/masc_tui/protocol/dashboard_shell_graphql/dashboard_shell_graphql.atd"
      ]
  in
  let asks_atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/keeper_asks_graphql/keeper_asks_graphql.atd"
      ; "lib/masc_tui/protocol/keeper_asks_graphql/keeper_asks_graphql.atd"
      ]
  in
  let page_atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/scheduled_automation_page_graphql/scheduled_automation_page_graphql.atd"
      ; "lib/masc_tui/protocol/scheduled_automation_page_graphql/scheduled_automation_page_graphql.atd"
      ]
  in
  let detail_atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/scheduled_automation_detail_graphql/scheduled_automation_detail_graphql.atd"
      ; "lib/masc_tui/protocol/scheduled_automation_detail_graphql/scheduled_automation_detail_graphql.atd"
      ]
  in
  Alcotest.(check bool) "shell atd mentions dashboardShell" true
    (contains_name ~name:"dashboardShell" shell_atd);
  Alcotest.(check bool) "asks atd mentions keeperAsks" true
    (contains_name ~name:"keeperAsks" asks_atd);
  Alcotest.(check bool) "page atd mentions scheduledAutomation" true
    (contains_name ~name:"scheduledAutomation" page_atd);
  Alcotest.(check bool) "detail atd mentions scheduledAutomation" true
    (contains_name ~name:"scheduledAutomation" detail_atd);
  let paths =
    [ ("dashboard_shell_path", Wire_fleet.dashboard_shell_path)
    ; ("keeper_asks_path fleet", Wire_approvals.keeper_asks_path ())
    ; ( "keeper_asks_path single"
      , Wire_approvals.keeper_asks_path ~keeper:"alpha" ~include_resolved:true () )
    ; ("schedules_path", Wire_schedules.schedules_path ())
    ; ("schedules_path cursor", Wire_schedules.schedules_path ~cursor:"cur-1" ())
    ; ( "schedule_page_path"
      , Wire_schedules.schedule_page_path
          { active_only = false
          ; keeper = Some "alpha"
          ; cursor = Some "cur-1"
          ; generation = 1
          } )
    ; ( "schedule_history_path"
      , Wire_schedules.schedule_history_path
          { schedule_id = "sched-1"; instance_id = "si-1"; generation = 1 } )
    ]
  in
  List.iter
    (fun (label, path) ->
      Alcotest.(check bool) (label ^ " uses GET /graphql?query=") true
        (String.starts_with ~prefix:"/graphql?query=" path);
      Alcotest.(check bool) (label ^ " <= 7500B") true
        (String.length path <= 7500))
    paths;
  let page_uri =
    Uri.of_string
      (Wire_schedules.schedule_page_path
         { active_only = false
         ; keeper = Some "alpha"
         ; cursor = Some "cur-1"
         ; generation = 1
         })
  in
  let vars_json =
    match Uri.get_query_param page_uri "variables" with
    | Some raw -> Yojson.Safe.from_string raw
    | None -> Alcotest.fail "schedule_page_path missing variables param"
  in
  let open Yojson.Safe.Util in
  Alcotest.(check bool) "activeOnly=false" false
    (vars_json |> member "activeOnly" |> to_bool);
  Alcotest.(check string) "payloadTarget prefixes keeper:" "keeper:alpha"
    (vars_json |> member "payloadTarget" |> to_string);
  Alcotest.(check string) "cursor preserved" "cur-1"
    (vars_json |> member "cursor" |> to_string)

let make_published_shell_json ~config =
  `Assoc
    [ "generated_at", `String "2026-12-15T00:00:00Z"
    ; ( "status"
      , `Assoc
          [ "base_path", `String config.Workspace.base_path
          ; "workspace_root", `String config.base_path
          ; "workspace_path", `String config.workspace_path
          ; "workspace_differs", `Bool false
          ; "project", `String "masc-prod"
          ; "tempo_interval_s", `Float 45.0
          ; "version", `String "0.83.66"
          ] )
    ; ( "counts"
      , `Assoc
          [ "agents", `Int 2
          ; "tasks", `Int 14
          ; "tasks_done_24h", `Int 6
          ; "keepers", `Int 4
          ; "persisted_keepers", `Int 9
          ; "total_runtimes", `Int 6
          ] )
    ; "configured_keepers", `Int 11
    ; ( "scorecard_24h"
      , `Assoc
          [ "tasks_done_24h", `Int 6
          ; "tasks_done_total", `Int 42
          ; "tasks_in_progress", `Int 3
          ; "tasks_claimed", `Int 1
          ; "tasks_awaiting_verification", `Int 2
          ; "tasks_todo", `Int 2
          ; "tasks_cancelled", `Int 0
          ; "turns_24h", `Int 312
          ; "verifications_passed_24h", `Int 5
          ; "verifications_rejected_24h", `Int 1
          ; "board_posts_24h", `Int 18
          ; "cost_24h_usd", `Float 1.25
          ; "goals_completed_24h", `Int 2
          ] )
    ; ( "groups"
      , `List
          [ `Assoc
              [ "group", `String "ops"
              ; "keeper_count", `Int 2
              ; "keepers", `List [ `String "alpha"; `String "beta" ]
              ]
          ; `Assoc
              [ "group", `Null
              ; "keeper_count", `Int 1
              ; "keepers", `List [ `String "solo" ]
              ]
          ] )
    ]

let test_live_dashboard_shell_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  ignore
    (Workspace.add_task config ~title:"Shell live task" ~priority:1
       ~description:"verify live fallback"
      : string);
  let fallback =
    ok_or_fail "decode live fallback shell"
      (Wire_fleet.decode_dashboard_shell ~observed_at
         (exec_get_path ~config Wire_fleet.dashboard_shell_path))
  in
  Alcotest.(check bool) "fallback generated_at_unix present" true
    (Option.is_some fallback.generated_at_unix);
  Alcotest.(check int) "fallback counts.tasks sees added task" 1
    fallback.counts.tasks;
  Alcotest.(check (option int)) "fallback scorecard tasks_todo" (Some 1)
    (Observed.to_option fallback.scorecard_24h.tasks_todo);
  let snap =
    Dashboard_snapshot.make_for_test ~config
      ~shell:(make_published_shell_json ~config)
      ~shell_light:(make_published_shell_json ~config)
      ~tools:(`Assoc []) ~telemetry_summary:(`Assoc []) ()
  in
  Dashboard_snapshot.publish_for_test snap;
  Graphql_dashboard_shell.For_testing.reset_decode_cache ();
  let published =
    ok_or_fail "decode published snapshot shell"
      (Wire_fleet.decode_dashboard_shell ~observed_at
         (exec_get_path ~config Wire_fleet.dashboard_shell_path))
  in
  Alcotest.(check (option string)) "project" (Some "masc-prod")
    published.project;
  Alcotest.(check (option string)) "version" (Some "0.83.66") published.version;
  Alcotest.(check int) "counts.agents" 2 published.counts.agents;
  Alcotest.(check int) "counts.tasks" 14 published.counts.tasks;
  Alcotest.(check int) "counts.tasks_done_24h" 6 published.counts.tasks_done_24h;
  Alcotest.(check int) "counts.keepers" 4 published.counts.keepers;
  Alcotest.(check (option int)) "counts.persisted_keepers" (Some 9)
    (Observed.to_option published.counts.persisted_keepers);
  Alcotest.(check (option int)) "counts.configured_keepers" (Some 11)
    (Observed.to_option published.counts.configured_keepers);
  Alcotest.(check int) "counts.total_runtimes" 6 published.counts.total_runtimes;
  Alcotest.(check (option int)) "scorecard turns_24h" (Some 312)
    (Observed.to_option published.scorecard_24h.turns_24h);
  Alcotest.(check (option (float 0.001))) "scorecard cost_24h_usd" (Some 1.25)
    (Observed.to_option published.scorecard_24h.cost_24h_usd);
  Alcotest.(check (option int)) "scorecard goals_completed_24h" (Some 2)
    (Observed.to_option published.scorecard_24h.goals_completed_24h);
  Alcotest.(check (option int)) "scorecard verifications_passed_24h" (Some 5)
    (Observed.to_option published.scorecard_24h.verifications_passed_24h);
  Alcotest.(check (option int)) "scorecard verifications_rejected_24h" (Some 1)
    (Observed.to_option published.scorecard_24h.verifications_rejected_24h);
  Alcotest.(check (option int)) "scorecard board_posts_24h" (Some 18)
    (Observed.to_option published.scorecard_24h.board_posts_24h);
  Alcotest.(check (list (option string))) "groups" [ Some "ops"; None ]
    (List.map (fun (g : Wire_fleet.shell_group) -> g.group) published.groups)

let mk_choice ~id ~label ?description () =
  match Keeper_ask.choice ~choice_id:id ~label ?description () with
  | Ok c -> c
  | Error err -> Alcotest.fail (Keeper_ask.invalid_choice_to_string err)

let mk_question ~id ~header ~prompt ~mode ~free_text ~choices =
  match
    Keeper_ask.question ~question_id:id ~header ~prompt ~choices ~mode ~free_text
  with
  | Ok q -> q
  | Error err -> Alcotest.fail (Keeper_ask.invalid_question_to_string err)

let mk_ask ~ask_id ~keeper_name ~asked_at ?context ~questions () =
  let continuation =
    ok_or_fail "continuation"
      (Keeper_continuation_channel.dashboard ~thread_id:"thread-tui-1")
  in
  match
    Keeper_ask.ask ~ask_id ~keeper_name ~questions ?context ~continuation
      ~asked_at ()
  with
  | Ok a -> a
  | Error err -> Alcotest.fail (Keeper_ask.invalid_ask_to_string err)

let test_live_keeper_asks_roundtrip () =
  with_workspace @@ fun ~base_path ~config ->
  let q_multi =
    mk_question ~id:"q1" ~header:"Plan" ~prompt:"Pick rollout order"
      ~mode:Keeper_ask.Multi
      ~free_text:(Keeper_ask.Free_text_allowed { hint = Some "or describe" })
      ~choices:
        [ mk_choice ~id:"c1" ~label:"Canary" ~description:"5% first" ()
        ; mk_choice ~id:"c2" ~label:"Direct" ()
        ]
  in
  let q_single =
    mk_question ~id:"q2" ~header:"Confirm" ~prompt:"Proceed?"
      ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only
      ~choices:[ mk_choice ~id:"yes" ~label:"Yes" () ]
  in
  List.iter
    (fun a -> ok_or_fail "record_ask" (Keeper_ask_store.record_ask ~base_path a))
    [ mk_ask ~ask_id:"ask-open" ~keeper_name:"alpha" ~asked_at:1000.0
        ~context:"needs rollout choice" ~questions:[ q_multi ] ()
    ; mk_ask ~ask_id:"ask-answered" ~keeper_name:"alpha" ~asked_at:1010.0
        ~questions:[ q_single ] ()
    ; mk_ask ~ask_id:"ask-withdrawn" ~keeper_name:"alpha" ~asked_at:1020.0
        ~questions:[ q_single ] ()
    ; mk_ask ~ask_id:"ask-beta" ~keeper_name:"beta" ~asked_at:1030.0
        ~questions:[ q_single ] ()
    ];
  let responder =
    { Keeper_ask.surface = Surface_ref.Dashboard { session_id = Some "s1" }
    ; actor_id = Some "op-1"
    ; display_name = Some "Op"
    }
  in
  (match
     Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path
       ~keeper_name:"alpha" ~ask_id:"ask-answered"
       ~submissions:[ ("q2", Keeper_ask.Chose { choice_ids = [ "yes" ] }) ]
       ~responder ~now:1015.0
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Keeper_ask_store.answer_failure_to_string err));
  (match
     Keeper_ask_store.withdraw ~base_path ~keeper_name:"alpha"
       ~ask_id:"ask-withdrawn" ~reason:"superseded" ~now:1025.0
   with
   | Ok () -> ()
   | Error err ->
       Alcotest.fail (Keeper_ask_store.withdraw_failure_to_string err));
  let fleet_open =
    ok_or_fail "decode fleet open asks"
      (Wire_approvals.decode_asks_snapshot
         (exec_get_path ~config ~reads_keeper:(fun _ -> true)
            (Wire_approvals.keeper_asks_path ~include_resolved:false ())))
  in
  Alcotest.(check (list string)) "fleet open ask IDs"
    [ "ask-open"; "ask-beta" ]
    (List.map (fun (r : Wire_approvals.ask_row) -> r.ask_id) fleet_open);
  Alcotest.(check (list string)) "each ask names the Keeper that asked"
    [ "alpha"; "beta" ]
    (List.map (fun (r : Wire_approvals.ask_row) -> r.keeper) fleet_open);
  let open_row = List.hd fleet_open in
  Alcotest.(check (option string)) "context" (Some "needs rollout choice")
    open_row.context;
  let q0 = List.hd open_row.questions in
  Alcotest.(check bool) "mode Ask_multi" true (q0.mode = Wire_approvals.Ask_multi);
  Alcotest.(check bool) "allow_free_text" true q0.allow_free_text;
  Alcotest.(check (option string)) "free_text_hint" (Some "or describe")
    q0.free_text_hint;
  Alcotest.(check (list string)) "choice ids" [ "c1"; "c2" ]
    (List.map (fun (c : Wire_approvals.ask_choice) -> c.choice_id) q0.choices);
  let alpha_all =
    ok_or_fail "decode alpha asks incl resolved"
      (Wire_approvals.decode_asks_snapshot
         (exec_get_path ~config ~reads_keeper:(fun k -> String.equal k "alpha")
            (Wire_approvals.keeper_asks_path ~keeper:"alpha" ~include_resolved:true
               ())))
  in
  Alcotest.(check int) "alpha has 3 asks" 3 (List.length alpha_all);
  let find_ask id =
    match
      List.find_opt
        (fun (r : Wire_approvals.ask_row) -> String.equal r.ask_id id)
        alpha_all
    with
    | Some r -> r
    | None -> Alcotest.failf "missing ask %s" id
  in
  Alcotest.(check bool) "ask-open resolution" true
    ((find_ask "ask-open").resolution = Wire_approvals.Ask_open);
  (match (find_ask "ask-answered").resolution with
   | Wire_approvals.Ask_answered { answered_at; question_ids } ->
       Alcotest.(check (float 0.001)) "answered_at" 1015.0 answered_at;
       Alcotest.(check (list string)) "answered question_ids" [ "q2" ]
         question_ids
   | Wire_approvals.Ask_open | Wire_approvals.Ask_withdrawn _ ->
       Alcotest.fail "expected Ask_answered");
  (match (find_ask "ask-withdrawn").resolution with
   | Wire_approvals.Ask_withdrawn { reason; withdrawn_at } ->
       Alcotest.(check string) "withdrawn reason" "superseded" reason;
       Alcotest.(check (float 0.001)) "withdrawn_at" 1025.0 withdrawn_at
   | Wire_approvals.Ask_open | Wire_approvals.Ask_answered _ ->
       Alcotest.fail "expected Ask_withdrawn");
  Alcotest.(check string) "unknown keeper returns NotFound error"
    "keeper has no recorded questions"
    (expect_err "ghost keeper"
       (Wire_approvals.decode_asks_snapshot
          (exec_get_path ~config ~reads_keeper:(fun _ -> true)
             (Wire_approvals.keeper_asks_path ~keeper:"ghost" ()))))

let human ?display_name id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Human_operator; display_name }

let insert_schedule config ~schedule_id ~due_at ?recurrence ~payload () =
  let req =
    ok_or_fail ("create_request:" ^ schedule_id)
      (Schedule_domain.create_request ~schedule_id
         ~requested_by:(human ~display_name:"Op" "op-1")
         ~scheduled_by:(human "op-1") ~requested_at:100.0 ~due_at ~payload
         ~source:Schedule_domain.Operator_request ?recurrence ())
  in
  store_ok ("insert:" ^ schedule_id)
    (Schedule_store.insert_request config ~runner_tick_sec req)

let test_live_scheduled_automation_page_and_detail_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let _ =
    insert_schedule config ~schedule_id:"sched-keeper" ~due_at:200.0
      ~recurrence:Schedule_domain.One_shot
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.keeper_wake
          ; ( "body"
            , `Assoc
                [ "keeper_name", `String "alpha"
                ; "message", `String "check release CI"
                ] )
          ])
      ()
  in
  let lane_req =
    insert_schedule config ~schedule_id:"sched-lane" ~due_at:150.0
      ~recurrence:(Schedule_domain.Interval { interval_sec = 300 })
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.lane_act
          ; ( "body"
            , `Assoc
                [ "installation_id", `String "quiz"
                ; "action", `Assoc [ "op", `String "tick" ]
                ] )
          ])
      ()
  in
  let _ =
    insert_schedule config ~schedule_id:"sched-cancelled" ~due_at:250.0
      ~recurrence:Schedule_domain.One_shot
      ~payload:
        (`Assoc
          [ "kind", `String Schedule_supported_kinds.keeper_wake
          ; ( "body"
            , `Assoc
                [ "keeper_name", `String "beta"
                ; "message", `String "morning check"
                ] )
          ])
      ()
  in
  (* Dispatch sched-lane once so lastWake and wakes are populated. *)
  let _ =
    store_ok "refresh_due"
      (Schedule_store.refresh_due config ~now:160.0
         ~retention_days:Schedule_store.terminal_schedule_retention_days)
  in
  let state_after_due =
    match Schedule_store.read_state_result config with
    | Ok s -> s
    | Error err -> Alcotest.fail (Schedule_store.read_error_to_string err)
  in
  let due_lane =
    match Schedule_store.find_schedule state_after_due ~schedule_id:"sched-lane"
    with
    | Some r -> r
    | None -> Alcotest.fail "sched-lane missing after refresh_due"
  in
  let started =
    store_ok "start_due"
      (Schedule_store.start_due_candidate config ~now:160.0 ~candidate:due_lane)
  in
  let receipt_json =
    Schedule_dispatch_receipt.dispatch_receipt_to_yojson
      (Schedule_dispatch_receipt.Lane_act_handed_over
         { installation_id = "quiz"
         ; instance_id = "inst-1"
         ; request_id = "req-1"
         ; schedule_instance_id = lane_req.Schedule_domain.schedule_instance_id
         ; schedule_id = "sched-lane"
         })
  in
  let _ =
    store_ok "accept_running"
      (Schedule_store.accept_running config ~now:161.0
         ~attempt:started.Schedule_store.attempt ~detail:receipt_json ())
  in
  let cancellation =
    ok_or_fail "cancellation"
      (Schedule_domain.make_cancellation
         ~cancelled_by:(human ~display_name:"Op" "op-1")
         ~reason:"superseded")
  in
  let _ =
    store_ok "cancel_request"
      (Schedule_store.cancel_request config
         ~authority:Schedule_store.Operator_authority
         ~schedule_id:"sched-cancelled" ~cancellation
         ~withdraw_queued_wakes:(fun _ _ -> Ok ()))
  in
  (* Active schedules snapshot via Wire_schedules.schedules_path *)
  let active_rows, next_cursor =
    ok_or_fail "decode active schedules"
      (Wire_schedules.decode_schedules_snapshot
         (exec_get_path ~config (Wire_schedules.schedules_path ())))
  in
  Alcotest.(check (option string)) "no next cursor for 2 rows" None next_cursor;
  Alcotest.(check (list string)) "active schedules omit cancelled"
    [ "sched-keeper"; "sched-lane" ]
    (List.sort String.compare
       (List.map (fun (r : Wire_schedules.schedule_row) -> r.schedule_id) active_rows));
  let find_row id =
    match
      List.find_opt
        (fun (r : Wire_schedules.schedule_row) -> String.equal r.schedule_id id)
        active_rows
    with
    | Some r -> r
    | None -> Alcotest.failf "missing row %s" id
  in
  let keeper_row = find_row "sched-keeper" in
  Alcotest.(check string) "source" "operator_request" keeper_row.source;
  Alcotest.(check string) "payload_support" "supported"
    keeper_row.payload_support;
  (match
     Option.bind keeper_row.observation (fun obs -> obs.payload_text)
   with
   | Some (Wire_schedules.Schedule_prompt msg) ->
       Alcotest.(check string) "keeper wake prompt" "check release CI" msg
   | Some (Wire_schedules.Schedule_action _) | None ->
       Alcotest.fail "expected Schedule_prompt");
  let lane_row = find_row "sched-lane" in
  Alcotest.(check bool) "lane last_disposition succeeded" true
    (lane_row.last_disposition = Wire_schedules.Wake_succeeded);
  (match Option.bind lane_row.observation (fun obs -> obs.payload_text) with
   | Some (Wire_schedules.Schedule_action pretty) ->
       Alcotest.(check bool) "lane action JSON contains tick" true
         (contains_name ~name:"tick" pretty)
   | Some (Wire_schedules.Schedule_prompt _) | None ->
       Alcotest.fail "expected Schedule_action");
  (* Filtered page via Wire_schedules.schedule_page_path *)
  let filtered =
    ok_or_fail "decode filtered page"
      (Wire_schedules.decode_schedule_page
         (exec_get_path ~config
            (Wire_schedules.schedule_page_path
               { active_only = false
               ; keeper = Some "alpha"
               ; cursor = None
               ; generation = 1
               })))
  in
  Alcotest.(check (list string)) "filtered rows" [ "sched-keeper" ]
    (List.map (fun (r : Wire_schedules.schedule_row) -> r.schedule_id) filtered.rows);
  Alcotest.(check (option int)) "filtered total" (Some 1) filtered.total;
  Alcotest.(check (option int)) "filtered active" (Some 1) filtered.active;
  (* Invalid cursor returns structured Error *)
  let bad_cur_err =
    expect_err "invalid cursor"
      (Wire_schedules.decode_schedule_page
         (exec_get_path ~config
            (Wire_schedules.schedules_path ~cursor:"not-a-valid-cursor" ())))
  in
  Alcotest.(check bool) "invalid cursor prefixed" true
    (String.starts_with ~prefix:"schedule cursor rejected: " bad_cur_err);
  (* Exact schedule detail via Wire_schedules.schedule_history_path *)
  let detail_query : Wire_schedules.schedule_history_query =
    { schedule_id = "sched-lane"
    ; instance_id = lane_req.Schedule_domain.schedule_instance_id
    ; generation = 1
    }
  in
  let detail_json =
    exec_get_path ~config (Wire_schedules.schedule_history_path detail_query)
  in
  let history =
    ok_or_fail "decode schedule history"
      (Wire_schedules.decode_schedule_history detail_query detail_json)
  in
  Alcotest.(check string) "detail schedule_id" "sched-lane"
    history.request.schedule_id;
  Alcotest.(check int) "1 recorded wake run" 1 (List.length history.runs);
  Alcotest.(check int) "0 prior runs" 0 (List.length history.prior_runs);
  Alcotest.(check bool) "retention present" true
    (Option.is_some history.retention);
  (* Instance mismatch is rejected *)
  Alcotest.(check string) "instance mismatch rejected"
    "schedule changed; refresh the schedule list"
    (expect_err "instance mismatch"
       (Wire_schedules.decode_schedule_history
          { detail_query with instance_id = "wrong-instance" }
          detail_json));
  (* Missing schedule returns NotFound error *)
  let missing_query : Wire_schedules.schedule_history_query =
    { schedule_id = "no-such-schedule"; instance_id = "si-0"; generation = 1 }
  in
  Alcotest.(check string) "missing schedule error"
    "schedule is no longer in the ledger"
    (expect_err "missing schedule"
       (Wire_schedules.decode_schedule_history missing_query
          (exec_get_path ~config
             (Wire_schedules.schedule_history_path missing_query))))

let test_fail_closed_and_error_envelopes () =
  let gql_err =
    Yojson.Safe.from_string
      {|{ "errors": [{ "message": "forbidden" }], "data": null }|}
  in
  ignore (expect_err "shell gql error"
            (Wire_fleet.decode_dashboard_shell ~observed_at gql_err) : string);
  ignore (expect_err "asks gql error"
            (Wire_approvals.decode_asks_snapshot gql_err) : string);
  ignore (expect_err "schedule page gql error"
            (Wire_schedules.decode_schedule_page gql_err) : string);
  let hq : Wire_schedules.schedule_history_query =
    { schedule_id = "s1"; instance_id = "si-1"; generation = 1 }
  in
  ignore (expect_err "schedule detail gql error"
            (Wire_schedules.decode_schedule_history hq gql_err) : string);
  Alcotest.(check string) "KeeperAsksUnavailable" "ask store down"
    (expect_err "asks unavailable"
       (Wire_approvals.decode_asks_snapshot
          (Yojson.Safe.from_string
             {|{ "data": { "keeperAsks": { "__typename": "KeeperAsksUnavailable", "detail": "ask store down" } } }|})));
  Alcotest.(check string) "ScheduledAutomationInvalidId" "blank id"
    (expect_err "detail invalid id"
       (Wire_schedules.decode_schedule_history hq
          (Yojson.Safe.from_string
             {|{ "data": { "scheduledAutomation": { "__typename": "ScheduledAutomationInvalidId", "detail": "blank id" } } }|})));
  ignore
    (expect_err "page decoder rejects ScheduledAutomationDetail"
       (Wire_schedules.decode_schedule_page
          (Yojson.Safe.from_string
             {|{ "data": { "scheduledAutomation": { "__typename": "ScheduledAutomationDetail", "scheduleId": "s1" } } }|}))
      : string);
  ignore
    (expect_err "detail decoder rejects ScheduledAutomationPage"
       (Wire_schedules.decode_schedule_history hq
          (Yojson.Safe.from_string
             {|{ "data": { "scheduledAutomation": { "__typename": "ScheduledAutomationPage", "requestCount": 0 } } }|}))
      : string)

let () =
  Alcotest.run "test_tui_graphql_gate_shell"
    [ ( "codegen"
      , [ Alcotest.test_case "generated queries & GET paths" `Quick
            test_generated_queries_and_get_paths
        ] )
    ; ( "live_roundtrip"
      , [ Alcotest.test_case "Query.dashboardShell" `Quick
            test_live_dashboard_shell_roundtrip
        ; Alcotest.test_case "Query.keeperAsks" `Quick
            test_live_keeper_asks_roundtrip
        ; Alcotest.test_case "Query.scheduledAutomation page & detail" `Quick
            test_live_scheduled_automation_page_and_detail_roundtrip
        ] )
    ; ( "fail_closed"
      , [ Alcotest.test_case "GraphQL errors and wrong union branches" `Quick
            test_fail_closed_and_error_envelopes
        ] )
    ]
