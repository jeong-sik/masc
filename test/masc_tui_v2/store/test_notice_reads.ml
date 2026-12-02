(** RFC tui-rereads-what-the-notice-names: an observer notice re-reads only
    what it names. Each layer's checks are on the requests the store emits
    after the notice, by workspace. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 10_000_000_000L

let on_workspace ws =
  let m =
    Model.initial ~auth_session:Rbac.single_user_local_admin ~cols:140 ~rows:40
      ()
  in
  { m with nav = { m.nav with workspace = ws } }

let after_notice dataset (m : Model.t) =
  let _, cmds =
    Update.step ~now:t0 m
      (Msg.Sse_event
         {
           epoch = m.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 1;
                 decoded =
                   Wire_observer.Event (Wire_observer.Dataset_changed dataset);
               };
         })
  in
  cmds

let reads_runtime_resolved cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_runtime_resolved; _ } -> true
      | _ -> false)
    (Cmd.flatten cmds)

(* Layer 1. Pulse used runtime/resolved for one number, the fallback drawn in
   the turns cell while turn counts are unknown. The shell's total_runtimes is
   the fallback left, so a provider notice on Pulse no longer re-reads the
   whole document (209 KB in the measured workspace). Keepers and Runtime
   keep their reads. *)
let test_a_provider_notice_on_pulse_does_not_read_runtime_resolved () =
  List.iter
    (fun dataset ->
      Alcotest.(check bool)
        "Pulse leaves runtime/resolved unread" false
        (reads_runtime_resolved (after_notice dataset (on_workspace Nav.Pulse)));
      Alcotest.(check bool)
        "Keepers still reads runtime/resolved" true
        (reads_runtime_resolved
           (after_notice dataset (on_workspace Nav.Keepers)));
      Alcotest.(check bool)
        "Runtime still reads runtime/resolved" true
        (reads_runtime_resolved
           (after_notice dataset (on_workspace Nav.Runtime))))
    [
      Wire_observer.Dataset_provider_standing;
      Wire_observer.Dataset_provider_usage;
    ]

let test_the_pulse_plan_does_not_read_runtime_resolved () =
  Alcotest.(check bool)
    "a forced Pulse plan leaves runtime/resolved unread" false
    (reads_runtime_resolved
       (View_fetches.fetches_for_current_view ~force:true
          (on_workspace Nav.Pulse)))

(* The TUI opens on Pulse, so the Pulse plan used to be the start-up read that
   filled runtime/resolved for other views. Keepers draws the runtime options
   in the dive header's runtime label, the chat and the image pills, so it
   reads them itself when it has none. *)
let test_keepers_reads_runtime_resolved_when_it_has_none () =
  let _, cmds =
    Update.execute_action ~now:t0 (on_workspace Nav.Pulse)
      (Keymap.Switch_workspace Nav.Keepers)
  in
  Alcotest.(check bool)
    "switching to Keepers reads runtime/resolved" true
    (reads_runtime_resolved cmds)

let workspace_name = function
  | Nav.Pulse -> "Pulse"
  | Nav.Work -> "Work"
  | Nav.Knowledge -> "Knowledge"
  | Nav.Keepers -> "Keepers"
  | Nav.Runtime -> "Runtime"
  | Nav.Infra -> "Infra"

(* The composer completes /model from the runtime options on every workspace,
   so the start-up reads include runtime/resolved whatever view comes first. *)
let test_start_up_reads_runtime_resolved_on_every_workspace () =
  List.iter
    (fun ws ->
      Alcotest.(check bool)
        ("start-up on " ^ workspace_name ws ^ " reads runtime/resolved")
        true
        (reads_runtime_resolved
           (View_fetches.bootstrap_fetches (on_workspace ws))))
    Nav.all_workspaces

(* Layer 2. The server changes the model metrics only on the inputs that also
   send model_metrics, and its own model metrics stream sends a new value only
   then. telemetry goes out on every agent-core event, five times as often in
   the measured minute, and each re-read was 114.7 KB. *)
let deliver_notice event (m : Model.t) =
  Update.step ~now:t0 m
    (Msg.Sse_event
       {
         epoch = m.epoch;
         event =
           Msg.Sse_observer_delivery
             {
               cursor = Some 1;
                 decoded = Wire_observer.Event event;
             };
       })

let observe topic m =
  deliver_notice (Wire_observer.Observation_changed { topic; scope = `Workspace }) m

let models_metrics_reads cmds =
  List.length
    (List.filter
       (function
         | Cmd.Http_get { req = Cmd.Get_models_metrics _; _ } -> true
         | _ -> false)
       (Cmd.flatten cmds))

let reads_efficiency cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_efficiency _; _ } -> true
      | _ -> false)
    (Cmd.flatten cmds)

let no_models_metrics : Wire_runtime.models_metrics_snapshot =
  {
    window_minutes = Wire_runtime.models_chart_window_minutes;
    bucket_minutes = Wire_runtime.models_chart_bucket_minutes;
    total_entries = 0;
    total_error_entries = 0;
    models = [];
    hourly_buckets = [];
    fleet_cache_hit_pct = Observed.unreported;
    fleet_cost_usd = Observed.unreported;
    fleet_input_tokens = 0;
    fleet_output_tokens = 0;
    fleet_cache_read_tokens = 0;
    fleet_cache_creation_tokens = 0;
    fleet_tool_calls = 0;
    fleet_p95_latency_ms = None;
  }

let with_fresh_models_metrics (m : Model.t) =
  {
    m with
    runtime =
      Runtime_store.apply_models_metrics ~observed_at:t0 no_models_metrics
        m.runtime;
  }

let model_metrics_views = [ Nav.Pulse; Nav.Runtime ]

let test_other_topics_leave_the_model_metrics_alone () =
  List.iter
    (fun (name, topic) ->
      List.iter
        (fun ws ->
          let next, cmds =
            observe topic (with_fresh_models_metrics (on_workspace ws))
          in
          let on_ws = name ^ " on " ^ workspace_name ws in
          Alcotest.(check int)
            (on_ws ^ " reads no model metrics")
            0 (models_metrics_reads cmds);
          Alcotest.(check bool)
            (on_ws ^ " keeps the model metrics fresh")
            false
            (Observed.is_stale next.runtime.models_metrics))
        model_metrics_views)
    [
      ("telemetry", `Telemetry);
      ("attribution", `Attribution);
      ("runtime_observables", `Runtime_observables);
    ]

let test_model_metrics_rereads_them_once () =
  List.iter
    (fun ws ->
      let next, cmds =
        observe `Model_metrics (with_fresh_models_metrics (on_workspace ws))
      in
      let on_ws = "model_metrics on " ^ workspace_name ws in
      Alcotest.(check int)
        (on_ws ^ " reads the model metrics once")
        1 (models_metrics_reads cmds);
      Alcotest.(check bool)
        (on_ws ^ " marks them stale until the read settles")
        true
        (Observed.is_stale next.runtime.models_metrics))
    model_metrics_views

(* The efficiency and runtime metrics rules stay as they are; this RFC did not
   measure which notices change them. *)
let test_telemetry_on_runtime_still_rereads_efficiency () =
  let _, cmds = observe `Telemetry (on_workspace Nav.Runtime) in
  Alcotest.(check bool)
    "telemetry on Runtime re-reads efficiency" true (reads_efficiency cmds)

let empty_schedule_page : Wire_work.schedule_page =
  { rows = []; next_cursor = None; total = Some 0; active = Some 0;
    due = Some 0; delivered = Some 0; dispatch_failed = Some 0 }

let reads_schedule_page cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_schedule_page _; _ } -> true
      | _ -> false)
    (Cmd.flatten cmds)

let test_queue_notice_invalidates_hidden_schedule_page () =
  let m = on_workspace Nav.Knowledge in
  let work = Work_store.set_tab Nav.Work_schedules m.work in
  let schedule_page = Observed.known ~observed_at:t0 empty_schedule_page in
  let m = { m with work = { work with schedule_page } } in
  let next, cmds = deliver_notice (Wire_observer.Keeper_event_queue_changed "old-keeper") m in
  Alcotest.(check bool) "leaves cached schedule data stale" true
    (Observed.is_stale next.work.schedule_page);
  Alcotest.(check bool) "does not fetch the hidden schedule page" false
    (reads_schedule_page cmds);
  let visible = { next with nav = { next.nav with workspace = Nav.Work } } in
  Alcotest.(check bool) "fetches the stale page when opened" true
    (reads_schedule_page (View_fetches.fetches_for_current_view visible))

let test_queue_notice_during_initial_schedule_read () =
  let m = on_workspace Nav.Work in
  let work = Work_store.set_tab Nav.Work_schedules m.work in
  let query = work.schedule_query in
  let req = Cmd.Get_schedule_page query in
  let read = Cmd.read_of_get ~epoch:m.epoch ~now:t0 req in
  let schedule_page = Observed.reserve read Observed.unreported in
  let m = { m with work = { work with schedule_page } } in
  let pending, _ = deliver_notice (Wire_observer.Keeper_event_queue_changed "old-keeper") m in
  let reply = Msg.Reply_schedule_page (query, Ok empty_schedule_page) in
  let now = Clock.Mono.of_ns 10_000_000_001L in
  let settled, cmds = Update.step ~now pending (Msg.Http_reply { epoch = m.epoch; reply }) in
  Alcotest.(check bool) "pre-notice answer stays stale" true
    (Observed.is_stale settled.work.schedule_page);
  Alcotest.(check bool) "immediately schedules another read" true
    (reads_schedule_page cmds)

let () =
  Alcotest.run "notice_reads"
    [
      ( "layer 1: Pulse and runtime/resolved",
        [
          Alcotest.test_case
            "a provider notice on Pulse does not read runtime/resolved" `Quick
            test_a_provider_notice_on_pulse_does_not_read_runtime_resolved;
          Alcotest.test_case "the Pulse plan does not read runtime/resolved"
            `Quick test_the_pulse_plan_does_not_read_runtime_resolved;
          Alcotest.test_case "Keepers reads runtime/resolved when it has none"
            `Quick test_keepers_reads_runtime_resolved_when_it_has_none;
          Alcotest.test_case
            "start-up reads runtime/resolved on every workspace" `Quick
            test_start_up_reads_runtime_resolved_on_every_workspace;
        ] );
      ( "layer 2: model metrics and model_metrics",
        [
          Alcotest.test_case
            "telemetry, attribution and runtime_observables leave the model \
             metrics alone"
            `Quick test_other_topics_leave_the_model_metrics_alone;
          Alcotest.test_case "model_metrics re-reads the model metrics once"
            `Quick test_model_metrics_rereads_them_once;
          Alcotest.test_case "telemetry on Runtime still re-reads efficiency"
            `Quick test_telemetry_on_runtime_still_rereads_efficiency;
        ] );
      ( "schedule queue notices",
        [ Alcotest.test_case "invalidate a hidden schedule page" `Quick
            test_queue_notice_invalidates_hidden_schedule_page;
          Alcotest.test_case "reread after an in-flight queue notice" `Quick
            test_queue_notice_during_initial_schedule_read ] );
    ]
