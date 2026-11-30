(* The run-registry push, from the server's frame to the reads the store asks
   for: which slots it marks stale and which GETs it sends on which screen. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
module Runs = Sse_event.Internal_agent_runs

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L

let no_lanes : Wire_runtime.standalone_lanes_snapshot =
  { generated_at = ""; observed_at_unix = 0.0; lanes = [] }

let no_runs : Wire_runtime.verifier_runs_snapshot =
  { generated_at = ""; count = 0; runs = [] }

let detail : Wire_runtime.exact_lane_run_detail =
  {
    run_id = "run-42";
    run_kind = "exact_output";
    lane = "verifier";
    subject_id = None;
    actor = None;
    status = "running";
    started_at = None;
    elapsed_s = None;
    selected_slot = None;
    skill_evidence_state = None;
    input_json = None;
    output_json = None;
    raw_json = `Null;
  }

(* Every run slot holds a fresh answer, as after one visit to the tab. *)
let seeded (m : Model.t) =
  {
    m with
    Model.runtime =
      m.runtime
      |> Runtime_store.apply_exact_lane_runs ~observed_at:t0 []
      |> Runtime_store.apply_standalone_lanes ~observed_at:t0 no_lanes
      |> Runtime_store.apply_verification_runs ~observed_at:t0 no_runs
      |> Runtime_store.apply_goal_verification_runs ~observed_at:t0 no_runs;
  }

let initial () =
  seeded
    (Model.initial ~auth_session:Rbac.single_user_local_admin ~cols:140
       ~rows:40 ())

let on_workspace workspace (m : Model.t) =
  { m with Model.nav = { m.nav with Model.workspace; pane_index = 0 } }

let on_runtime_tab tab (m : Model.t) =
  let m = on_workspace Nav.Runtime m in
  { m with Model.runtime = Runtime_store.set_tab tab m.runtime }

(* The server's own frame, through the client's decoder and reducer. *)
let push (m : Model.t) registry =
  match Wire_observer.event_of_json (Runs.to_json registry) with
  | Error reason -> Alcotest.fail reason
  | Ok event ->
      Update_sse.apply_sse_event ~now:t1 m
        (Msg.Sse_observer_delivery
           { Wire_observer.cursor = Some 1; decoded = Wire_observer.Event event })

let asks wanted cmds =
  List.exists
    (function Cmd.Http_get { req; _ } -> wanted req | _ -> false)
    cmds

let is_exact_runs = function Cmd.Get_exact_lane_runs _ -> true | _ -> false
let is_standalone_lanes = function Cmd.Get_standalone_lanes -> true | _ -> false
let is_verification_runs = function Cmd.Get_verification_runs -> true | _ -> false

let is_goal_verification_runs = function
  | Cmd.Get_goal_verification_runs -> true
  | _ -> false

let is_verifications = function Cmd.Get_verifications _ -> true | _ -> false

let is_run_detail = function
  | Cmd.Get_exact_lane_run_detail { run_id = "run-42" } -> true
  | _ -> false

let runtime_of (m : Model.t) : Runtime_store.t = m.runtime
let check_bool = Alcotest.(check bool)

let registry_name = function
  | Runs.Verification -> "verification"
  | Runs.Goal_verification -> "goal_verification"
  | Runs.Exact_lane -> "exact_lane"

(* A reply the way the HTTP layer delivers it, so a slot reaches its state by
   the store's own path. *)
let reply (m : Model.t) http_reply =
  fst (Update_http.apply_http_reply ~now:t0 m http_reply)

let refused status = Msg.Http_error { status; body = ""; api_error = None }

(* decoder *)

let every_registry = [ Runs.Verification; Runs.Goal_verification; Runs.Exact_lane ]

let d1_frame_reads_back () =
  List.iter
    (fun registry ->
      match Wire_observer.event_of_json (Runs.to_json registry) with
      | Ok (Wire_observer.Internal_agent_runs_changed read) ->
          check_bool "registry survives the wire" true (read = registry)
      | Ok _ -> Alcotest.fail "decoded as another event"
      | Error reason -> Alcotest.fail reason)
    every_registry

let d2_unknown_registry_is_not_an_event () =
  let frames =
    [
      {|{"type":"internal_agent_runs_changed","registry":"elsewhere"}|};
      {|{"type":"internal_agent_runs_changed"}|};
    ]
  in
  List.iter
    (fun frame ->
      check_bool "undecodable" true
        (Result.is_error
           (Wire_observer.event_of_json (Yojson.Safe.from_string frame))))
    frames

let decoder_cases =
  [
    Alcotest.test_case "frame reads back" `Quick d1_frame_reads_back;
    Alcotest.test_case "unknown registry" `Quick
      d2_unknown_registry_is_not_an_event;
  ]

(* Failover and Fusion tabs *)

let failover () = initial () |> on_runtime_tab Nav.Runtime_failover_lanes

let u1_verification_on_failover () =
  let m, cmds = push (failover ()) Runs.Verification in
  let rt = runtime_of m in
  check_bool "verification_runs stale" true
    (Observed.is_stale rt.Runtime_store.verification_runs);
  check_bool "exact_lane_runs stale" true
    (Observed.is_stale rt.Runtime_store.exact_lane_runs);
  check_bool "standalone_lanes stale" true
    (Observed.is_stale rt.Runtime_store.standalone_lanes);
  check_bool "reads verifier runs" true (asks is_verification_runs cmds);
  check_bool "reads run list" true (asks is_exact_runs cmds);
  check_bool "reads lane table" true (asks is_standalone_lanes cmds)

let u2_verification_leaves_goal_slot () =
  let m, cmds = push (failover ()) Runs.Verification in
  check_bool "goal slot fresh" false
    (Observed.is_stale (runtime_of m).Runtime_store.goal_verification_runs);
  check_bool "no goal read" false (asks is_goal_verification_runs cmds)

let u3_goal_verification_on_failover () =
  let m, cmds = push (failover ()) Runs.Goal_verification in
  let rt = runtime_of m in
  check_bool "goal slot stale" true
    (Observed.is_stale rt.Runtime_store.goal_verification_runs);
  check_bool "reads goal runs" true (asks is_goal_verification_runs cmds);
  check_bool "verification slot fresh" false
    (Observed.is_stale rt.Runtime_store.verification_runs);
  check_bool "no verification read" false (asks is_verification_runs cmds)

let u4_exact_lane_on_failover () =
  let m, cmds = push (failover ()) Runs.Exact_lane in
  let rt = runtime_of m in
  check_bool "run list stale" true
    (Observed.is_stale rt.Runtime_store.exact_lane_runs);
  check_bool "lane table stale" true
    (Observed.is_stale rt.Runtime_store.standalone_lanes);
  check_bool "reads run list" true (asks is_exact_runs cmds);
  check_bool "reads lane table" true (asks is_standalone_lanes cmds);
  check_bool "verification slot fresh" false
    (Observed.is_stale rt.Runtime_store.verification_runs);
  check_bool "goal slot fresh" false
    (Observed.is_stale rt.Runtime_store.goal_verification_runs);
  check_bool "no verification read" false (asks is_verification_runs cmds);
  check_bool "no goal read" false (asks is_goal_verification_runs cmds)

let u5_exact_lane_on_fusion () =
  let m, cmds =
    push (initial () |> on_runtime_tab Nav.Runtime_fusion) Runs.Exact_lane
  in
  check_bool "reads run list" true (asks is_exact_runs cmds);
  check_bool "no lane table read" false (asks is_standalone_lanes cmds);
  check_bool "lane table stale" true
    (Observed.is_stale (runtime_of m).Runtime_store.standalone_lanes)

let u12_refused_lane_table_is_not_asked_again () =
  let m =
    reply (failover ()) (Msg.Reply_standalone_lanes (Error (refused 403)))
  in
  check_bool "the 403 reply refused the lane table" true
    (runtime_of m).Runtime_store.standalone_lanes_auth_denied;
  let _, cmds = push m Runs.Exact_lane in
  check_bool "no lane table read" false (asks is_standalone_lanes cmds);
  check_bool "reads run list" true (asks is_exact_runs cmds)

let tab_cases =
  [
    Alcotest.test_case "verification on Failover" `Quick
      u1_verification_on_failover;
    Alcotest.test_case "verification leaves the goal slot" `Quick
      u2_verification_leaves_goal_slot;
    Alcotest.test_case "goal_verification on Failover" `Quick
      u3_goal_verification_on_failover;
    Alcotest.test_case "exact_lane on Failover" `Quick u4_exact_lane_on_failover;
    Alcotest.test_case "exact_lane on Fusion" `Quick u5_exact_lane_on_fusion;
    Alcotest.test_case "refused lane table" `Quick
      u12_refused_lane_table_is_not_asked_again;
  ]

(* Other screens *)

let u6_other_workspace_only_marks_stale () =
  let m, cmds =
    push (initial () |> on_workspace Nav.Knowledge) Runs.Exact_lane
  in
  check_bool "no request" true (cmds = []);
  check_bool "run list stale" true
    (Observed.is_stale (runtime_of m).Runtime_store.exact_lane_runs);
  check_bool "lane table stale" true
    (Observed.is_stale (runtime_of m).Runtime_store.standalone_lanes)

let u7_opening_the_tab_later_reads () =
  let m, _ = push (initial () |> on_workspace Nav.Knowledge) Runs.Exact_lane in
  let m = on_runtime_tab Nav.Runtime_failover_lanes m in
  check_bool "planner reads run list" true
    (asks is_exact_runs (View_fetches.fetches_for_current_view m))

let u8_verification_on_work_rereads_queue () =
  let before = initial () |> on_workspace Nav.Work in
  let m, cmds = push before Runs.Verification in
  check_bool "generation moves" true
    (m.Model.work.Work_store.verification_generation
    = before.Model.work.Work_store.verification_generation + 1);
  check_bool "reads queue" true (asks is_verifications cmds)

let u9_exact_lane_on_work_leaves_queue () =
  let before = initial () |> on_workspace Nav.Work in
  let m, cmds = push before Runs.Exact_lane in
  check_bool "generation kept" true
    (m.Model.work.Work_store.verification_generation
    = before.Model.work.Work_store.verification_generation);
  check_bool "no queue read" false (asks is_verifications cmds)

let other_runtime_tabs =
  [
    Nav.Runtime_quotas_credits;
    Nav.Runtime_efficiency_spend;
    Nav.Runtime_tools_usage;
    Nav.Runtime_connectors;
    Nav.Runtime_addons_browser;
  ]

(* Names the tab in a failure message. Closed on purpose: a new tab must be
   named here before this file compiles. *)
let runtime_tab_name = function
  | Nav.Runtime_quotas_credits -> "quotas_credits"
  | Nav.Runtime_efficiency_spend -> "efficiency_spend"
  | Nav.Runtime_failover_lanes -> "failover_lanes"
  | Nav.Runtime_fusion -> "fusion"
  | Nav.Runtime_tools_usage -> "tools_usage"
  | Nav.Runtime_connectors -> "connectors"
  | Nav.Runtime_addons_browser -> "addons_browser"

let u17_other_runtime_tabs_ask_for_nothing () =
  List.iter
    (fun tab ->
      List.iter
        (fun registry ->
          let m, cmds = push (initial () |> on_runtime_tab tab) registry in
          let where = registry_name registry ^ " on " ^ runtime_tab_name tab in
          check_bool (where ^ ": no request") true (cmds = []);
          check_bool (where ^ ": run list stale") true
            (Observed.is_stale (runtime_of m).Runtime_store.exact_lane_runs))
        every_registry)
    other_runtime_tabs

let other_screen_cases =
  [
    Alcotest.test_case "other workspace" `Quick
      u6_other_workspace_only_marks_stale;
    Alcotest.test_case "opening the tab later reads" `Quick
      u7_opening_the_tab_later_reads;
    Alcotest.test_case "verification on Work" `Quick
      u8_verification_on_work_rereads_queue;
    Alcotest.test_case "exact_lane on Work" `Quick
      u9_exact_lane_on_work_leaves_queue;
    Alcotest.test_case "other Runtime tabs" `Quick
      u17_other_runtime_tabs_ask_for_nothing;
  ]

(* Run detail *)

let with_run_detail () =
  let m, _ =
    Update_nav.open_inspector (failover ()) (Nav.Exact_run_inspector "run-42")
  in
  {
    m with
    Model.runtime =
      Runtime_store.apply_exact_run_detail ~observed_at:t0 ~run_id:"run-42"
        detail m.runtime;
  }

let u10_open_detail_is_reread () =
  let m, cmds = push (with_run_detail ()) Runs.Exact_lane in
  check_bool "detail stale" true
    (Observed.is_stale (runtime_of m).Runtime_store.exact_run_detail);
  check_bool "reads detail" true (asks is_run_detail cmds)

let u11_closed_detail_is_not_read () =
  let m = failover () in
  let m =
    {
      m with
      Model.runtime =
        Runtime_store.apply_exact_run_detail ~observed_at:t0 ~run_id:"run-42"
          detail m.runtime;
    }
  in
  let _, cmds = push m Runs.Exact_lane in
  check_bool "no detail read" false (asks is_run_detail cmds)

(* The server builds the run list, the lane table and a run's detail from all
   three registries, so each registry's push reaches all three. *)
let u13_every_registry_rereads_the_common_slots () =
  List.iter
    (fun registry ->
      let name = registry_name registry in
      let m, cmds = push (with_run_detail ()) registry in
      let rt = runtime_of m in
      check_bool (name ^ ": run list stale") true
        (Observed.is_stale rt.Runtime_store.exact_lane_runs);
      check_bool (name ^ ": lane table stale") true
        (Observed.is_stale rt.Runtime_store.standalone_lanes);
      check_bool (name ^ ": detail stale") true
        (Observed.is_stale rt.Runtime_store.exact_run_detail);
      check_bool (name ^ ": reads run list") true (asks is_exact_runs cmds);
      check_bool (name ^ ": reads lane table") true
        (asks is_standalone_lanes cmds);
      check_bool (name ^ ": reads detail") true (asks is_run_detail cmds))
    every_registry

let detail_cases =
  [
    Alcotest.test_case "open detail" `Quick u10_open_detail_is_reread;
    Alcotest.test_case "closed detail" `Quick u11_closed_detail_is_not_read;
    Alcotest.test_case "common slots on every registry" `Quick
      u13_every_registry_rereads_the_common_slots;
  ]

let () =
  Alcotest.run "internal_agent_runs_push"
    [
      ("decoder", decoder_cases);
      ("failover and fusion tabs", tab_cases);
      ("other screens", other_screen_cases);
      ("run detail", detail_cases);
    ]
