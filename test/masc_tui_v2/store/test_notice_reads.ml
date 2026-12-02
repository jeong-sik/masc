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

(* The Pulse quota strip reads the same balances and standings as Quotas. *)
let test_provider_notices_read_runtime_resolved () =
  List.iter
    (fun dataset ->
      Alcotest.(check bool)
        "Pulse reads runtime/resolved for its quota strip" true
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

let test_the_pulse_plan_reads_runtime_resolved () =
  Alcotest.(check bool)
    "a forced Pulse plan refreshes the quota strip" true
    (reads_runtime_resolved
       (View_fetches.fetches_for_current_view ~force:true
          (on_workspace Nav.Pulse)));
  Alcotest.(check bool)
    "a runtime config notice refreshes the Pulse quota strip" true
    (reads_runtime_resolved
       (after_notice Wire_observer.Dataset_runtime_config (on_workspace Nav.Pulse)))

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

(* Layer 2. The server sends model_metrics with each decision or cost row it
   writes, and after a row leaves the 24-hour window. In the measured minute
   telemetry came five times as often as model_metrics, and each re-read was
   114.7 KB. *)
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

let ok = function Ok v -> v | Error e -> Alcotest.fail e

let keeper_record name runtime =
  `Assoc ["name", `String name; "health", `String "healthy"; "paused", `Bool false;
          "keepalive_running", `Bool true; "activation_mode", `String "autonomous";
          "runtime_id", `String runtime; "sandbox_profile", `String "microvm"]

let roster_body ?name ?(owner="roster-owner") ?(truncated=false) ~total rows =
  `Assoc (["observer_instance_id", `String owner; "keepers", `List rows; "total", `Int total; "truncated", `Bool truncated]
    @ match name with None -> [] | Some name -> ["name", `String name])

let roster_response started_at body =
  let roster = ok (Wire_fleet.decode_keepers_roster ~observed_at:started_at body) in
  let extras = ok (Wire_fleet.decode_keepers_roster_extras body) in
  Msg.Reply_keepers_roster { started_at; result = Ok (roster, Some extras, Wire_fleet.roster_observer_instance_id body) }

let row_response started_at body =
  let result = Wire_fleet.decode_named_roster_row ~keeper:"alpha" ~observer_instance_id:"roster-owner" ~observed_at:started_at body
      |> Result.map_error (fun detail -> Msg.Decode_error detail) in
  Msg.Reply_keeper_row { started_at; keeper = "alpha"; observer_instance_id = "roster-owner"; result }

let receive (m : Model.t) reply =
  Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply })

let runtime_of name (m : Model.t) =
  Option.map (fun (k : Wire_fleet.keeper_summary) -> k.runtime_id)
    (Fleet_store.find_keeper ~name m.fleet)

let roster_requests cmds = Cmd.flatten cmds |> List.filter_map (function
  | Cmd.Http_get { req = (Cmd.Get_keepers_roster | Cmd.Get_keeper_row _) as req; _ } ->
      Some (Cmd.get_request_path req)
  | _ -> None)

let test_keeper_notice_reads_one_row () =
  let m = on_workspace Nav.Pulse in
  let notify m scope =
    Update.step ~now:t0 m
      (Msg.Sse_event { epoch = m.Model.epoch; event = Msg.Sse_observer_delivery {
        cursor = Some 1; decoded = Wire_observer.Event (Wire_observer.Observation_changed
          {topic = `Keeper_runtime_trace; scope}) } }) |> snd |> roster_requests in
  let full_path = Cmd.get_request_path Cmd.Get_keepers_roster in
  Alcotest.(check (list string)) "bootstrap reads membership" [full_path] (notify m (`Keeper "alpha"));
  let m, _ = receive m (roster_response t0 (roster_body ~total:1 [keeper_record "alpha" "old"])) in
  Alcotest.(check (list string)) "named trace reads the matching Keeper" [full_path ^ "&name=alpha"]
    (notify m (`Keeper "alpha"));
  Alcotest.(check (list string)) "workspace notice reads membership" [full_path] (notify m `Workspace)

let test_older_roster_and_newer_named_answers () =
  let t1 = Clock.Mono.after_ms t0 1 and t2 = Clock.Mono.after_ms t0 2 in
  let full_a_b b_runtime = roster_body ~total:2 [keeper_record "alpha" "old"; keeper_record "beta" b_runtime] in
  let m, _ = receive (on_workspace Nav.Pulse) (roster_response t0 (full_a_b "before")) in
  List.iter (fun (row, want_runtime, want_unread) ->
    let m, _ = receive m (row_response t2 row) in
    let m, _ = receive m (roster_response t1 (full_a_b "after")) in
    Alcotest.(check (option string)) "the later named observation stands" want_runtime (runtime_of "alpha" m);
    Alcotest.(check bool) "unread observation is retained" want_unread
      (List.exists (fun (u : Wire_fleet.unreadable_keeper) -> u.name = "alpha") m.fleet.unreadable_keepers);
    Alcotest.(check (option string)) "other Keeper is updated" (Some "after") (runtime_of "beta" m);
    Alcotest.(check (option int)) "total belongs to the full read" (Some 2) m.fleet.roster_total)
    [roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "new"], Some "new", false;
     roster_body ~name:"alpha" ~total:1
       [`Assoc ["name", `String "alpha"; "effective_meta_error", `Assoc ["message", `String "bad config"]]],
       None, true;
     roster_body ~name:"alpha" ~total:0 [], None, false];
  let newer = roster_response t2 (roster_body ~total:1 [keeper_record "beta" "new"]) in
  let m, _ = receive m newer in
  let old_row = row_response t1 (roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "old"]) in
  let m, _ = receive m old_row in
  Alcotest.(check (option string)) "a complete newer census confirms absence" None (runtime_of "alpha" m);
  let error m = receive m (row_response (Clock.Mono.after_ms t2 1)
      (roster_body ~name:"alpha" ~total:1 [keeper_record "beta" "wrong"])) in
  let m, commands = error m in
  Alcotest.(check (option string)) "malformed answer keeps prior data" (Some "new") (runtime_of "beta" m);
  Alcotest.(check (list string)) "malformed answer schedules recovery" [Cmd.get_request_path Cmd.Get_keepers_roster]
    (roster_requests commands)

let test_named_row_updates_only_its_extras () =
  let with_fields fields = function
    | `Assoc members -> `Assoc (fields @ members)
    | _ -> Alcotest.fail "expected a roster object" in
  let rich name = keeper_record name "old" |> with_fields [
    "recent_turns", `Assoc ["known_since", `Float 1.; "slots", `List []];
    "phase", `String "idle"; "candle_balance_milli", `Int 9] in
  let initial = roster_body ~total:2 [rich "alpha"; rich "beta"]
    |> with_fields ["candle", `Assoc ["status", `String "off"]] in
  let m, _ = receive (on_workspace Nav.Pulse) (roster_response t0 initial) in
  let named = roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "new"]
    |> with_fields ["candle", `Assoc ["status", `String "disabled"; "reason", `String "out"]] in
  let m, _ = receive m (row_response (Clock.Mono.after_ms t0 1) named) in
  Alcotest.(check bool) "missing pulse removed only for alpha" true
    (Option.is_none (Fleet_store.turn_pulse m.fleet "alpha") && Option.is_some (Fleet_store.turn_pulse m.fleet "beta"));
  Alcotest.(check bool) "missing diagnostic removed only for alpha" true
    (Option.is_none (Fleet_store.diagnostics_for ~keeper:"alpha" m.fleet)
     && Option.is_some (Fleet_store.diagnostics_for ~keeper:"beta" m.fleet));
  Alcotest.(check (option int)) "missing balance retains the other source's value" (Some 9)
    (Fleet_store.String_map.find_opt "alpha" m.fleet.candle_balances_milli);
  Alcotest.(check bool) "named read leaves global Candle state" true
    (m.fleet.candle_summary_fallback = Some Wire_fleet.Candle_off)

let test_roster_owner_changes () =
  let m = on_workspace Nav.Pulse in
  let t1 = Clock.Mono.after_ms t0 1 in
  let full = roster_body ~total:1 [keeper_record "alpha" "original"] in
  let before, _ = receive m (roster_response t0 full) in
  let other = roster_body ~name:"alpha" ~owner:"other" ~total:1 [keeper_record "alpha" "foreign"] in
  let failed, cmds = receive before (row_response t1 other) in
  Alcotest.(check (option string)) "another owner's row does not patch this roster"
    (Some "original") (runtime_of "alpha" failed);
  Alcotest.(check (list string)) "read back the full owner" [Cmd.get_request_path Cmd.Get_keepers_roster]
    (roster_requests cmds);
  let after, _ = receive failed (roster_response t1 (roster_body ~owner:"other" ~total:1
      [keeper_record "alpha" "foreign"])) in
  Alcotest.(check bool) "the new workspace must handshake" false (Epoch.equal before.epoch after.epoch);
  let unbound, _ = receive m (roster_response t0 (roster_body ~owner:"" ~total:1
      [keeper_record "alpha" "original"])) in
  let _, cmds = Update.step ~now:t1 unbound
      (Msg.Sse_event { epoch = unbound.epoch; event = Msg.Sse_observer_delivery {
        cursor = Some 1; decoded = Wire_observer.Event (Wire_observer.Keeper_roster_changed (Some "alpha")) } }) in
  Alcotest.(check (list string)) "unbound roster re-reads fleet-wide" [Cmd.get_request_path Cmd.Get_keepers_roster]
    (roster_requests cmds)

let test_truncated_roster_keeps_scoped_observations () =
  let t1 = Clock.Mono.after_ms t0 1 and t2 = Clock.Mono.after_ms t0 2 in
  let m, _ = receive (on_workspace Nav.Pulse)
      (roster_response t0 (roster_body ~total:1 [keeper_record "alpha" "original"])) in
  let row = row_response t1 (roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "named"]) in
  let truncated = roster_response t2
      (roster_body ~truncated:true ~total:5 [keeper_record "beta" "other"]) in
  let earlier_row, _ = receive m row in
  let later_full, _ = receive earlier_row truncated in
  let earlier_full, _ = receive m truncated in
  let later_row, _ = receive earlier_full row in
  List.iter (fun state ->
    Alcotest.(check (option string)) "unlisted name is not confirmed absent" (Some "named")
      (runtime_of "alpha" state);
    Alcotest.(check bool) "the full read still reports truncation" true state.fleet.roster_truncated;
    Alcotest.(check (option int)) "the named count cannot replace the fleet total" (Some 5) state.fleet.roster_total)
    [later_full; later_row]

let () =
  Alcotest.run "notice_reads"
    [
      ( "layer 1: Pulse and runtime/resolved",
        [
          Alcotest.test_case
            "provider notices refresh balances and standing" `Quick
            test_provider_notices_read_runtime_resolved;
          Alcotest.test_case "Pulse refreshes runtime/resolved"
            `Quick test_the_pulse_plan_reads_runtime_resolved;
          Alcotest.test_case "Keepers reads runtime/resolved when it has none"
            `Quick test_keepers_reads_runtime_resolved_when_it_has_none;
          Alcotest.test_case
            "start-up reads runtime/resolved on every workspace" `Quick
            test_start_up_reads_runtime_resolved_on_every_workspace;
        ] );
      ( "Keeper row notifications",
        [ Alcotest.test_case "read scope follows the notice and bootstrap" `Quick test_keeper_notice_reads_one_row;
          Alcotest.test_case "crossed answers keep readable, unreadable and absent rows" `Quick
            test_older_roster_and_newer_named_answers;
          Alcotest.test_case "rows stay with the workspace that supplied the roster" `Quick test_roster_owner_changes;
          Alcotest.test_case "only the named row contributes extras" `Quick test_named_row_updates_only_its_extras;
          Alcotest.test_case "a truncated answer does not settle unseen names" `Quick
            test_truncated_roster_keeps_scoped_observations ] );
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
