(* The run-registry push, from the server's frame to the reads the store asks
   for: which slots it marks stale and which GETs it sends on which screen. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
module Runs = Sse_event.Internal_agent_runs

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L

let detail : Wire_lane_runs.exact_lane_run_detail =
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

(* The run list holds a fresh answer, as after one visit to the tab. *)
let seeded (m : Model.t) =
  {
    m with
    Model.runtime = Runtime_lane_runs_store.apply_exact_lane_runs ~observed_at:t0 [] m.runtime;
  }

let initial () =
  seeded
    (Model.initial ~auth_session:Rbac.admin_session ~cols:140
       ~rows:40 ())

let on_workspace workspace (m : Model.t) =
  { m with Model.nav = { m.nav with Model.workspace; pane_index = 0 } }

let on_runtime_tab tab (m : Model.t) =
  let m = on_workspace Nav.Runtime m in
  { m with Model.runtime = Runtime_state.set_tab tab m.runtime }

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
let is_verifications = function Cmd.Get_verifications _ -> true | _ -> false

let is_run_detail = function
  | Cmd.Get_exact_lane_run_detail { run_id = "run-42" } -> true
  | _ -> false

let runtime_of (m : Model.t) : Runtime_state.t = m.runtime
let check_bool = Alcotest.(check bool)

let registry_name = function
  | Runs.Verification -> "verification"
  | Runs.Goal_verification -> "goal_verification"
  | Runs.Exact_lane -> "exact_lane"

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

let on_job_runs () = initial () |> on_runtime_tab Nav.Runtime_job_runs

(* Other screens *)

let u6_other_workspace_only_marks_stale () =
  let m, cmds =
    push (initial () |> on_workspace Nav.Knowledge) Runs.Exact_lane
  in
  check_bool "no request" true (cmds = []);
  check_bool "run list stale" true
    (Observed.is_stale (runtime_of m).Runtime_state.exact_lane_runs)

let u7_opening_the_tab_later_reads () =
  let m, _ = push (initial () |> on_workspace Nav.Knowledge) Runs.Exact_lane in
  let m = on_runtime_tab Nav.Runtime_job_runs m in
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
    Nav.Runtime_models;
    Nav.Runtime_efficiency_spend;
    Nav.Runtime_tools_usage;
    Nav.Runtime_connectors;
    Nav.Runtime_addons_browser;
  ]

(* Names the tab in a failure message. Closed on purpose: a new tab must be
   named here before this file compiles. *)
let runtime_tab_name = function
  | Nav.Runtime_models -> "models"
  | Nav.Runtime_efficiency_spend -> "efficiency_spend"
  | Nav.Runtime_job_runs -> "job_runs"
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
            (Observed.is_stale (runtime_of m).Runtime_state.exact_lane_runs))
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

let find_task_review_by_model_job () =
  let m = on_job_runs () in
  let lane = "verifier_exact" in
  let job = (Models_words.job lane).name in
  let review run_id subject status : Wire_lane_runs.exact_lane_run =
    { run_id; lane; subject_id = Some subject; status; started_at_unix = 1.0 }
  in
  let runs =
    let open Wire_lane_runs in
    [
      review "goal-run" "goal-1" (Goal_verification Goal_review_running);
      review "run-42" "task-2" (Task_verification Task_review_running);
    ]
  in
  let listed = Runtime_lane_runs_store.apply_exact_lane_runs ~observed_at:t0 runs m.runtime in
  List.iter
    (fun lang ->
      let runtime = { listed with Runtime_state.filter_query = Say.resolve lang job } in
      let _, cmds = Nav_enter.dive_selected { m with runtime } in
      check_bool "opens the task on a lane shared with goal reviews" true
        (asks is_run_detail (Cmd.flatten cmds)))
    [ Say.Lang_ko; Say.Lang_en ]

let with_run_detail () =
  let m, _ =
    Nav_open.open_inspector (on_job_runs ()) (Nav.Exact_run_inspector "run-42")
  in
  {
    m with
    Model.runtime =
      Runtime_lane_runs_store.apply_exact_run_detail ~observed_at:t0 ~run_id:"run-42"
        detail m.runtime;
  }

let u10_open_detail_is_reread () =
  let m, cmds = push (with_run_detail ()) Runs.Exact_lane in
  check_bool "detail stale" true
    (Observed.is_stale (runtime_of m).Runtime_state.exact_run_detail);
  check_bool "reads detail" true (asks is_run_detail cmds)

let u11_closed_detail_is_not_read () =
  let m = on_job_runs () in
  let m =
    {
      m with
      Model.runtime =
        Runtime_lane_runs_store.apply_exact_run_detail ~observed_at:t0 ~run_id:"run-42"
          detail m.runtime;
    }
  in
  let _, cmds = push m Runs.Exact_lane in
  check_bool "no detail read" false (asks is_run_detail cmds)

(* The server builds the run list and a run's detail from all three
   registries, so each registry's push reaches both. *)
let u13_every_registry_rereads_the_common_slots () =
  List.iter
    (fun registry ->
      let name = registry_name registry in
      let m, cmds = push (with_run_detail ()) registry in
      let rt = runtime_of m in
      check_bool (name ^ ": run list stale") true
        (Observed.is_stale rt.Runtime_state.exact_lane_runs);
      check_bool (name ^ ": detail stale") true
        (Observed.is_stale rt.Runtime_state.exact_run_detail);
      check_bool (name ^ ": reads run list") true (asks is_exact_runs cmds);
      check_bool (name ^ ": reads detail") true (asks is_run_detail cmds))
    every_registry

let detail_cases =
  [
    Alcotest.test_case "find a task review by its Models name" `Quick
      find_task_review_by_model_job;
    Alcotest.test_case "open detail" `Quick u10_open_detail_is_reread;
    Alcotest.test_case "closed detail" `Quick u11_closed_detail_is_not_read;
    Alcotest.test_case "common slots on every registry" `Quick
      u13_every_registry_rereads_the_common_slots;
  ]

let () =
  Alcotest.run "internal_agent_runs_push"
    [
      ("decoder", decoder_cases);
      ("other screens", other_screen_cases);
      ("run detail", detail_cases);
    ]
