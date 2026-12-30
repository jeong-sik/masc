(** RFC tui-rereads-what-the-notice-names: an observer notice re-reads only
    what it names. Each layer's checks are on the requests the store emits
    after the notice, by workspace. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 10_000_000_000L

let on_workspace ?(auth_session = Rbac.admin_session) ws =
  let m = Model.initial ~auth_session ~cols:140 ~rows:40 () in
  { m with nav = { m.nav with workspace = ws } }

let after_notice ?keeper dataset (m : Model.t) =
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
                   Wire_observer.Event
                     (Wire_observer.Dataset_changed { dataset; keeper });
               };
         })
  in
  cmds

let reads_runtime_resolved cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_runtime_resolved; _ } -> true
      | _ -> false)
    cmds

(* Where the accounts are drawn. *)
let account_views ?auth_session () = [ on_workspace ?auth_session Nav.Pulse ]

(* A usage report moves the account windows, not the runtime document. *)
let test_provider_notices_read_runtime_resolved () =
  let standing = `Provider_standing in
  Alcotest.(check bool)
    "Pulse reads runtimeResolved for its quota strip" true
    (reads_runtime_resolved (after_notice standing (on_workspace Nav.Pulse)));
  Alcotest.(check bool)
    "Keepers still reads runtimeResolved" true
    (reads_runtime_resolved (after_notice standing (on_workspace Nav.Keepers)));
  Alcotest.(check bool)
    "Runtime reads its own screen only" false
    (reads_runtime_resolved (after_notice standing (on_workspace Nav.Runtime)));
  List.iter
    (fun ws ->
      Alcotest.(check bool)
        "a usage report leaves runtimeResolved alone" false
        (reads_runtime_resolved
           (after_notice `Provider_usage (on_workspace ws))))
    [ Nav.Pulse; Nav.Keepers; Nav.Runtime ]

let test_the_pulse_plan_reads_runtime_resolved () =
  Alcotest.(check bool)
    "a forced Pulse plan refreshes the quota strip" true
    (reads_runtime_resolved
       (View_fetches.fetches_for_current_view ~force:true
          (on_workspace Nav.Pulse)));
  Alcotest.(check bool)
    "a runtime config notice refreshes the Pulse quota strip" true
    (reads_runtime_resolved
       (after_notice `Runtime_config (on_workspace Nav.Pulse)))

let reads_runtime_accounts cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_runtime_accounts; _ } -> true
      | _ -> false)
    cmds

(* The operator's account usage is an admin read. A usage, config or standing
   notice re-reads it on the views that draw it, for an admin only; a worker's
   session never asks for it. The account read carries the standing the server
   decides (RFC quotas D4), so a standing notice moves it. *)
let test_usage_notices_read_accounts_for_admins_only () =
  List.iter
    (fun dataset ->
      List.iter
        (fun m ->
          Alcotest.(check bool)
            "an admin session re-reads the accounts" true
            (reads_runtime_accounts (after_notice dataset m)))
        (account_views ());
      List.iter
        (fun m ->
          Alcotest.(check bool)
            "a worker session never asks for the accounts" false
            (reads_runtime_accounts (after_notice dataset m)))
        (account_views ~auth_session:Rbac.worker_session ()))
    [ `Provider_usage; `Runtime_config; `Provider_standing ];
  Alcotest.(check bool)
    "a forced Pulse plan reads the accounts for an admin" true
    (reads_runtime_accounts
       (View_fetches.fetches_for_current_view ~force:true (on_workspace Nav.Pulse)));
  Alcotest.(check bool)
    "a forced Pulse plan asks a worker for no accounts" false
    (reads_runtime_accounts
       (View_fetches.fetches_for_current_view ~force:true
          (on_workspace ~auth_session:Rbac.worker_session Nav.Pulse)))

(* The TUI opens on Pulse, so the Pulse plan used to be the start-up read that
   filled runtimeResolved for other views. Keepers draws the runtime options
   in the dive header's runtime label, the chat and the image pills, so it
   reads them itself when it has none. *)
let test_keepers_reads_runtime_resolved_when_it_has_none () =
  let _, cmds =
    Update.execute_action ~now:t0 (on_workspace Nav.Pulse)
      (Keymap.Switch_workspace Nav.Keepers)
  in
  Alcotest.(check bool)
    "switching to Keepers reads runtimeResolved" true
    (reads_runtime_resolved cmds)

let workspace_name = function
  | Nav.Pulse -> "Pulse"
  | Nav.Work -> "Work"
  | Nav.Knowledge -> "Knowledge"
  | Nav.Keepers -> "Keepers"
  | Nav.Runtime -> "Runtime"
  | Nav.Infra -> "Infra"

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

(* The server sends the [Runtime_resolved] observation with every provider
   standing change and usage report. Each of those has its own notice that
   re-reads the accounts, so the observation re-reads the runtime document
   only. A runtime config commit sends [Runtime_config_changed], which moves
   both. *)
let test_runtime_document_observation_leaves_the_accounts_alone () =
  List.iter
    (fun m ->
      let _, cmds = observe `Runtime_resolved m in
      Alcotest.(check bool) "the observation re-reads runtimeResolved" true
        (reads_runtime_resolved cmds);
      Alcotest.(check bool) "the observation leaves the accounts alone" false
        (reads_runtime_accounts cmds);
      let _, cmds = deliver_notice Wire_observer.Runtime_config_changed m in
      Alcotest.(check bool) "a config commit re-reads the accounts for an admin" true
        (reads_runtime_accounts cmds))
    (account_views ());
  List.iter
    (fun m ->
      let _, cmds = deliver_notice Wire_observer.Runtime_config_changed m in
      Alcotest.(check bool) "a config commit asks a worker for no accounts" false
        (reads_runtime_accounts cmds))
    (account_views ~auth_session:Rbac.worker_session ())

let one_account : Wire_account_usage.provider_usage_windows =
  {
    accounts =
      [
        {
          scope = "account:1";
          scope_id = "a1";
          credential_source = Wire_account_usage.Source_env "OPENAI_API_KEY";
          runtime_ids = [ "openai.gpt5" ];
          credential_state = None;
          providers = [ { id = "openai"; display_name = "OpenAI" } ];
          state = Wire_account_usage.Account_not_reported_since_start;
          cost_state = Format_val.Unreported;
          standing = None;
        };
      ];
  }

(* An admin's account read must not outlive the admin role: whatever draws from
   the stored value would still show it. *)
let test_losing_admin_drops_the_account_usage () =
  let admin = on_workspace Nav.Pulse in
  let admin =
    {
      admin with
      runtime =
        Runtime_accounts_store.apply_usage_windows ~observed_at:t0 one_account admin.runtime;
    }
  in
  Alcotest.(check bool) "the admin holds the accounts" true
    (Option.is_some (Observed.to_option admin.runtime.usage_windows));
  let demoted = Update_session.purge_disallowed_state ~session:Rbac.worker_session admin in
  Alcotest.(check bool) "a worker session holds no accounts" true
    (Option.is_none (Observed.to_option demoted.runtime.usage_windows));
  let kept = Update_session.purge_disallowed_state ~session:Rbac.admin_session admin in
  Alcotest.(check bool) "an admin session keeps them" true
    (Option.is_some (Observed.to_option kept.runtime.usage_windows))

let models_metrics_reads cmds =
  List.length
    (List.filter
       (function
         | Cmd.Http_get { req = Cmd.Get_models_metrics _; _ } -> true
         | _ -> false)
       cmds)

let reads_efficiency cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_efficiency; _ } -> true
      | _ -> false)
    cmds

let no_models_metrics : Wire_model_metrics.models_metrics_snapshot =
  {
    window_minutes = Wire_model_metrics.models_chart_window_minutes;
    bucket_minutes = Wire_model_metrics.models_chart_bucket_minutes;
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
      Runtime_spend_store.apply_models_metrics ~observed_at:t0 no_models_metrics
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

let empty_schedule_page : Wire_schedules.schedule_page =
  { rows = []; next_cursor = None; total = Some 0; active = Some 0;
    due = Some 0; delivered = Some 0; dispatch_failed = Some 0 }

let reads_schedule_page cmds =
  List.exists
    (function
      | Cmd.Http_get { req = Cmd.Get_schedule_page _; _ } -> true
      | _ -> false)
    cmds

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

let keeper_record ?(phase = "") ?recent_turns ?candle_balance_milli name runtime =
  `Assoc
    [ "name", `String name
    ; ( "observation"
      , `Assoc
          [ "__typename", `String "KeeperRosterReady"
          ; "group", `Null
          ; "meta", `Assoc [ "sandboxProfile", `String "microvm" ]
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
          ; "turnFailureStreak", `Null
          ; "recentTurns", Option.value ~default:`Null recent_turns
          ; "keepaliveRunning", `Bool true
          ; "activationMode", `String "autonomous"
          ; "runtimeId", `String runtime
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
          ; ( "candleBalanceMilli"
            , match candle_balance_milli with
              | Some n -> `String (Int.to_string n)
              | None -> `Null )
          ] )
    ]

let unreadable_record ?profile ?balance name message =
  `Assoc
    [ "name", `String name
    ; ( "observation"
      , `Assoc
          [ "__typename", `String "KeeperRosterUnreadable"
          ; "effectiveMetaError", `Assoc [ "message", `String message ]
          ; ("persistedMeta", match profile with
             | None -> `Null
             | Some value -> `Assoc [ "sandboxProfile", `String value ])
          ; ("candleBalanceMilli", match balance with
             | None -> `Null
             | Some n -> `String (Int.to_string n))
          ] )
    ]

let roster_body ?name ?(owner = "roster-owner") ?(truncated = false) ?candle ~total rows =
  `Assoc
    [ ( "data"
      , `Assoc
          [ ( "keepers"
            , `Assoc
                [ "observerInstanceId", `String owner
                ; "members", `List rows
                ; "total", `Int total
                ; "truncated", `Bool truncated
                ; "name", (match name with None -> `Null | Some n -> `String n)
                ; "candle", Option.value ~default:`Null candle
                ] )
          ] )
    ]

let roster_response started_at body =
  let roster = ok (Wire_keepers_roster.decode_keepers_roster ~observed_at:started_at body) in
  let extras = ok (Wire_keepers_roster.decode_keepers_roster_extras body) in
  Msg.Reply_keepers_roster { started_at; result = Ok (roster, Some extras, Wire_keepers_roster.roster_observer_instance_id body) }

let row_response ?(keeper="alpha") ?(observer_instance_id="roster-owner") started_at body =
  let result = Wire_keepers_roster.decode_named_roster_row ~keeper ~observer_instance_id ~observed_at:started_at body
      |> Result.map_error (fun detail -> Msg.Decode_error detail) in
  Msg.Reply_keeper_row { started_at; keeper; observer_instance_id; result }

let receive (m : Model.t) reply =
  Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply })

let runtime_of name (m : Model.t) =
  Option.bind (Fleet_state.find_keeper ~name m.fleet) Wire_keepers_roster.keeper_runtime_id

let roster_requests cmds = cmds |> List.filter_map (function
  | Cmd.Http_get { req = (Cmd.Get_keepers_roster | Cmd.Get_keeper_row _) as req; _ } ->
      Some (Cmd.get_request_path req)
  | _ -> None)

let notify ?(at=t0) (m : Model.t) scope =
  Update.step ~now:at m
    (Msg.Sse_event { epoch = m.epoch; event = Msg.Sse_observer_delivery {
      cursor = Some 1; decoded = Wire_observer.Event (Wire_observer.Observation_changed
        {topic = `Keeper_runtime_trace; scope}) } })

let test_keeper_notice_reads_one_row () =
  let m = on_workspace Nav.Pulse in
  let reads m scope = notify m scope |> snd |> roster_requests in
  let full_path = Cmd.get_request_path Cmd.Get_keepers_roster in
  Alcotest.(check (list string)) "bootstrap reads membership" [full_path] (reads m (`Keeper "alpha"));
  let m, _ = receive m (roster_response t0 (roster_body ~total:1 [keeper_record "alpha" "old"])) in
  Alcotest.(check (list string)) "named trace reads the matching Keeper"
    [Wire_keepers_roster.dashboard_keeper_row_path ~keeper:"alpha"]
    (reads m (`Keeper "alpha"));
  Alcotest.(check (list string)) "new name goes straight to the full roster" [full_path]
    (reads m (`Keeper "beta"));
  Alcotest.(check (list string)) "workspace notice reads membership" [full_path] (reads m `Workspace);
  let incomplete, _ = receive m (roster_response t0 (roster_body ~total:2 [keeper_record "alpha" "old"])) in
  Alcotest.(check (list string)) "a count larger than the returned names requires a full list" [full_path]
    (reads incomplete (`Keeper "alpha"))

let test_older_roster_and_newer_named_answers () =
  let t1 = Clock.Mono.after_ms t0 1 and t2 = Clock.Mono.after_ms t0 2 in
  let full_a_b b_runtime = roster_body ~total:2 [keeper_record "alpha" "old"; keeper_record "beta" b_runtime] in
  let m, _ = receive (on_workspace Nav.Pulse) (roster_response t0 (full_a_b "before")) in
  List.iter (fun (row, want_runtime, want_unread) ->
    let m, _ = receive m (row_response t2 row) in
    let m, _ = receive m (roster_response t1 (full_a_b "after")) in
    Alcotest.(check (option string)) "the later named observation stands" want_runtime (runtime_of "alpha" m);
    Alcotest.(check bool) "unread observation is retained" want_unread
      (List.exists (fun (u : Wire_keepers_roster.unreadable_keeper) -> u.name = "alpha") m.fleet.unreadable_keepers);
    Alcotest.(check (option string)) "other Keeper is updated" (Some "after") (runtime_of "beta" m);
    Alcotest.(check (option int)) "total belongs to the full read" (Some 2) m.fleet.roster_total)
    [roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "new"], Some "new", false;
     roster_body ~name:"alpha" ~total:1
       [unreadable_record "alpha" "bad config"],
       None, true];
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

let test_applied_keeper_row_receipts () =
  let keeper = "alpha" and owner = "roster-owner" in
  let t n = Clock.Mono.after_ms t0 n in
  let initial = on_workspace Nav.Keepers in
  let old_epoch = initial.epoch in
  let current = { initial with epoch = Epoch.next old_epoch } in
  let row runtime = [keeper_record keeper runtime] in
  let roster = roster_body ~total:2 [keeper_record keeper "old"; keeper_record "beta" "old"] in
  let current, _ = receive current (roster_response t0 roster) in
  let answer ?(owner=owner) started_at rows =
    let body = roster_body ~name:keeper ~owner ~total:(List.length rows) rows in
    started_at, row_response ~keeper ~observer_instance_id:owner started_at body
  in
  let deliver ?epoch n (started_at, reply) expected label (before : Model.t) =
    let epoch = Option.value ~default:before.epoch epoch in
    let after, _ = Update.step ~now:(t n) before (Msg.Http_reply { epoch; reply }) in
    Alcotest.(check bool) "receipt time advances even for ignored replies" true
      (Clock.Mono.compare after.freshness.last_mono before.freshness.last_mono > 0);
    Alcotest.(check bool) label expected
      (Fleet_roster.applied_keeper_row ~keeper ~started_at ~before:before.fleet after.fleet);
    after
  in
  let same = answer (t 1) (row "old") in
  let accepted = deliver 2 same true "same value is a settled observation" current in
  let accepted = deliver 3 same true "an admitted equal timestamp installs a receipt" accepted in
  let beta = row_response ~keeper:"beta" (t 1)
      (roster_body ~name:"beta" ~total:1 [keeper_record "beta" "new"]) in
  let other, _ = Update.step ~now:(t 4) accepted (Msg.Http_reply { epoch = accepted.epoch; reply = beta }) in
  Alcotest.(check bool) "another row cannot settle this Keeper's existing read" false
    (Fleet_roster.applied_keeper_row ~keeper ~started_at:(t 1) ~before:accepted.fleet other.fleet);
  let held = deliver ~epoch:old_epoch 4 same false "a stale epoch cannot reuse its receipt" accepted in
  let held = deliver 5 (answer ~owner:"other" (t 1) (row "foreign")) false
      "a different Observer cannot reuse the receipt" held in
  let changed = deliver 6 (answer (t 5) (row "new")) true "new value is settled" held in
  let held = deliver 7 same false "an older named read cannot settle again" changed in
  Alcotest.(check (option string)) "the current row survived" (Some "new") (runtime_of keeper held);
  let waiting = deliver 9 (answer (t 8) []) false
      "membership recovery has no applied row" held in
  Alcotest.(check bool) "confirmed removal awaits the complete roster" true
    (Fleet_roster.roster_refresh_required waiting.fleet);
  let next_owner = "new-owner" in
  let event = Msg.Sse_observer_handshake {
    handshake = { instance_id = next_owner; replay = Fresh }; identity = None; needs_cold_resync = false } in
  let switched, _ = Update.step ~now:(t 10) changed (Msg.Sse_event { epoch = changed.epoch; event }) in
  let roster = roster_response (t 11) (roster_body ~owner:next_owner ~total:1 (row "new")) in
  let switched, _ = Update.step ~now:(t 11) switched (Msg.Http_reply { epoch = switched.epoch; reply = roster }) in
  let switched = deliver 13 (answer ~owner:next_owner (t 12) (row "new")) true
      "the replacement Observer settles its own row" switched in
  ignore (deliver 14 (answer (t 12) (row "old")) false
    "a late reply from the previous Observer cannot settle the replacement's read" switched : Model.t)

let ready_candle n =
  `Assoc
    [ "__typename", `String "KeeperCandleReady"
    ; "status", `String "ready"
    ; "issuedMilli", `String (Int.to_string n)
    ; "burnedMilli", `String "0"
    ; "circulatingMilli", `String (Int.to_string n)
    ]

let balance name (m : Model.t) = Fleet_state.String_map.find_opt name m.fleet.candle_balances_milli

let test_named_row_updates_extras_and_supply () =
  let rich name =
    keeper_record ~phase:"idle"
      ~recent_turns:(`Assoc [ "knownSince", `Float 1.; "slots", `List [] ])
      ~candle_balance_milli:9 name "old"
  in
  let initial supply =
    roster_body ~candle:(ready_candle supply) ~total:2 [rich "alpha"; rich "beta"]
  in
  let t1 = Clock.Mono.after_ms t0 1 and t2 = Clock.Mono.after_ms t0 2 in
  let m, _ = receive (on_workspace Nav.Pulse) (roster_response t0 (initial 20)) in
  let named =
    roster_body ~name:"alpha" ~candle:(ready_candle 12) ~total:1
      [keeper_record "alpha" "new"]
  in
  let m, cmds = receive m (row_response t2 named) in
  Alcotest.(check (list string)) "the successful row needs no second GET" [] (roster_requests cmds);
  let m, _ = receive m (roster_response t1 (initial 17)) in
  Alcotest.(check bool) "only the updated row loses its missing pulse" true
    (Option.is_none (Fleet_turns.turn_pulse m.fleet "alpha") && Option.is_some (Fleet_turns.turn_pulse m.fleet "beta"));
  Alcotest.(check bool) "only the updated row loses its missing diagnostic" true
    (Option.is_none (Fleet_roster.diagnostics_for ~keeper:"alpha" m.fleet)
     && Option.is_some (Fleet_roster.diagnostics_for ~keeper:"beta" m.fleet));
  Alcotest.(check (option int)) "missing named balance clears" None (balance "alpha" m);
  Alcotest.(check (option int)) "other supplied balance remains" (Some 9) (balance "beta" m);
  Alcotest.(check (option string)) "newer named Gate supplies the workspace summary" (Some "12")
    (match m.fleet.candle_summary_fallback with
     | Some (Wire_keepers_roster.Candle_ready s) -> Some s.circulating_milli
     | None | Some (Candle_off | Candle_disabled _) -> None)

let test_named_row_metadata_tracks_the_observation () =
  let t n = Clock.Mono.after_ms t0 n in
  let candle = ready_candle 20 in
  let initial =
    roster_body ~candle ~total:2
      [ keeper_record ~candle_balance_milli:9 "alpha" "old"; keeper_record "beta" "other" ]
  in
  let named at item m =
    let body = roster_body ~name:"alpha" ~candle ~total:1 [ item ] in
    let next, cmds = receive m (row_response (t at) body) in
    Alcotest.(check (list string)) "one row settles the change" [] (roster_requests cmds);
    next
  in
  let check_row label profile amount (m : Model.t) =
    let sandbox keeper =
      Option.map Wire_keepers_roster.sandbox_profile_label
        (Fleet_roster.sandbox_profile_of ~keeper m.fleet)
    in
    Alcotest.(check (option string)) (label ^ " profile") profile (sandbox "alpha");
    Alcotest.(check (option int)) (label ^ " balance") amount (balance "alpha" m);
    Alcotest.(check (option string)) "other row unchanged" (Some "microvm") (sandbox "beta")
  in
  let m, _ = receive (on_workspace Nav.Pulse) (roster_response t0 initial) in
  let ssh = unreadable_record ~profile:"remote_ssh" ~balance:7 "alpha" "missing target" in
  let m = named 2 ssh m in
  check_row "unreadable with a profile" (Some "remote_ssh") (Some 7) m;
  let m, _ = receive m (roster_response (t 1) initial) in
  check_row "older roster replays the newer row" (Some "remote_ssh") (Some 7) m;
  let m = named 3 (unreadable_record "alpha" "missing profile") m in
  check_row "missing values clear" None None m;
  let declared =
    `Assoc
      [ "name", `String "alpha"
      ; "observation", `Assoc
          [ "__typename", `String "KeeperRosterDeclared"
          ; "preparationRequirements", `List []
          ; "bootRefusal", `Null
          ; "candleBalanceMilli", `String "5" ] ]
  in
  let m = named 4 declared m in
  check_row "declared only" None (Some 5) m;
  let m = named 5 (keeper_record "alpha" "new") m in
  check_row "repaired" (Some "microvm") None m

let test_gate_candle_projection_changes () =
  let t n = Clock.Mono.after_ms t0 n in
  let rich who = keeper_record ~candle_balance_milli:9 who "admin" in
  let admin = roster_body ~candle:(ready_candle 20) ~total:2 [rich "alpha"; rich "beta"] in
  let start, _ = receive (on_workspace Nav.Pulse) (roster_response t0 admin) in
  List.iter (fun (candle, expected) ->
    let alpha = roster_body ~name:"alpha" ?candle ~total:1 [keeper_record "alpha" "changed"] in
    let m, cmds = receive start (row_response (t 3) alpha) in
    Alcotest.(check (list string)) "projection change rereads all members"
      [Cmd.get_request_path Cmd.Get_keepers_roster] (roster_requests cmds);
    let older_beta =
      roster_body ~name:"beta" ~candle:(ready_candle 20) ~total:1 [rich "beta"]
    in
    let m, _ = receive m (row_response ~keeper:"beta" (t 2) older_beta) in
    let m, _ = receive m (roster_response (t 1) admin) in
    Alcotest.(check bool) "the newest global Candle observation remains" true
      (m.fleet.candle_summary_fallback = expected);
    Alcotest.(check bool) "older row and full cannot restore administrator balances" true
      (Fleet_state.String_map.is_empty m.fleet.candle_balances_milli);
    let repaired, cmds = receive m (roster_response (t 4)
      (roster_body ?candle ~total:2 [keeper_record "alpha" "new"; keeper_record "beta" "new"])) in
    Alcotest.(check (list string)) "new full settles recovery" [] (roster_requests cmds);
    Alcotest.(check (option string)) "new row becomes visible" (Some "new") (runtime_of "alpha" repaired);
    Alcotest.(check (option int)) "full did not keep a missing administrator balance" None (balance "beta" repaired);
    let restored, _ = receive repaired (roster_response (t 5) admin) in
    Alcotest.(check (option int)) "a later full intentionally grants the balance again" (Some 9) (balance "beta" restored))
    [ None, None
    ; ( Some
          (`Assoc
            [ "__typename", `String "KeeperCandleDisabled"
            ; "status", `String "disabled"
            ; "reason", `String "offline"
            ])
      , Some (Wire_keepers_roster.Candle_disabled { reason = "offline" }) )
    ]

let test_unscoped_gate_uses_only_the_balances_it_supplies () =
  let roster item = roster_body ~owner:"" ~total:1 [item] in
  let plain = keeper_record "alpha" "old" in
  let m, _ = receive (on_workspace Nav.Pulse)
    (roster_response t0 (roster (keeper_record ~candle_balance_milli:7 "alpha" "old"))) in
  Alcotest.(check (option int)) "legacy full supplied this balance" (Some 7) (balance "alpha" m);
  let m, _ = receive m (roster_response (Clock.Mono.after_ms t0 1) (roster plain)) in
  Alcotest.(check (option int)) "legacy full no longer supplies that balance" None (balance "alpha" m)

let test_missing_members_wait_for_full () =
  let t n = Clock.Mono.after_ms t0 n in
  let initial = roster_body ~total:2 [keeper_record "alpha" "old"; keeper_record "beta" "other"] in
  let start, _ = receive (on_workspace Nav.Pulse) (roster_response t0 initial) in
  List.iter (fun body ->
    let waiting, cmds = receive start (row_response (t 3) body) in
    Alcotest.(check (list string)) "missing or incomplete row schedules the census"
      [Cmd.get_request_path Cmd.Get_keepers_roster] (roster_requests cmds);
    let waiting, _ = receive waiting (roster_response (t 1) initial) in
    let waiting, _ = notify ~at:(t 6) waiting (`Keeper "alpha") in
    let repaired, _ = receive waiting (roster_response (t 5) (roster_body ~total:1 [keeper_record "beta" "new"])) in
    Alcotest.(check (option int)) "new full supplies the actual total" (Some 1) repaired.fleet.roster_total;
    Alcotest.(check (option string)) "another notice did not starve recovery" None (runtime_of "alpha" repaired))
    [roster_body ~name:"alpha" ~total:0 []; roster_body ~name:"alpha" ~total:1 [];
     roster_body ~name:"alpha" ~truncated:true ~total:2 [keeper_record "alpha" "partial"]]

let test_roster_owner_changes () =
  let m = on_workspace Nav.Pulse in
  let t1 = Clock.Mono.after_ms t0 1 in
  let full = roster_body ~total:1 [keeper_record "alpha" "original"] in
  let before, _ = receive m (roster_response t0 full) in
  let newer, _ = receive before (row_response (Clock.Mono.after_ms t0 2)
      (roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "newer"])) in
  let legacy =
    roster_body ~owner:"" ~candle:(ready_candle 20) ~total:1
      [keeper_record ~candle_balance_milli:9 "alpha" "old-admin"]
  in
  let held, cmds = receive newer (roster_response t1 legacy) in
  Alcotest.(check (option string)) "older unscoped full cannot replace a newer bound row"
    (Some "newer") (runtime_of "alpha" held);
  Alcotest.(check (option int)) "older unscoped projection cannot restore an admin balance"
    None (balance "alpha" held);
  Alcotest.(check (list string)) "repair the scope with a fresh roster"
    [Cmd.get_request_path Cmd.Get_keepers_roster] (roster_requests cmds);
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

let turns_response ?owner started_at token =
  let rows : Wire_keeper_turns.keeper_turn_row list =
    [{ keeper_name = "alpha"; chat_control_token = Some token;
       state = Turn_active
         { lane = Lane_proactive; turn_ref = None; started_at_unix = 100.0;
           interrupt_token = token; preview_observed_through = None; preview = None } }]
  in
  Msg.Reply_keeper_turns { started_at; result = Ok (rows, owner) }

let test_turns_stay_with_roster_owner () =
  let t1 = Clock.Mono.after_ms t0 1 in
  let t2 = Clock.Mono.after_ms t0 2 in
  let turns started_at owner token =
    turns_response ~owner started_at token
  in
  let active (m : Model.t) =
    Fleet_state.active_turn_for ~keeper:"alpha" m.fleet
    |> Option.map (fun (turn : Wire_keeper_turns.active_turn) -> turn.interrupt_token)
  in
  let control (m : Model.t) = Fleet_turns.chat_control_token_for ~keeper:"alpha" m.fleet in
  let before, _ = receive (on_workspace Nav.Pulse)
    (roster_response t0 (roster_body ~total:1 [keeper_record "alpha" "old"])) in
  let before, _ = receive before (turns t0 "roster-owner" "old-turn") in
  Alcotest.(check (option string)) "the old turn was visible" (Some "old-turn") (active before);
  let event =
    Msg.Sse_observer_handshake
      { handshake = { instance_id = "new-owner"; replay = Fresh };
        identity = None; needs_cold_resync = false }
  in
  let next, cmds = Update.step ~now:t1 before (Msg.Sse_event { epoch = before.epoch; event }) in
  Alcotest.(check int) "the new Observer reads turns from Pulse" 1
    (List.length (List.filter (function
       | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true
       | _ -> false) cmds));
  Alcotest.(check (option string)) "the previous turn is gone at the boundary" None (active next);
  Alcotest.(check (option string)) "the previous control token is gone" None (control next);
  let before_roster, _ = receive (on_workspace Nav.Pulse) (turns t0 "roster-owner" "old-turn") in
  let reset =
    Msg.Sse_observer_handshake
      { handshake = { instance_id = "new-owner"; replay = Reset Instance_changed };
        identity = None; needs_cold_resync = true }
  in
  let reset, _ = Update.step ~now:t1 before_roster (Msg.Sse_event { epoch = before_roster.epoch; event = reset }) in
  Alcotest.(check (option string)) "an explicit reset clears turns even before a roster was read" None (active reset);
  let receive_now (m : Model.t) reply =
    Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let next, _ = receive_now next (turns t0 "roster-owner" "delayed-turn") in
  Alcotest.(check bool) "the delayed reply leaves the new read pending" true
    (Observed.is_loading next.fleet.turns);
  let next, _ = receive_now next
    (roster_response t2 (roster_body ~owner:"new-owner" ~total:1 [keeper_record "alpha" "new"])) in
  Alcotest.(check (option string)) "same name in the new roster has no old turn" None (active next);
  let fresh, _ = receive_now next (turns t2 "new-owner" "new-turn") in
  Alcotest.(check (option string)) "the new roster gets its own turn" (Some "new-turn") (active fresh);
  let wrong, _ = receive_now next (turns t2 "roster-owner" "foreign-turn") in
  Alcotest.(check bool) "a mismatching current response requires a handshake" false (Epoch.equal next.epoch wrong.epoch);
  Alcotest.(check (option string)) "the other Observer supplies no turn" None (active wrong)

let test_turns_arrive_before_the_first_observer () =
  let t1 = Clock.Mono.after_ms t0 1 and t2 = Clock.Mono.after_ms t0 2 in
  let current = "roster-owner" in
  let from_http ~now (m : Model.t) reply =
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply }) in
  let handshake ~now (m : Model.t) =
    Update.step ~now m (Msg.Sse_event { epoch = m.epoch; event = Msg.Sse_observer_handshake
      { handshake = { instance_id = current; replay = Fresh }; identity = None; needs_cold_resync = false } }) in
  let roster ~now m = from_http ~now m (roster_response now
    (roster_body ~owner:current ~total:1 [keeper_record "alpha" "current"])) in
  let turn_reads cmds = cmds |> List.filter (function
    | Cmd.Http_get { req = Cmd.Get_keeper_turns; _ } -> true | _ -> false) |> List.length in
  let token (m : Model.t) = Fleet_turns.chat_control_token_for ~keeper:"alpha" m.fleet in
  let probing = on_workspace Nav.Keepers in
  let probing =
    { probing with auth_session = Rbac.Probing_identity { auth_methods = Rbac.default_auth_methods } }
  in
  let admin_whoami : Wire_common.auth_whoami =
    {
      principal = { kind = Rbac.Human; id = "usr-admin" };
      role = Rbac.Admin;
      binding = { kind = Rbac.Session; id = "ses-1" };
    }
  in
  let initial, boot = from_http ~now:t0 probing (Msg.Reply_auth_whoami (Ok admin_whoami)) in
  Alcotest.(check bool) "Keepers bootstrap opens the Observer" true
    (List.exists (function Cmd.Sync_streams { streams; _ } ->
       List.exists (Subscriptions.equal_stream_id Subscriptions.Stream_observer) streams
       | _ -> false) boot);
  Alcotest.(check int) "Keepers bootstrap requests turns" 1 (turn_reads boot);
  List.iter (fun (first, second) ->
    let early, _ = from_http ~now:t0 initial (turns_response ~owner:"previous" t0 "old-token") in
    let next, cmds = first ~now:t1 early in
    Alcotest.(check (option string)) "first authority retires the old control" None (token next);
    Alcotest.(check bool) "old active turn is gone" true
      (Option.is_none (Fleet_state.active_turn_for ~keeper:"alpha" next.fleet));
    Alcotest.(check int) "one fresh turns request" 1 (turn_reads cmds);
    let late, _ = from_http ~now:t2 next (turns_response ~owner:"previous" t0 "late-token") in
    Alcotest.(check bool) "old reply leaves the current request pending" true (Observed.is_loading late.fleet.turns);
    let settled, more = second ~now:t2 late in
    Alcotest.(check int) "confirming the same authority does not refetch" 0 (turn_reads more);
    let current_turns, _ = from_http ~now:t2 settled (turns_response ~owner:current t2 "new-token") in
    Alcotest.(check (option string)) "new control belongs to this Observer" (Some "new-token") (token current_turns);
    let _, notice = notify ~at:t2 current_turns (`Keeper "alpha") in
    let gets = notice |> List.filter_map (function
      | Cmd.Http_get { req; _ } -> Some (Cmd.get_request_path req) | _ -> None) in
    Alcotest.(check (list string)) "stable named notice has exactly one GET"
      [Cmd.get_request_path (Cmd.Get_keeper_row { keeper = "alpha"; observer_instance_id = current })] gets;
    List.iter (fun owner ->
      let early, _ = from_http ~now:t0 initial (turns_response ?owner t0 "kept-token") in
      let kept, cmds = first ~now:t1 early in
      Alcotest.(check (option string)) "matching and legacy turns survive bootstrap" (Some "kept-token") (token kept);
      Alcotest.(check int) "no replacement read for compatible turns" 0 (turn_reads cmds))
      [Some current; None])
    [handshake, roster; roster, handshake]

let test_full_roster_owns_the_displayed_page () =
  let t n = Clock.Mono.after_ms t0 n in
  let m, _ = receive (on_workspace Nav.Pulse)
      (roster_response t0 (roster_body ~total:1 [keeper_record "alpha" "original"])) in
  let row at = row_response (t at) (roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "named"]) in
  let page at = roster_response (t at) (roster_body ~truncated:true ~total:5 [keeper_record "beta" "other"]) in
  List.iter (fun (first, second, refresh) ->
    let first, _ = receive m first in
    let final, cmds = receive first second in
    Alcotest.(check (option string)) "off-page member is never spliced into the roster" None (runtime_of "alpha" final);
    Alcotest.(check int) "the page contains exactly the returned rows" 1 (List.length (Fleet_state.keepers_list final.fleet));
    Alcotest.(check (option int)) "total belongs to the census" (Some 5) final.fleet.roster_total;
    Alcotest.(check bool) "a newer row missing in an older page requires a fresh census" refresh
      (roster_requests cmds <> []);
    let settled, _ = receive final (page 5) in
    let _, plans = notify ~at:(t 6) settled (`Keeper "beta") in
    Alcotest.(check (list string)) "an incomplete page rereads the actual page"
      [Cmd.get_request_path Cmd.Get_keepers_roster] (roster_requests plans))
    [row 1, page 2, false; page 2, row 1, false; row 2, page 1, true; page 1, row 2, true]

let test_work_entry_shares_the_current_planning_read () =
  let m = on_workspace Nav.Runtime in
  let read = Cmd.read_of_get ~epoch:m.epoch ~now:t0 Cmd.Get_planning in
  let loading = Observed.reserve read Observed.unreported in
  let sent =
    { m with work = { m.work with planning_goals = loading; planning = loading } }
  in
  let count cmds =
    List.length (List.filter (function
      | Cmd.Http_get { req = Cmd.Get_planning; _ } -> true
      | _ -> false) cmds)
  in
  let work_key ~now m =
    Update.step ~now m
      (Msg.Key_event
         { key = Keymap.Input.Char "2"; mods = { ctrl = false; alt = false; shift = false } })
  in
  let work, cmds = work_key ~now:t0 sent in
  Alcotest.(check int) "Work joins the Goals and Tasks already out" 0 (count cmds);
  let goals, _ =
    Update.step ~now:t0 work
      (Msg.Http_reply { epoch = work.epoch; reply = Msg.Reply_planning_goals [] })
  in
  let tasks, cmds = Nav_open.navigate_menu_target goals (Nav.Menu_work Nav.Work_tasks) in
  Alcotest.(check int) "Tasks joins its outstanding call after Goals land" 0 (count cmds);
  let check label expected cmds = Alcotest.(check int) label expected (count cmds) in
  check "explicit refresh still reads" 1 (View_fetches.fetches_for_current_view ~force:true tasks);
  check "the named backlog notice still reads" 1 (after_notice `Backlog tasks);
  check "a notice during the call permits another read" 1
    (View_fetches.fetches_for_current_view { tasks with work = Work_store.invalidate_planning tasks.work });
  check "first key after an idle deadline rereads" 1 (snd (work_key ~now:read.deadline_ns goals));
  check "the previous epoch cannot fill the view" 1
    (View_fetches.fetches_for_current_view { tasks with epoch = Epoch.next tasks.epoch });
  let snapshot : Wire_planning.planning_snapshot = { goals = []; tasks = [] } in
  let refreshing =
    Observed.known ~observed_at:t0 snapshot |> Observed.invalidate |> Observed.reserve read
  in
  let plan_slot planning =
    View_fetches.fetches_for_current_view { tasks with work = { tasks.work with planning } }
  in
  check "a current read also covers its previous stale rows" 0 (plan_slot refreshing);
  check "a retryable Tasks failure is read again" 1
    (plan_slot (Observed.failed ~reason:"HTTP 503" ~retryable:true ~at:t0));
  let refused = Observed.failed ~reason:"HTTP 403" ~retryable:false ~at:t0 in
  let unavailable = { tasks.work with planning_goals = refused; planning = Observed.unreported } in
  check "a final Goals refusal holds even with no Tasks" 0
    (View_fetches.fetches_for_current_view { tasks with work = unavailable })

(* Dataset notices for slots the TUI draws: harness verdicts, MCP clients,
   account emails, lanes, repositories, Keeper costs and Keeper metrics. Each
   notice turns the named slots stale, and a slot whose screen is shown is
   also read. *)
let notice ?keeper dataset m =
  deliver_notice (Wire_observer.Dataset_changed { dataset; keeper }) m

let get_count pred cmds =
  List.length
    (List.filter
       (function Cmd.Http_get { req; _ } -> pred req | _ -> false)
       cmds)

let is_harness_health = function Cmd.Get_harness_health -> true | _ -> false
let is_mcp_clients = function Cmd.Get_mcp_clients -> true | _ -> false
let is_setup_inventory = function Cmd.Get_setup_inventory -> true | _ -> false
let is_repositories = function Cmd.Get_repositories -> true | _ -> false
let is_repository_pulls = function Cmd.Get_repository_pulls -> true | _ -> false
let is_repository_detail = function
  | Cmd.Get_repository_detail _ -> true
  | _ -> false
let is_keeper_costs = function Cmd.Get_keeper_costs _ -> true | _ -> false

let is_keeper_metrics_of name = function
  | Cmd.Get_keeper_metrics { keeper } -> String.equal keeper name
  | _ -> false

let is_keeper_metrics = function Cmd.Get_keeper_metrics _ -> true | _ -> false

let fresh data = Observed.known ~observed_at:t0 data

let with_work_tab tab (m : Model.t) = { m with work = Work_store.set_tab tab m.work }

let with_runtime_tab tab (m : Model.t) =
  { m with runtime = { m.runtime with active_tab = tab } }

let with_infra_tab tab (m : Model.t) =
  { m with infra = { m.infra with active_tab = tab } }

let empty_harness_health : Wire_verification.harness_health =
  {
    generated_at = 0.0;
    scope_note = "";
    last_signal_at = None;
    calibration =
      {
        total_verdicts = 0;
        approve_count = 0;
        reject_count = 0;
        labeled_count = 0;
        false_positive_count = 0;
        false_negative_count = 0;
        agreement_rate = Some 0.0;
        distinct_runtime_count = 0;
        verdicts_with_generator_runtime = 0;
        distinct_runtime_rate = None;
        unreadable_record_count = 0;
      };
    recent_verdicts = [];
    unreadable_verdicts_count = 0;
  }

let on_harness_tab (m : Model.t) =
  let m = with_work_tab Nav.Work_harness m in
  {
    m with
    work =
      {
        m.work with
        harness_health = fresh empty_harness_health;
        harness_read = fresh ();
      };
  }

let test_harness_verdicts_notice_rereads_the_open_tab () =
  let next, cmds = notice `Harness_verdicts (on_harness_tab (on_workspace Nav.Work)) in
  Alcotest.(check int) "the Harness tab reads the health once" 1
    (get_count is_harness_health cmds);
  Alcotest.(check bool) "the read marker is stale" true
    (Observed.is_stale next.work.harness_read);
  Alcotest.(check bool) "the drawn health is stale" true
    (Observed.is_stale next.work.harness_health)

let test_harness_verdicts_notice_on_another_tab_waits () =
  let m = with_work_tab Nav.Work_tasks (on_workspace Nav.Work) in
  let m = { m with work = { m.work with harness_read = fresh () } } in
  let next, cmds = notice `Harness_verdicts m in
  Alcotest.(check int) "another Work tab reads nothing" 0
    (get_count is_harness_health cmds);
  Alcotest.(check bool) "the read marker is stale" true
    (Observed.is_stale next.work.harness_read);
  let opened = with_work_tab Nav.Work_harness next in
  Alcotest.(check bool) "opening the Harness tab reads the health" true
    (get_count is_harness_health (View_fetches.fetches_for_current_view opened) > 0)

let test_harness_verdicts_notice_during_a_read () =
  let base = on_workspace Nav.Work in
  let read = Cmd.read_of_get ~epoch:base.epoch ~now:t0 Cmd.Get_harness_health in
  let m = with_work_tab Nav.Work_harness base in
  let m =
    { m with work = { m.work with harness_read = Observed.reserve read Observed.unreported } }
  in
  Alcotest.(check int) "the plan does not start a second read" 0
    (get_count is_harness_health (View_fetches.fetches_for_current_view m));
  let pending, cmds = notice `Harness_verdicts m in
  Alcotest.(check int) "the notice asks for one more read" 1
    (get_count is_harness_health cmds);
  let settled, _ =
    receive pending (Msg.Reply_harness_health (Ok empty_harness_health))
  in
  Alcotest.(check bool) "the answer that predates the notice stays stale" true
    (Observed.is_stale settled.work.harness_read)

let on_connectors_tab (m : Model.t) =
  let m = with_runtime_tab Nav.Runtime_connectors m in
  {
    m with
    runtime =
      {
        m.runtime with
        mcp_clients = fresh { Wire_mcp_clients.clients = []; read_failures = [] };
      };
  }

let test_clients_notice_rereads_the_open_tab () =
  let next, cmds = notice `Clients (on_connectors_tab (on_workspace Nav.Runtime)) in
  Alcotest.(check int) "the Connectors tab reads the clients once" 1
    (get_count is_mcp_clients cmds);
  Alcotest.(check bool) "the clients are stale" true
    (Observed.is_stale next.runtime.mcp_clients)

let test_mcp_clients_filter_preserves_snapshot_and_read_failures () =
  let sample_client : Wire_mcp_clients.mcp_client_row =
    {
      name = "codex-mcp-client";
      agent_type = "mcp";
      keeper_name = Some "keeper-alpha";
      keeper_id = Some "k-1";
      status = "connected";
      current_task = None;
      session_bound_at_unix = None;
      last_seen_unix = None;
      capabilities = [ "tools" ];
    }
  in
  let rt =
    Runtime_state.empty
    |> Runtime_mcp_store.apply_mcp_clients ~observed_at:t0
         {
           Wire_mcp_clients.clients = [ sample_client ];
           read_failures = [ "keeper_registry: timeout" ];
         }
    |> Runtime_store.set_filter "zzz"
  in
  Alcotest.(check int) "non-matching filter hides rows" 0
    (List.length (Runtime_mcp_store.filtered_mcp_clients rt));
  let retained_count =
    match Observed.to_option rt.mcp_clients with
    | Some (snap : Wire_mcp_clients.mcp_clients_snapshot) -> List.length snap.clients
    | None -> Alcotest.fail "expected Observed.Value for mcp_clients"
  in
  Alcotest.(check int) "underlying snapshot retains connected client" 1
    retained_count;
  Alcotest.(check (list string)) "read_failures retained alongside filtered rows"
    [ "keeper_registry: timeout" ]
    (Runtime_mcp_store.mcp_client_read_failures rt)

let test_clients_notice_on_another_tab_waits () =
  let m = with_runtime_tab Nav.Runtime_models (on_workspace Nav.Runtime) in
  let m =
    {
      m with
      runtime =
        {
          m.runtime with
          mcp_clients = fresh { Wire_mcp_clients.clients = []; read_failures = [] };
        };
    }
  in
  let next, cmds = notice `Clients m in
  Alcotest.(check int) "another Runtime tab reads nothing" 0
    (get_count is_mcp_clients cmds);
  Alcotest.(check bool) "the clients are stale" true
    (Observed.is_stale next.runtime.mcp_clients);
  let opened = with_runtime_tab Nav.Runtime_connectors next in
  Alcotest.(check bool) "opening the Connectors tab reads the clients" true
    (get_count is_mcp_clients (View_fetches.fetches_for_current_view opened) > 0)

let test_binding_ack_outside_connectors () =
  let reads_connectors cmds =
    List.exists (function Cmd.Http_get { req = Cmd.Get_connectors _; _ } -> true | _ -> false) cmds
  in
  let reply generation result = Msg.Reply_connectors { generation; result } in
  let open Wire_connectors in
  let connector =
    { connector_id = "telegram"; display_name = "Telegram";
      connection = Connector_connected; enabled = true;
      config_state = Config_enabled; error = None;
      configured_bindings = Some (Bindings_read []); gateway = None }
  in
  let old_rows = [ connector ] in
  let new_rows =
    [ { connector with configured_bindings =
          Some (Bindings_read
            [ { target = Channel_target "C01"; keeper_name = "alpha"; stance = None } ]) } ]
  in
  let shown = with_runtime_tab Nav.Runtime_connectors (on_workspace Nav.Runtime) in
  let initial = shown.runtime.connector_generation in
  let cached, _ = receive shown (reply initial (Ok old_rows)) in
  let switch m ws = Update.execute_action ~now:t0 m (Keymap.Switch_workspace ws) in
  let away, _ = switch cached Nav.Work in
  let refused = Msg.Http_error { status = 403; body = ""; api_error = None } in
  let unknown = Msg.Decode_error "missing binding receipt" in
  let ack m result =
    receive m (Msg.Reply_binding_change { modal_submission_id = Some 1; result })
  in
  List.iter
    (fun result ->
      let stale, cmds = ack away result in
      Alcotest.(check bool) "the hidden list waits until it is opened" false
        (reads_connectors cmds);
      Alcotest.(check bool) "the hidden list is stale" true
        (Observed.is_stale stale.runtime.connectors);
      let stale, _ = receive stale (reply initial (Ok old_rows)) in
      Alcotest.(check bool) "a pre-save answer cannot make the hidden list fresh" true
        (Observed.is_stale stale.runtime.connectors);
      let opened, cmds = switch stale Nav.Runtime in
      let generation = List.find_map (function
        | Cmd.Http_get { req = Cmd.Get_connectors generation; _ } -> Some generation
        | _ -> None) cmds |> Option.get in
      Alcotest.(check bool) "opening Connectors requests the new list" true
        (generation <> initial && generation = opened.runtime.connector_generation);
      Alcotest.(check bool) "a delayed read leaves the prior list visible and stale" true
        (Observed.is_stale opened.runtime.connectors
         && Observed.to_option opened.runtime.connectors = Some old_rows);
      let failed, _ = receive opened (reply generation (Error unknown)) in
      Alcotest.(check bool) "a failed read retains stale rows with an error" true
        (Observed.is_stale failed.runtime.connectors
         && Observed.to_option failed.runtime.connectors = Some old_rows
         && Option.is_some (Observed.read_failure failed.runtime.connectors));
      let away, _ = switch failed Nav.Work in
      let reopened, cmds = switch away Nav.Runtime in
      Alcotest.(check bool) "reopening retries the read" true (reads_connectors cmds);
      let updated, _ = receive reopened (reply generation (Ok new_rows)) in
      let updated, _ = receive updated (reply initial (Ok old_rows)) in
      let updated, _ = receive updated (reply initial (Error unknown)) in
      Alcotest.(check bool) "neither stale success nor stale failure can replace the new list" true
        (not (Observed.is_stale updated.runtime.connectors)
         && Observed.to_option updated.runtime.connectors = Some new_rows))
    [ Ok Binding_as_written; Error refused; Error unknown ];
  let stale, cmds = ack cached (Ok Binding_as_written) in
  Alcotest.(check bool) "an open list is marked stale and refreshed immediately" true
    (Observed.is_stale stale.runtime.connectors && reads_connectors cmds)

let empty_setup_inventory : Wire_setup_inventory.setup_inventory =
  { integrations = []; account_emails = [] }

let with_fresh_setup_inventory (m : Model.t) =
  { m with runtime = { m.runtime with setup_inventory = fresh empty_setup_inventory } }

let test_account_emails_notice_reads_where_they_are_drawn () =
  let next, cmds =
    notice `Account_emails (with_fresh_setup_inventory (on_workspace Nav.Keepers))
  in
  Alcotest.(check int) "Keepers reads the setup inventory once" 1
    (get_count is_setup_inventory cmds);
  Alcotest.(check bool) "Keepers leaves runtimeResolved alone" false
    (reads_runtime_resolved cmds);
  Alcotest.(check bool) "Keepers marks the inventory stale" true
    (Observed.is_stale next.runtime.setup_inventory)

let test_account_emails_notice_elsewhere_only_marks_stale () =
  let personal =
    let m = on_workspace Nav.Keepers in
    { m with fleet = { m.fleet with fleet_mode = Nav.Fleet_personal } }
  in
  let account_overlay =
    let m = on_workspace Nav.Pulse in
    { m with nav = { m.nav with overlay = Some Nav.Account } }
  in
  List.iter
    (fun (label, m) ->
      let next, cmds = notice `Account_emails (with_fresh_setup_inventory m) in
      Alcotest.(check int) (label ^ " reads nothing") 0
        (get_count is_setup_inventory cmds);
      Alcotest.(check bool) (label ^ " marks the inventory stale") true
        (Observed.is_stale next.runtime.setup_inventory))
    [
      ( "Connectors",
        with_runtime_tab Nav.Runtime_connectors (on_workspace Nav.Runtime) );
      ( "the job runs",
        with_runtime_tab Nav.Runtime_job_runs (on_workspace Nav.Runtime) );
      ( "Models",
        with_runtime_tab Nav.Runtime_models (on_workspace Nav.Runtime) );
      ("the Account overlay", account_overlay);
      ("personal Keepers", personal);
    ]

(* RFC a-notice-names-the-read-that-changed 3.7: the server sends
   [provider_accounts] after a write that can change a person's list of
   provider accounts. The Account overlay and the Keepers of a personal
   session draw the list and read it again; another screen marks it stale,
   and the list is read when a screen that draws it opens. *)
let is_provider_accounts = function Cmd.Get_auth_provider_accounts _ -> true | _ -> false

let with_fresh_provider_accounts (m : Model.t) =
  {
    m with
    account =
      {
        m.account with
        provider_accounts = fresh { Wire_account.provider_accounts = []; runtimes = [] };
      };
  }

let test_provider_accounts_notice_reads_where_the_list_is_drawn () =
  let account_overlay =
    let m = on_workspace Nav.Pulse in
    { m with nav = { m.nav with overlay = Some Nav.Account } }
  in
  let personal =
    let m = on_workspace Nav.Keepers in
    { m with fleet = { m.fleet with fleet_mode = Nav.Fleet_personal } }
  in
  List.iter
    (fun (label, m) ->
      let next, cmds = observe `Provider_accounts (with_fresh_provider_accounts m) in
      Alcotest.(check int) (label ^ " reads the account list once") 1
        (get_count is_provider_accounts cmds);
      Alcotest.(check bool) (label ^ " marks the list stale") true
        (Observed.is_stale next.account.provider_accounts))
    [ ("the Account overlay", account_overlay); ("personal Keepers", personal) ];
  let next, cmds =
    observe `Provider_accounts (with_fresh_provider_accounts (on_workspace Nav.Pulse))
  in
  Alcotest.(check int) "Pulse reads nothing" 0 (get_count (fun _ -> true) cmds);
  Alcotest.(check bool) "Pulse marks the list stale" true
    (Observed.is_stale next.account.provider_accounts);
  let opened = { next with nav = { next.nav with overlay = Some Nav.Account } } in
  Alcotest.(check int) "opening the Account overlay reads the list" 1
    (get_count is_provider_accounts (View_fetches.fetches_for_current_view opened))

(* [personal_keepers] follows a record of a person's Keeper: one made in the
   browser or over MCP while this session is open. Only the Keepers of a
   personal session draw the list. *)
let test_personal_keepers_notice_reads_where_the_list_is_drawn () =
  let is_list = function Cmd.Get_auth_keepers -> true | _ -> false in
  let with_fresh_list (m : Model.t) =
    { m with personal_keepers = { m.personal_keepers with keepers = fresh [] } }
  in
  let personal (m : Model.t) =
    { m with
      nav = { m.nav with workspace = Nav.Keepers };
      fleet = { m.fleet with fleet_mode = Nav.Fleet_personal } }
  in
  let _, cmds =
    observe `Personal_keepers (with_fresh_list (personal (on_workspace Nav.Keepers)))
  in
  Alcotest.(check int) "the person's Keepers read the list once" 1 (get_count is_list cmds);
  let next, cmds = observe `Personal_keepers (with_fresh_list (on_workspace Nav.Pulse)) in
  Alcotest.(check int) "Pulse reads nothing" 0 (get_count (fun _ -> true) cmds);
  Alcotest.(check int) "opening the person's Keepers reads the list" 1
    (get_count is_list (View_fetches.fetches_for_current_view (personal next)))

(* The server announces [shell] after it publishes a Shell that says
   something new (RFC a-notice-names-the-read-that-changed §3.7), and no
   longer sends [runtime_resolved] for it. Every workspace draws the Shell. *)
let test_shell_notice_reads_the_shell () =
  List.iter
    (fun ws ->
      let _, cmds = observe `Shell (on_workspace ws) in
      Alcotest.(check int)
        ("the Shell is read once on " ^ workspace_name ws)
        1
        (get_count (function Cmd.Get_dashboard_shell -> true | _ -> false) cmds))
    Nav.all_workspaces

let repository_detail : Wire_infra.repository_observation =
  { repo_id = "repo-1"
  ; git_status = Wire_infra.Worktree_clean
  ; sync_currency = Compared_with_ref { target_ref = "origin/main"; ahead = 0; behind = 0 }
  }

let empty_repository_pulls : Wire_infra.repository_pulls_snapshot =
  { reader_problem = None; repositories_error = None; entries = [] }

let on_repositories_tab (m : Model.t) =
  let m = with_infra_tab Nav.Infra_repos_changes m in
  {
    m with
    infra =
      {
        m.infra with
        repositories = fresh [];
        repository_pulls = fresh empty_repository_pulls;
        repository_details =
          Infra_store.String_map.singleton "repo-1" (fresh repository_detail);
      };
  }

let detail_is_stale (m : Model.t) =
  match Infra_store.String_map.find_opt "repo-1" m.infra.repository_details with
  | Some slot -> Observed.is_stale slot
  | None -> false

let test_repository_observation_wrong_identity () =
  let m = on_repositories_tab (on_workspace Nav.Infra) in
  let changed = Wire_infra.Worktree_changed { changed_files = 1; conflicted_files = 0 } in
  let reply id = Msg.Reply_repository_detail {
      repo_id = "repo-1"; result = Ok { repository_detail with repo_id = id; git_status = changed }
    } in
  let failed, _ = receive m (reply "another") in
  let slot (model : Model.t) =
    Infra_store.repository_detail_for ~repo_id:"repo-1" model.infra in
  (match slot failed with
   | Observed.Value { data = { repo_id = "repo-1"; git_status = Worktree_clean; _ };
                      freshness = Stale; reading = Read_failed _; _ } -> ()
   | _ -> Alcotest.fail "another repository's observation replaced this one or looked current");
  let updated, _ = receive failed (reply "repo-1") in
  match slot updated with
  | Observed.Value { data = { git_status = Worktree_changed { changed_files = 1; _ }; _ };
                     freshness = Fresh; reading = Idle; _ } -> ()
  | _ -> Alcotest.fail "the matching answer must replace the stale one"

let test_repositories_notice_rereads_the_list_only () =
  let m = on_repositories_tab (on_workspace Nav.Infra) in
  let next, cmds = notice `Repositories m in
  Alcotest.(check int) "the Repos tab reads the list once" 1
    (get_count is_repositories cmds);
  Alcotest.(check int) "no pull read" 0 (get_count is_repository_pulls cmds);
  Alcotest.(check int) "no detail read before the list returns" 0
    (get_count is_repository_detail cmds);
  Alcotest.(check bool) "the list is stale" true
    (Observed.is_stale next.infra.repositories);
  Alcotest.(check bool) "the detail is stale" true (detail_is_stale next);
  Alcotest.(check bool) "the pulls stay fresh" false
    (Observed.is_stale next.infra.repository_pulls)

let test_repositories_notice_on_another_tab_waits () =
  let m = on_repositories_tab (on_workspace Nav.Infra) in
  let m = with_infra_tab Nav.Infra_sandboxes m in
  let next, cmds = notice `Repositories m in
  Alcotest.(check int) "another Infra tab reads nothing" 0
    (get_count is_repositories cmds);
  Alcotest.(check bool) "the list is stale" true
    (Observed.is_stale next.infra.repositories);
  Alcotest.(check bool) "the detail is stale" true (detail_is_stale next)

let empty_keeper_costs : Wire_keeper_costs.keeper_costs_window =
  { generated_at_unix = 0.0; window_minutes = 1440; rows = [] }

let with_fresh_keeper_costs (m : Model.t) =
  { m with runtime = { m.runtime with keeper_costs = fresh empty_keeper_costs } }

let test_keeper_costs_notice_reads_where_they_are_drawn () =
  let personal_keepers =
    let m = on_workspace Nav.Keepers in
    { m with fleet = { m.fleet with fleet_mode = Nav.Fleet_personal } }
  in
  List.iter
    (fun (label, expected, m) ->
      let next, cmds = notice `Keeper_costs (with_fresh_keeper_costs m) in
      Alcotest.(check int) (label ^ " sends the costs read") expected
        (get_count is_keeper_costs cmds);
      Alcotest.(check bool) (label ^ " marks the costs stale") true
        (Observed.is_stale next.runtime.keeper_costs))
    [
      ("Pulse", 1, on_workspace Nav.Pulse);
      ("Keepers", 1, on_workspace Nav.Keepers);
      ( "Models",
        0,
        with_runtime_tab Nav.Runtime_models (on_workspace Nav.Runtime) );
      ( "Efficiency and spend",
        1,
        with_runtime_tab Nav.Runtime_efficiency_spend (on_workspace Nav.Runtime) );
      ( "Connectors",
        0,
        with_runtime_tab Nav.Runtime_connectors (on_workspace Nav.Runtime) );
      ("Work", 0, on_workspace Nav.Work);
      ("personal Keepers", 0, personal_keepers);
    ]

let test_keeper_costs_notice_leaves_a_hidden_slot_for_the_plan () =
  let next, _ = notice `Keeper_costs (with_fresh_keeper_costs (on_workspace Nav.Work)) in
  let pulse = { next with nav = { next.nav with workspace = Nav.Pulse } } in
  Alcotest.(check bool) "the Pulse plan reads the stale costs" true
    (get_count is_keeper_costs (View_fetches.fetches_for_current_view pulse) > 0)

let keeper_metrics_snapshot keeper : Wire_keeper_metrics.keeper_metrics_snapshot =
  {
    keeper;
    sample_points = 0;
    turn_points = 0;
    heartbeat_points = 0;
    proactive_points = 0;
    tool_call_count = 0;
    scanned_rows = 0;
    skipped_rows = 0;
    top_tools = [];
    series = [];
  }

(* Two rostered Keepers with fresh metrics; alpha is selected on its Trace
   tab. The roster is read first because the selected name counts only when
   the roster holds it. *)
let on_keeper_trace ?(section = Keeper_context_store.Trace_metrics_logs) () =
  let m = on_workspace Nav.Keepers in
  let roster =
    roster_response t0
      (roster_body ~total:2 [ keeper_record "alpha" "r"; keeper_record "beta" "r" ])
  in
  let m, _ = receive m roster in
  let fleet =
    m.fleet |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace
  in
  let keeper_context =
    Keeper_context_store.set_trace_section ~keeper:"alpha" section
      m.keeper_context
  in
  let keeper_context =
    List.fold_left
      (fun kc keeper ->
        Keeper_context_store.apply_metrics ~observed_at:t0 ~keeper
          (keeper_metrics_snapshot keeper) kc)
      keeper_context [ "alpha"; "beta" ]
  in
  { m with fleet; keeper_context }

let metrics_stale keeper (m : Model.t) =
  Observed.is_stale (Keeper_context_store.get_keeper ~keeper m.keeper_context).metrics

let test_keeper_metrics_notice_rereads_the_shown_keeper () =
  let m = on_keeper_trace () in
  Alcotest.(check (option string)) "alpha is the selected Keeper" (Some "alpha")
    (Model.selected_keeper_name m);
  let next, cmds = notice ~keeper:"alpha" `Keeper_metrics m in
  Alcotest.(check int) "the shown metrics are read once" 1
    (get_count (is_keeper_metrics_of "alpha") cmds);
  Alcotest.(check bool) "alpha's metrics are stale" true (metrics_stale "alpha" next)

let test_keeper_metrics_notice_for_another_keeper_waits () =
  let next, cmds = notice ~keeper:"beta" `Keeper_metrics (on_keeper_trace ()) in
  Alcotest.(check int) "nothing is read for the unselected Keeper" 0
    (get_count is_keeper_metrics cmds);
  Alcotest.(check bool) "beta's metrics are stale" true (metrics_stale "beta" next);
  Alcotest.(check bool) "alpha's metrics stay fresh" false (metrics_stale "alpha" next)

let test_keeper_metrics_notice_for_an_unknown_keeper_adds_nothing () =
  let next, cmds = notice ~keeper:"ghost" `Keeper_metrics (on_keeper_trace ()) in
  Alcotest.(check int) "nothing is read" 0 (get_count is_keeper_metrics cmds);
  Alcotest.(check bool) "no entry is made for the name" false
    (Keeper_context_store.String_map.mem "ghost" next.keeper_context.by_keeper);
  Alcotest.(check bool) "alpha's metrics stay fresh" false (metrics_stale "alpha" next);
  Alcotest.(check bool) "beta's metrics stay fresh" false (metrics_stale "beta" next)

let test_keeper_metrics_notice_with_another_section_shown_waits () =
  let m = on_keeper_trace ~section:Keeper_context_store.Trace_tool_calls () in
  let next, cmds = notice ~keeper:"alpha" `Keeper_metrics m in
  Alcotest.(check int) "the hidden metrics are not read" 0
    (get_count is_keeper_metrics cmds);
  Alcotest.(check bool) "alpha's metrics are stale" true (metrics_stale "alpha" next)

(* The context drawer's plan reads the costs for its target Keeper, on any
   workspace. *)
let test_keeper_costs_notice_reads_under_the_context_drawer () =
  let drawer (m : Model.t) =
    {
      m with
      nav =
        {
          m.nav with
          workspace = Nav.Work;
          overlay = Some (Nav.Queue_context Nav.Drawer_context);
        };
    }
  in
  let with_target = drawer (with_fresh_keeper_costs (on_keeper_trace ())) in
  Alcotest.(check bool) "the drawer has a target Keeper" true
    (Option.is_some (Model.target_keeper with_target));
  let _, cmds = notice `Keeper_costs with_target in
  Alcotest.(check int) "the drawer reads the costs once" 1
    (get_count is_keeper_costs cmds);
  let without_target = drawer (with_fresh_keeper_costs (on_workspace Nav.Work)) in
  Alcotest.(check bool) "the drawer has no target Keeper" true
    (Option.is_none (Model.target_keeper without_target));
  let _, cmds = notice `Keeper_costs without_target in
  Alcotest.(check int) "a drawer with no target reads nothing" 0
    (get_count is_keeper_costs cmds)

let ready_runtime_metrics : Wire_runtime_metrics.runtime_metrics_snapshot =
  {
    state = Wire_runtime_metrics.Runtime_metrics_ready;
    observed_at_unix = None;
    window_minutes = 1440;
    attributed_entries = 0;
    unattributed_entries = 0;
    runtimes = [];
    hourly_buckets = [];
    fleet_cache_hit_pct = Observed.unreported;
    fleet_cost_usd = Observed.unreported;
    fleet_input_tokens = 0;
    fleet_output_tokens = 0;
    fleet_cache_read_tokens = 0;
    fleet_cache_creation_tokens = 0;
    fleet_tool_calls = 0;
  }

(* The [runtime_metrics] notice starts nothing in [apply_dataset_notice]
   because the server sends these two observations with it. Each of them has
   to turn the slot stale. *)
let test_observations_sent_with_runtime_metrics_outdate_the_slot () =
  List.iter
    (fun (name, topic) ->
      let m = on_workspace Nav.Pulse in
      let m =
        { m with runtime = { m.runtime with runtime_metrics = fresh ready_runtime_metrics } }
      in
      let next, _ = observe topic m in
      Alcotest.(check bool)
        (name ^ " turns the runtime metrics stale")
        true
        (Observed.is_stale next.runtime.runtime_metrics))
    [ ("model_metrics", `Model_metrics); ("telemetry", `Telemetry) ]

let test_notices_that_start_no_read_here () =
  List.iter
    (fun ws ->
      List.iter
        (fun dataset ->
          let _, cmds = notice dataset (on_workspace ws) in
          Alcotest.(check int)
            ("no read on " ^ workspace_name ws)
            0
            (get_count (fun _ -> true) cmds))
        [ `Runtime_metrics; `Machine_live; `Play_seats; `Play_room ])
    Nav.all_workspaces

let rocq_inspector auth_session =
  let m = on_workspace ~auth_session Nav.Work in
  { m with
    nav = { m.nav with inspector = Some (Nav.Verification_inspector "receipt") };
    work = Work_store.set_verification_dive_tab Work_store.Verif_tab_rocq m.work }
;;

let receipt : Wire_verification.verification_rocq =
  { updated_at = "2026-12-10T09:00:00Z";
    rocq = Wire_verification.Rocq.Unavailable NO_REGISTRY }
;;

let rocq_reads cmds =
  List.filter_map (function
    | Cmd.Http_get {req = Cmd.Get_verification_rocq {generation}; _} -> Some generation
    | _ -> None) cmds
;;

let recheck m =
  let m, commands = observe `Verification_rocq m in
  match rocq_reads commands with
  | [generation] -> m, generation
  | _ -> Alcotest.fail "expected one comparison of the checkout"
;;

let complete (m : Model.t) generation result =
  let reply = Msg.Reply_verification_rocq {generation; result} in
  fst (Update.step ~now:t0 m (Msg.Http_reply {epoch = m.epoch; reply}))
;;

let test_rocq_visibility () =
  let open Alcotest in
  let worker = rocq_inspector Rbac.worker_session in
  let initial, first = recheck worker in
  let hidden = {initial with nav = {initial.nav with inspector = None}} in
  let invalidated, commands = observe `Verification_rocq hidden in
  check (list int) "hidden tab defers source reads" [] (rocq_reads commands);
  let late = complete invalidated first (Ok receipt) in
  check bool "a late response cannot undo the hidden notice" true
    (Observed.is_stale late.work.verification_rocq);
  let reopened = {late with nav = worker.nav} in
  check (list int) "return to the inspector requests a new read" [first + 1]
    (rocq_reads (View_fetches.fetches_for_current_view reopened));
  let denied = rocq_inspector Rbac.player_session in
  let _, commands = observe `Verification_rocq denied in
  check (list int) "a notice cannot grant read access" [] (rocq_reads commands)
;;

let test_rocq_replacement () =
  let open Alcotest in
  let first_read, first = recheck (rocq_inspector Rbac.admin_session) in
  let replacement, second = recheck first_read in
  let early = complete replacement first (Ok receipt) in
  check bool "the queued follow-up still owns the outstanding read" true
    (Observed.is_loading early.work.verification_rocq);
  let latest = complete early second (Ok receipt) in
  let after = complete latest first (Error (Msg.Decode_error "superseded")) in
  check bool "superseded failure preserves the new result" true
    (match after.work.verification_rocq with
     | Observed.Value {data; freshness = Fresh; reading = Idle; _} -> data = receipt
     | _ -> false)
;;

let verified_receipt =
  let suite =
    Rocq_registry.of_fields ~name:"demo" ~namespace:"Demo" ~proof:"proofs/demo/Demo.v"
      ~extraction:"lib/demo/demo_laws" ~listed:2 |> Result.get_ok in
  { receipt with rocq = Wire_verification.Rocq.Verified {
      verified_at = receipt.updated_at; prover = "The Rocq Prover, version 9.3.1"; ocaml = "5.3.0";
      inputs_sha256 = String.make 64 'a'; results = [suite, 3] } }
;;

let test_rocq_repeated_reply () =
  let open Alcotest in
  let active, id = recheck (rocq_inspector Rbac.worker_session) in
  let settled = complete active id (Ok verified_receipt) in
  let hidden = {settled with nav = {settled.nav with inspector = None}} in
  let changed, _ = observe `Verification_rocq hidden in
  let repeated = complete changed id (Ok verified_receipt) in
  check bool "a settled reply cannot renew invalidated evidence" true
    (Observed.is_stale repeated.work.verification_rocq);
  let failed = complete active id (Error (Msg.Decode_error "broken")) in
  let repeated = complete failed id (Ok verified_receipt) in
  check bool "a failed read cannot later install proof counts" true
    (Observed.is_failed repeated.work.verification_rocq);
  let repeated = complete settled id (Error (Msg.Decode_error "duplicate")) in
  check bool "a settled read cannot later fail" true
    (match repeated.work.verification_rocq with
     | Observed.Value {data; freshness = Fresh; reading = Idle; _} -> data = verified_receipt
     | _ -> false);
  let refreshing, next = recheck settled in
  let failed = complete refreshing next (Error (Msg.Decode_error "unreadable")) in
  let replayed = complete failed next (Ok receipt) in
  check bool "a failed refresh retains the stale comparison and the error" true
    (match replayed.work.verification_rocq with
     | Observed.Value {data; freshness = Stale; reading = Read_failed _; _} ->
         data = verified_receipt
     | _ -> false)
;;

let test_rocq_unrequested_reply () =
  let open Alcotest in
  let idle = rocq_inspector Rbac.worker_session in
  let answered = complete idle idle.work.verification_rocq_generation (Ok verified_receipt) in
  check bool "no reply before the first read" true
    (match answered.work.verification_rocq with Observed.Unreported -> true | _ -> false)
;;

let test_catalog_keeper_race () =
  let t n = Clock.Mono.after_ms t0 n in
  let data ?surface total_calls : Wire_tool_catalog.tools_dashboard_snapshot =
    { total_calls; distinct_tools_called = 0; registered_count = 0
    ; entries = []
    ; effective_keeper_surface = Option.map (fun keeper_name ->
        Wire_tool_catalog.Keeper_surface_unavailable { keeper_name; reason = "paused"; detail = "" })
        surface }
  in
  let start = on_workspace Nav.Runtime in
  let start, _ = receive start (roster_response t0
      (roster_body ~total:2 [keeper_record "beta" "b"; keeper_record "alpha" "a"])) in
  let runtime = start.runtime |> Runtime_state.set_tab Nav.Runtime_tools_usage
                |> Runtime_state.set_tools_subview Runtime_state.Tools_keeper_skills in
  let dashboard (m : Model.t) = m.runtime.tools_dashboard in
  let reply ?keeper n result (m : Model.t) =
    let reply = Msg.Reply_tools_dashboard { keeper; started_at = t n; result } in
    fst (Update.step ~now:(Clock.Mono.max m.freshness.last_mono (t n)) m
      (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let get keeper m =
    View_fetches.fetches_for_current_view m
    |> get_count (function Cmd.Get_tools_catalog {keeper = Some name} -> String.equal keeper name
                          | _ -> false)
  in
  let surface keeper m = Tool_dashboard.surface ~keeper (dashboard m) |> Observed.to_option in
  let has keeper m = Option.is_some (surface keeper m) in
  let common m = Tool_dashboard.catalog (dashboard m) in
  let check_catalog label m =
    Alcotest.(check (option int)) label (Some 4) (Option.map
      (fun (c : Wire_tool_catalog.tools_dashboard_snapshot) -> c.total_calls)
      (Observed.to_option (common m)));
    Alcotest.(check bool) "still current" false (Observed.is_stale (common m))
  in
  let boot = on_workspace Nav.Runtime in
  let first = reply 0 (Ok (data 4)) {boot with runtime} in
  let waiting, requests = receive first (roster_response (t 1)
      (roster_body ~total:1 [keeper_record "alpha" "a"])) in
  Alcotest.(check int) "a later roster starts the first Keeper read" 1
    (get_count (function Cmd.Get_tools_catalog {keeper = Some "alpha"} -> true | _ -> false)
       requests);
  let alpha_get = function Cmd.Get_tools_catalog {keeper = Some "alpha"} -> true | _ -> false in
  let reappeared prior =
    let hidden, _ = receive prior (roster_response (t 3) (roster_body ~total:0 [])) in
    let late = reply ~keeper:"alpha" 2 (Ok (data ~surface:"alpha" 4)) hidden in
    let _, cmds = receive late (roster_response (t 4)
        (roster_body ~total:1 [keeper_record "alpha" "new"])) in
    get_count alpha_get cmds
  in
  let recent, _ = receive {start with runtime} (row_response (t 2)
      (roster_body ~name:"alpha" ~total:1 [keeper_record "alpha" "new"])) in
  let beta_only n = roster_response (t n) (roster_body ~total:1 [keeper_record "beta" "b"]) in
  let stale, _ = receive recent (beta_only 1) in
  Alcotest.(check bool) "a newer named row is absent from the full roster" true
    (Fleet_roster.roster_refresh_required stale.fleet);
  let _, after = receive stale (beta_only 3) in
  Alcotest.(check int) "recover the Keeper read after the required roster read" 1
    (get_count (function Cmd.Get_tools_catalog {keeper = Some "beta"} -> true | _ -> false) after);
  let m = reply 3 (Ok (data 4)) { start with runtime } in
  Alcotest.(check int) "the common catalog cannot answer for alpha" 1 (get "alpha" m);
  let away = {waiting with nav = {waiting.nav with workspace = Nav.Pulse}} in
  let removed, _ = receive away (roster_response (t 3) (roster_body ~total:0 [])) in
  let back, _ = receive removed (roster_response (t 4)
      (roster_body ~total:1 [keeper_record "alpha" "new"])) in
  let old = reply ~keeper:"alpha" 2 (Ok (data ~surface:"alpha" 4)) back in
  let entered = {old with nav = waiting.nav} in
  let malformed = reply ~keeper:"alpha" 2 (Error (Msg.Decode_error "broken publication")) waiting in
  let retries = get_count alpha_get (snd (observe `Tools malformed)) in
  Alcotest.(check (pair int int)) "return from a hidden view and recover a broken read" (1,1)
    (get "alpha" entered, retries);
  let loading, _ = observe `Tools {start with runtime} in
  let both = reply ~keeper:"alpha" 2 (Ok (data ~surface:"alpha" 3))
      (reply 3 (Ok (data 4)) loading) in
  check_catalog "late alpha cannot roll back the catalog" both;
  Alcotest.(check bool) "alpha's own read still fills its slot" true (has "alpha" both);
  Alcotest.(check int) "both parts are current" 0 (get "alpha" both);
  let err status = Error (Msg.Http_error { status; body = ""; api_error = None }) in
  List.iter (fun result ->
    let late = reply ~keeper:"alpha" 1 result both in
    check_catalog "an older failure is ignored" late;
    Alcotest.(check bool) "an older error cannot clear alpha" true (has "alpha" late))
    [err 503; err 403];
  let selected = Model.step_tools_surface_keeper ~delta:1 both in
  Alcotest.(check bool) "no cross-Keeper answer" false (has "beta" selected);
  Alcotest.(check int) "changing selection requests the new Keeper" 1 (get "beta" selected);
  let selected, _ = observe `Tools selected in
  let wrong = reply ~keeper:"beta" 4 (Ok (data ~surface:"alpha" 4)) selected in
  Alcotest.(check int) "a mismatched Keeper still needs a read" 1 (get "beta" wrong);
  let live = reply ~keeper:"beta" 5 (Ok (data ~surface:"beta" 5)) wrong in
  Alcotest.(check bool) "the selected Keeper's answer fills its slot" true (has "beta" live);
  let fresh = reply 6 (Ok (data 4)) live in
  check_catalog "global response is independent" fresh;
  Alcotest.(check bool) "global success keeps beta" true (has "beta" fresh);
  let denied = reply ~keeper:"beta" 7 (err 403) fresh in
  Alcotest.(check bool) "scoped denial discards beta" false (has "beta" denied);
  let reentry = get "beta" denied in
  let notice = snd (observe `Tool_metrics denied) in
  let gets which =
    get_count (function Cmd.Get_tools_catalog {keeper} -> keeper = which | _ -> false) notice
  in
  let reserved, _ = observe `Tool_metrics fresh in
  let login = reply 0 (err 401) reserved in
  let logged_out = match login.auth_session with Rbac.Signed_out _ -> true | _ -> false in
  Alcotest.(check int) "returned Keeper no longer has a pending read" 1 (reappeared waiting);
  Alcotest.(check int) "returned Keeper needs a fresh surface" 1 (reappeared both);
  Alcotest.(check int) "ordinary reentry respects the scoped refusal" 0 reentry;
  Alcotest.(check int) "metrics do not grant access" 0 (gets (Some "beta"));
  Alcotest.(check int) "metrics still invalidate shared data" 1 (gets None);
  Alcotest.(check bool) "older 401 still signs out the same session" true logged_out;
  check_catalog "a Keeper denial has no newer common data" denied;
  Alcotest.(check bool) "a session gate discards both answers" true
    (not (has "beta" login) && Option.is_none (Observed.to_option (common login)));
  let denied = reply 7 (err 403) fresh in
  Alcotest.(check bool) "global denial discards both" true
    (not (has "beta" denied) && Option.is_none (Observed.to_option (common denied)))

let test_tool_metric_reads_follow_the_visible_scope () =
  let runtime = on_workspace Nav.Runtime in
  let tab active_tab =
    { runtime with runtime = Runtime_state.set_tab active_tab runtime.runtime }
  in
  let tool_reads cmds =
    cmds |> List.filter_map (function
      | Cmd.Http_get { req = Cmd.Get_tool_series query; _ } ->
          Some (Tool_usage.hours query.window, query.tool)
      | _ -> None)
  in
  let check label expect cmds =
    Alcotest.(check (list (pair int (option string)))) label expect (tool_reads cmds)
  in
  let both label expected m =
    check (label ^ " on entry") expected (View_fetches.fetches_for_current_view m);
    check (label ^ " after notice") expected (snd (observe `Tool_metrics m))
  in
  let day = [24, None] in
  both "Pulse" day (on_workspace Nav.Pulse);
  both "efficiency" day (tab Nav.Runtime_efficiency_spend);
  let calls = tab Nav.Runtime_tools_usage in
  both "daily tool usage" day calls;
  let week = { calls with runtime = Runtime_tools_store.cycle_tools_window calls.runtime } in
  both "weekly tool usage" [168, None] week;
  let inspected = { week with nav = { week.nav with inspector = Some (Nav.Tool_inspector "bash") } } in
  both "tool detail" [168, Some "bash"] inspected;
  both "tool detail in another workspace" [168, Some "bash"]
    { inspected with nav = { inspected.nav with workspace = Nav.Work } };
  let catalog = { week with runtime =
      Runtime_state.set_tools_subview Runtime_state.Tools_catalog_tree week.runtime } in
  both "catalog only" [] catalog;
  let catalog_get = function Cmd.Get_tools_catalog _ -> true | _ -> false in
  Alcotest.(check int) "catalog uses the dashboard" 1
    (get_count catalog_get (snd (observe `Tool_metrics catalog)));
  Alcotest.(check int) "usage needs no dashboard" 0
    (get_count catalog_get (snd (observe `Tool_metrics week)));
  List.iter (fun k ->
    Alcotest.(check int) "a hidden tool screen reads nothing" 0
      (get_count (fun _ -> true) (snd (observe `Tool_metrics (tab k)))))
    [Nav.Runtime_models; Nav.Runtime_job_runs; Nav.Runtime_connectors; Nav.Runtime_addons_browser];
  let stream = { calls with freshness =
      { calls.freshness with view_stream = Some (Health.Live {last_event_ns = t0; revision = 1}) } } in
  check "the live stream supplies the daily answer" [] (snd (observe `Tool_metrics stream));
  let sent, _ = observe `Tool_metrics (tab Nav.Runtime_efficiency_spend) in
  check "join the pending daily read" [] (View_fetches.fetches_for_current_view sent);
  check "manual refresh still asks" day (View_fetches.fetches_for_current_view ~force:true sent)

(* The Gate notice is split by the read that follows it (RFC
   a-notice-names-the-read-that-changed §3.4). A connector change reads the
   connectors on the Runtime screen, a queue or policy change reads the Gate,
   a tool events change reads the Gate's event list where it is shown, an
   Add-on question reads the questions, and a Keeper's own approval notices
   read nothing: the TUI follows those through the Keeper's events. *)
let test_gate_notices_read_by_name () =
  let paths cmds =
    cmds
    |> List.filter_map (function
         | Cmd.Http_get { req; _ } -> Some (Cmd.get_request_path req)
         | _ -> None)
  in
  let runtime = on_workspace Nav.Runtime in
  let after topic m = observe topic m |> snd |> paths in
  Alcotest.(check (list string)) "a connector notice reads the connectors"
    [ Cmd.get_request_path (Cmd.Get_connectors 0) ] (after `Gate_connector runtime);
  Alcotest.(check (list string)) "a presence notice reads the MCP clients"
    [ Cmd.get_request_path Cmd.Get_mcp_clients ]
    (after `Ide_presence
       { runtime with
         runtime = { runtime.runtime with active_tab = Nav.Runtime_connectors } });
  Alcotest.(check (list string)) "a policy notice reads the Gate"
    [ Cmd.get_request_path Cmd.Get_gate_pending ] (after `Gate_policy runtime);
  Alcotest.(check (list string)) "a queue notice reads the Gate"
    [ Cmd.get_request_path Cmd.Get_gate_pending ] (after `Gate_queue runtime);
  List.iter
    (fun topic ->
      Alcotest.(check (list string)) "a Keeper's approval notice reads nothing" []
        (after topic runtime))
    [ `Tool_approval_waits; `Tool_approval_mode; `Keeper_asks; `Keeper_queue ];
  (* Connectors never read are read when the screen opens anyway. The notice
     has to mark the ones already held. *)
  let pulse = on_workspace Nav.Pulse in
  let pulse =
    { pulse with
      runtime = Runtime_connectors_store.apply_connectors ~observed_at:t0 [] pulse.runtime }
  in
  let hidden, cmds = observe `Gate_connector pulse in
  Alcotest.(check (list string)) "a hidden Runtime screen reads nothing" [] (paths cmds);
  Alcotest.(check bool) "the hidden connectors read again when shown" true
    (Observed.is_stale hidden.runtime.connectors);
  (* Every Keeper tool call sends the tool events notice. *)
  Alcotest.(check (list string)) "a tool events notice off the Gate's event list reads nothing" []
    (after `Gate_tool_events runtime);
  let gate_events =
    { runtime with
      runtime =
        { runtime.runtime with
          active_tab = Nav.Runtime_tools_usage;
          tools_subview = Runtime_state.Tools_quality_gate } }
  in
  let reads_gate_events, reads_gate =
    let flat = observe `Gate_tool_events gate_events |> snd in
    ( List.exists (function Cmd.Http_get { req = Cmd.Get_gate_tool_events _; _ } -> true | _ -> false) flat,
      List.exists (function Cmd.Http_get { req = Cmd.Get_gate_pending; _ } -> true | _ -> false) flat )
  in
  Alcotest.(check bool) "the Gate's event list reads its events again" true reads_gate_events;
  Alcotest.(check bool) "and the Gate queue is not read" false reads_gate;
  List.iter
    (fun ws ->
      Alcotest.(check (list string)) "an Add-on question notice reads the questions"
        [ Cmd.get_request_path (Cmd.Get_lane_addon_asks { include_resolved = false }) ]
        (after `Installation_asks (on_workspace ws)))
    Nav.all_workspaces

(* RFC a-notice-names-the-read-that-changed §4.5: a notice whose topic this
   build does not know still says that something changed. The screen reads
   what it shows again, even a slot that was fresh, and the ledger names each
   such topic once. *)
let test_unknown_topic_rereads_the_screen_and_records_the_name_once () =
  let full_path = Cmd.get_request_path Cmd.Get_keepers_roster in
  let settled, _ =
    receive (on_workspace Nav.Pulse)
      (roster_response t0 (roster_body ~total:1 [ keeper_record "alpha" "old" ]))
  in
  Alcotest.(check (list string)) "the settled roster plans no read" []
    (roster_requests (View_fetches.fetches_for_current_view settled));
  let named topic (m : Model.t) =
    let detail = Printf.sprintf "dashboard_observation topic %S" topic in
    List.length
      (List.filter
         (fun (incident : Health.incident) ->
           incident.source = Health.Source_stream
           && String.equal incident.detail detail)
         m.incidents.entries)
  in
  let unknown topic = Wire_observer.Observation_topic_unknown topic in
  let once, first = deliver_notice (unknown "no_such_topic") settled in
  Alcotest.(check (list string)) "the notice reads the shown roster again"
    [ full_path ] (roster_requests first);
  Alcotest.(check bool) "the rows stay shown, not stale, while the read is out"
    false (Observed.is_stale once.fleet.keepers);
  Alcotest.(check (option string)) "the rows keep their values while the read is out"
    (Some "old") (runtime_of "alpha" once);
  Alcotest.(check int) "the ledger names the topic" 1 (named "no_such_topic" once);
  let answered, _ =
    receive once
      (roster_response (Clock.Mono.of_ns 11_000_000_000L)
         (roster_body ~total:1 [ keeper_record "alpha" "new" ]))
  in
  Alcotest.(check (option string)) "the read's answer replaces the rows"
    (Some "new") (runtime_of "alpha" answered);
  let twice, again = deliver_notice (unknown "no_such_topic") once in
  Alcotest.(check (list string)) "the same name reads again" [ full_path ]
    (roster_requests again);
  Alcotest.(check int) "the same name adds no entry" 1
    (named "no_such_topic" twice);
  let other, _ = deliver_notice (unknown "another_topic") twice in
  Alcotest.(check int) "another name gets its own entry" 1
    (named "another_topic" other);
  Alcotest.(check int) "the first entry stays" 1 (named "no_such_topic" other)

(* The rail's attention count is drawn on every screen. An unknown name reads
   its four lists wherever the person is, each once. *)
let test_unknown_topic_reads_the_rail_on_every_screen () =
  let rail =
    List.map Cmd.get_request_path
      [ Cmd.Get_asks { keeper = None; include_resolved = false };
        Cmd.Get_tool_approvals; Cmd.Get_gate_pending; Cmd.Get_planning ]
  in
  List.iter
    (fun (label, ws) ->
      let _, cmds =
        deliver_notice (Wire_observer.Observation_topic_unknown "no_such_topic")
          (on_workspace ws)
      in
      let paths =
        cmds
        |> List.filter_map (function
             | Cmd.Http_get { req; _ } -> Some (Cmd.get_request_path req)
             | _ -> None)
      in
      List.iter
        (fun path ->
          Alcotest.(check int)
            (Printf.sprintf "%s reads %s once" label path)
            1
            (List.length (List.filter (String.equal path) paths)))
        rail)
    [ ("Keepers", Nav.Keepers); ("Pulse", Nav.Pulse) ]

let tell_fleet (m : Model.t) =
  let reading : Wire_fleet_stream.fleet_stream_reading =
    {
      status = "ok";
      operator_action_required = false;
      bootable_count = 1;
      running_count = 1;
      executable_count = 1;
      failing_count = 0;
      recovering_count = 0;
      paused_count = 0;
      proactive_interval_sec = None;
    }
  in
  let told =
    Wire_fleet_stream.Fleet_snapshot
      { schema = 1; revision = 1; measured_at_unix = 0.; reading; degraded = None }
  in
  fst
    (Update.step ~now:t0 m
       (Msg.Sse_event { epoch = m.epoch; event = Msg.Sse_fleet told }))

(* The UI bus lets its oldest notices go while the screen is away, such as
   behind an editor, and says only how many. Nobody knows what they announced:
   an approval may wait among them. *)
let test_dropped_notices_reread_every_screen () =
  let settled, _ =
    receive (on_workspace Nav.Knowledge) (Msg.Reply_tool_approvals (Ok []))
  in
  let settled, _ =
    receive settled
      (roster_response t0 (roster_body ~total:1 [ keeper_record "alpha" "old" ]))
  in
  let settled =
    { settled with
      runtime =
        Runtime_connectors_store.apply_connectors ~observed_at:t0 [] settled.runtime }
    |> tell_fleet
  in
  let after, cmds = Update.step ~now:t0 settled (Msg.Stream_gap 3) in
  List.iter
    (fun (what, req) ->
      Alcotest.(check bool) (what ^ " every screen draws are read again") true
        (Cmd.reads req cmds))
    [
      ("the approvals", Cmd.Get_tool_approvals);
      ("the Keepers", Cmd.Get_keepers_roster);
      ("the disks", Cmd.Get_sandboxes);
    ];
  Alcotest.(check bool) "a screen that is not shown reads nothing yet" false
    (Cmd.reads (Cmd.Get_connectors 0) cmds);
  Alcotest.(check bool) "and reads again when it opens" true
    (Observed.is_stale after.runtime.connectors);
  Alcotest.(check bool) "the fleet's reading, which no read asks for, still stands"
    false
    (Observed.is_stale after.fleet.fleet_reading)

let report_entry revision : Wire_artifacts.artifact_entry =
  { id = "report"; revision; title = "Report"; summary = ""; author = "alpha";
    created_at_unix = 0.; body = { sha256 = "sha"; bytes = 0; mime = "text/plain" } }

(* The list names a third revision, which was not there when the reader opened
   this one. The server may have a fourth by now. *)
let on_report_revision revision =
  let row revision : Wire_artifacts.artifact_revision_summary =
    { revision; title = "Report"; summary = ""; format = `Markdown; author = "alpha";
      created_at_unix = None; sha256 = "sha"; bytes = 0; mime_type = "text/plain";
      preview = None; task_id = None; goal_id = None }
  in
  let detail : Wire_artifacts.published_artifact_detail =
    { artifact = report_entry revision; content = ""; revisions = [ row 1; row 2 ];
      sharing = None }
  in
  let m = on_workspace Nav.Knowledge in
  let knowledge =
    Knowledge_store.set_tab Nav.Knowledge_artifacts m.knowledge
    |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ report_entry 3 ]
    |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 detail
  in
  { m with knowledge }

(* Nobody asked for this reading, so it keeps to what the reader has open. *)
let test_dropped_notices_read_what_is_open () =
  let reads req m = Cmd.reads req (snd (Update.step ~now:t0 m (Msg.Stream_gap 1))) in
  let detail revision = Cmd.Get_artifact_detail { id = "report"; revision } in
  Alcotest.(check bool) "an earlier revision the reader went back to" true
    (reads (detail (Some 1)) (on_report_revision 1));
  Alcotest.(check bool) "the newest one, whatever the list says" true
    (reads (detail None) (on_report_revision 2));
  let scope = Wire_infra.Ws_project and path = "lib/a.ml" in
  let file : Wire_infra.workspace_file_content =
    { path; content = "let a = 1"; revision = "1" }
  in
  let m = on_workspace Nav.Infra in
  let infra =
    Infra_store.set_tab Nav.Infra_code m.infra
    |> Infra_store.set_code_active_file (Some path)
    |> Infra_store.apply_workspace_file ~observed_at:t0 ~scope ~path file
  in
  Alcotest.(check bool) "the file in the Code tab" true
    (reads (Cmd.Get_workspace_file { scope; path }) { m with infra })

let test_a_pending_revision_belongs_to_its_publication () =
  let pending, _ =
    Update_action_steps.step_artifact_revision ~now:t0 ~delta:(-1) (on_report_revision 2)
  in
  let gap, refresh = Update.step ~now:t0 pending (Msg.Stream_gap 1) in
  let earlier = Cmd.Get_artifact_detail { id = "report"; revision = Some 1 } in
  Alcotest.(check bool) "an earlier revision still on its way" true (Cmd.reads earlier refresh);
  let reread items =
    let generation = gap.knowledge.artifact_list_generation in
    receive gap (Msg.Reply_artifacts { generation; result = Ok items })
  in
  let other = { (report_entry 3) with id = "other"; title = "Other" } in
  let shown (m : Model.t) =
    Knowledge_documents_store.shown_artifact m.knowledge
    |> Option.map (fun (a : Wire_artifacts.artifact_entry) -> a.id, a.revision)
  in
  let reordered, _ = reread [ other; report_entry 3 ] in
  Alcotest.(check (option (pair string int))) "the open report follows its new list position"
    (Some ("report", 2)) (shown reordered);
  let _, again = Update.step ~now:t0 reordered (Msg.Stream_gap 1) in
  Alcotest.(check bool) "the same report still asks for its pending revision" true
    (Cmd.reads earlier again);
  let switched, reads = reread [ other ] in
  Alcotest.(check bool) "a different publication asks for its newest revision" true
    (Cmd.reads (Cmd.Get_artifact_detail { id = other.id; revision = None }) reads);
  let delayed, _ =
    receive switched
      (Msg.Reply_artifact_detail { id = "report"; requested_at = t0; result = Error (Msg.Decode_error "late") })
  in
  (match Knowledge_documents_store.selected_artifact_detail delayed.knowledge with
   | Observed.Loading _ | Observed.Unreported -> ()
   | Observed.Value _ | Observed.Absent | Observed.Failed _ ->
       Alcotest.fail "the report's body and late failure belong to the old selection");
  let detail : Wire_artifacts.published_artifact_detail =
    { artifact = { other with revision = 4 }; content = "New body"; revisions = []; sharing = None }
  in
  let loaded, _ =
    receive delayed (Msg.Reply_artifact_detail { id = other.id; requested_at = t0; result = Ok detail })
  in
  Alcotest.(check (option (pair string int))) "the open revision supersedes the list entry"
    (Some ("other", 4)) (shown loaded);
  match Knowledge_documents_store.selected_artifact_detail loaded.knowledge with
  | Observed.Value { data; _ } -> Alcotest.(check string) "the new body" detail.content data.content
  | Observed.Loading _ | Observed.Unreported | Observed.Absent | Observed.Failed _ ->
      Alcotest.fail "the old revision request blocked the new selection's answer"

(* A reader stepped back to an earlier page of a turn's record. The newer page
   they left can be old when they return to it. *)
let test_a_page_left_behind_is_read_again () =
  let keeper = "alpha" in
  let flow : Wire_turn_records.turn_flow =
    { keeper; trace_id = "trace"; turn_id = 1;
      intake = Wire_turn_records.Intake_not_recorded "";
      outcomes = Wire_turn_records.Outcomes_unavailable "";
      older_cursor = None; events = [] }
  in
  let left = Observed.settle (Observed.answer ~observed_at:t0 ("turn", flow)) Observed.unreported in
  let state =
    { Keeper_context_store.empty_keeper_state with newer_flow_pages = [ (None, left) ] }
  in
  let returned =
    { Keeper_context_store.empty with
      by_keeper = Keeper_context_store.String_map.singleton keeper state }
    |> Keeper_context_store.mark_keeper_context_stale ~keeper
    |> Keeper_context_store.move_flow_page ~keeper ~older:false
    |> Keeper_context_store.get_keeper ~keeper
  in
  Alcotest.(check bool) "the page is there" true (Observed.is_value returned.turn_flow);
  Alcotest.(check bool) "and is read again" true (Observed.is_stale returned.turn_flow)

(* The server tells the fleet's reading once per connection, and then only when
   it changes. While that connection holds nothing would come to settle a stale
   reading, and once it closes the reading may be old. *)
let test_the_fleet_reading_is_as_old_as_its_stream () =
  let is_stale (m : Model.t) = Observed.is_stale m.fleet.fleet_reading in
  let stream_is freshness (m : Model.t) =
    fst
      (Update.step ~now:t0 m
         (Msg.Sse_freshness
            { epoch = m.epoch; stream = Subscriptions.Stream_fleet; freshness }))
  in
  let live = Health.Live { last_event_ns = t0; revision = 1 } in
  let told = on_workspace Nav.Pulse |> stream_is live |> tell_fleet in
  let refreshed, _ = Update.execute_action ~now:t0 told Keymap.Refresh in
  Alcotest.(check bool) "reading the screen again leaves it" false (is_stale refreshed);
  let quiet = Health.Stale { last_live_ns = t0; age_sec = 60. } in
  Alcotest.(check bool) "a quiet stream leaves it" false
    (is_stale (told |> stream_is quiet |> stream_is live));
  let lost =
    Health.Reconnecting { last_live_ns = Some t0; attempt = 1; reason = Health.Stream_eof }
  in
  let reopened = told |> stream_is lost |> stream_is live in
  Alcotest.(check bool) "a stream that was lost makes it old" true (is_stale reopened);
  Alcotest.(check bool) "and the next one settles it" false
    (is_stale (tell_fleet reopened));
  let restarted, _ = Update.step ~now:t0 told (Msg.Server_start_result (Ok ())) in
  Alcotest.(check bool) "a new handshake makes it old" true (is_stale restarted)

(* The Board. A private post, a vote on a comment and a reaction come without
   the post's id, so a Board notice reads the list again and the list's answer
   reads the open post again, whichever post the notice was about. *)
let board_changed = Wire_observer.Board_changed { post_id = None }

let open_post : Wire_board.board_post =
  {
    id = "p-1";
    title = "Release";
    body = "What is left to do";
    author = "alpha";
    hearth = None;
    post_kind = Some Wire_board.Human_post;
    visibility = Some Wire_board.Vis_public;
    created_at_unix = 100.0;
    updated_at_unix = None;
    score = 0;
    comment_count = 1;
    author_karma = Observed.unreported;
    line = None;
    extras = None;
    pinned = false;
    typed_media = [];
    attachments = [];
  }

let comment id : Wire_board.board_comment =
  {
    id;
    parent_id = None;
    author = "beta";
    author_karma = Observed.unreported;
    body = "comment " ^ id;
    audience_label = None;
    created_at_unix = 110.0;
    score = 0;
    attachments = [];
  }

let list_answers_with posts (m : Model.t) =
  receive m
    (Msg.Reply_board_feed
       {
         filter = Knowledge_board_store.board_filter m.knowledge;
         result =
           Ok { Wire_board.posts; has_more = false; unreadable_sources = [] };
       })

let list_answers m = list_answers_with [ open_post ] m

let post_answers comments (m : Model.t) =
  receive m
    (Msg.Reply_board_thread
       {
         post_id = open_post.id;
         result = Ok (open_post, List.map comment comments);
       })

(* The Board after its first reads, with the post open. *)
let reading_a_post comments =
  on_workspace Nav.Knowledge
  |> list_answers |> fst |> post_answers comments |> fst

let post_reads cmds =
  get_count
    (function
      | Cmd.Get_board_thread { post_id } -> String.equal post_id open_post.id
      | _ -> false)
    cmds

let comments_shown (m : Model.t) =
  match Observed.to_option m.knowledge.active_thread with
  | Some (_, comments) ->
      List.map (fun (c : Wire_board.board_comment) -> c.id) comments
  | None -> []

let press text (m : Model.t) =
  Update.step ~now:t0 m
    (Msg.Key_event
       {
         key = Keymap.Input.Char text;
         mods = { ctrl = false; alt = false; shift = false };
       })

let test_a_board_notice_brings_the_new_comment () =
  let noticed, _ = deliver_notice board_changed (reading_a_post [ "c-1" ]) in
  let listed, cmds = list_answers noticed in
  Alcotest.(check int) "the list's answer reads the open post" 1
    (post_reads cmds);
  Alcotest.(check (list string)) "which stays on the screen meanwhile"
    [ "c-1" ] (comments_shown listed);
  let answered, _ = post_answers [ "c-1"; "c-2" ] listed in
  Alcotest.(check (list string)) "the new comment is shown" [ "c-1"; "c-2" ]
    (comments_shown answered);
  Alcotest.(check int) "and nothing is left to read" 0
    (post_reads (snd (list_answers answered)))

(* The answer on its way may be older than the notice. *)
let test_a_board_notice_while_the_post_is_read () =
  let older m = fst (post_answers [ "c-1" ] m) in
  let newer m = fst (post_answers [ "c-1"; "c-2" ] m) in
  let nothing_left m =
    Alcotest.(check int) "and then no more" 0
      (post_reads (snd (list_answers m)))
  in
  let reading, _ = list_answers (on_workspace Nav.Knowledge) in
  let noticed, _ = deliver_notice board_changed reading in
  let listed, cmds = list_answers (older noticed) in
  Alcotest.(check int) "the post is read once more" 1 (post_reads cmds);
  nothing_left (newer listed);
  let listed, cmds = list_answers noticed in
  Alcotest.(check int) "so it is when the list answers first" 1
    (post_reads cmds);
  nothing_left (newer (older listed))

(* Pulse has read the list already, so the key itself asks for the post. *)
let test_a_board_notice_while_the_board_opens () =
  let on_pulse, _ = list_answers (on_workspace Nav.Pulse) in
  let opened, _ = press "3" on_pulse in
  let noticed, _ = deliver_notice board_changed opened in
  let older, _ = post_answers [ "c-1" ] noticed in
  Alcotest.(check int) "the post is read once more" 1
    (post_reads (snd (list_answers older)))

(* The tabs of Knowledge share one list position, so on another tab it can
   point at another post. *)
let test_an_answer_on_another_tab_reaches_the_post () =
  let reading, _ =
    list_answers_with
      [ open_post; { open_post with id = "p-2" } ]
      (on_workspace Nav.Knowledge)
  in
  let on_wiki =
    { reading with
      knowledge =
        { (Knowledge_store.set_tab Nav.Knowledge_wiki reading.knowledge) with
          selected_index = 1 } }
  in
  let answered, _ = post_answers [ "c-1" ] on_wiki in
  Alcotest.(check (list string)) "the comments are there on the way back"
    [ "c-1" ] (comments_shown answered);
  let failed, _ =
    receive on_wiki
      (Msg.Reply_board_thread
         {
           post_id = open_post.id;
           result =
             Error
               (Msg.Http_error { status = 503; body = "busy"; api_error = None });
         })
  in
  let back =
    { failed with
      knowledge = Knowledge_store.set_tab Nav.Knowledge_board failed.knowledge }
  in
  Alcotest.(check int) "and a read that failed there is sent again" 1
    (post_reads (View_fetches.fetches_for_current_view back))

(* Each refused read leaves an entry in the list of problems. *)
let test_a_post_refused_for_good_is_not_read_again () =
  let listed, _ = list_answers (on_workspace Nav.Knowledge) in
  let refused, _ =
    receive listed
      (Msg.Reply_board_thread
         {
           post_id = open_post.id;
           result = Error (Msg.Decode_error "board post p-1 not found");
         })
  in
  let noticed, _ = deliver_notice board_changed refused in
  Alcotest.(check int) "a later notice does not ask for it" 0
    (post_reads (snd (list_answers noticed)))

let test_a_board_notice_on_another_screen_waits_for_the_board () =
  let m = reading_a_post [ "c-1" ] in
  let elsewhere = { m with nav = { m.nav with workspace = Nav.Pulse } } in
  let noticed, _ = deliver_notice board_changed elsewhere in
  let listed, cmds = list_answers noticed in
  Alcotest.(check int) "the post is not read while it is hidden" 0
    (post_reads cmds);
  let _, cmds =
    Update.execute_action ~now:t0 listed (Keymap.Switch_workspace Nav.Knowledge)
  in
  Alcotest.(check int) "the Board reads it when it is shown" 1
    (post_reads cmds)

let test_an_answer_behind_an_inspector_reaches_the_post () =
  let reading, _ = list_answers (on_workspace Nav.Knowledge) in
  let covered =
    { reading with
      nav = { reading.nav with inspector = Some (Nav.Tool_inspector "bash") } }
  in
  let answered, _ = post_answers [ "c-1" ] covered in
  Alcotest.(check (list string)) "the comments are there when it closes"
    [ "c-1" ] (comments_shown answered)

let test_a_reread_leaves_the_reader_in_place () =
  let read_again m =
    let noticed, _ = deliver_notice board_changed m in
    let listed, _ = list_answers noticed in
    fst (post_answers [ "c-1"; "c-2" ] listed)
  in
  let m = reading_a_post [ "c-1"; "c-2" ] in
  let on_post = { m with nav = { m.nav with pane_index = 1 } } in
  let opened (m : Model.t) = m.knowledge.thread_selected_comment in
  let first, _ = press ">" (read_again on_post) in
  Alcotest.(check (option string)) "[>] on the post opens its first comment"
    (Some "c-1") (opened first);
  let second, _ = press ">" (read_again first) in
  Alcotest.(check (option string)) "[>] on a comment opens the next one"
    (Some "c-2") (opened second);
  let armed, _ = press "+" on_post in
  let _, cmds = press "+" (read_again armed) in
  Alcotest.(check bool) "the second [+] sends the vote" true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_board_vote { post_id; direction = `Up }; _ } ->
             String.equal post_id open_post.id
         | _ -> false)
       cmds)

let () =
  Alcotest.run "notice_reads"
    [
      ( "layer 1: Pulse and runtimeResolved",
        [
          Alcotest.test_case
            "provider notices refresh balances and standing" `Quick
            test_provider_notices_read_runtime_resolved;
          Alcotest.test_case
            "usage notices re-read the accounts for admins only" `Quick
            test_usage_notices_read_accounts_for_admins_only;
          Alcotest.test_case
            "the runtime document observation leaves the accounts alone" `Quick
            test_runtime_document_observation_leaves_the_accounts_alone;
          Alcotest.test_case "losing admin drops the account usage" `Quick
            test_losing_admin_drops_the_account_usage;
          Alcotest.test_case "Pulse refreshes runtimeResolved"
            `Quick test_the_pulse_plan_reads_runtime_resolved;
          Alcotest.test_case "Keepers reads runtimeResolved when it has none"
            `Quick test_keepers_reads_runtime_resolved_when_it_has_none;
        ] );
      ( "Keeper row notifications",
        [ Alcotest.test_case "read scope follows the notice and bootstrap" `Quick test_keeper_notice_reads_one_row;
          Alcotest.test_case "crossed answers keep newer readable and unreadable rows" `Quick
            test_older_roster_and_newer_named_answers;
          Alcotest.test_case "only applied row receipts settle a frame" `Quick
            test_applied_keeper_row_receipts;
          Alcotest.test_case "rows stay with the workspace that supplied the roster" `Quick test_roster_owner_changes;
          Alcotest.test_case "active turns follow the Observer ownership boundary" `Quick test_turns_stay_with_roster_owner;
          Alcotest.test_case "turns start before the first Observer or roster reply" `Quick
            test_turns_arrive_before_the_first_observer;
          Alcotest.test_case "row extras and workspace Candle follow request order" `Quick test_named_row_updates_extras_and_supply;
          Alcotest.test_case "a named refresh keeps only the supplied profile and balance" `Quick
            test_named_row_metadata_tracks_the_observation;
          Alcotest.test_case "older administrator answers cannot restore balances" `Quick test_gate_candle_projection_changes;
          Alcotest.test_case "legacy full answers only retain supplied balances" `Quick test_unscoped_gate_uses_only_the_balances_it_supplies;
          Alcotest.test_case "missing rows recover the fleet count" `Quick test_missing_members_wait_for_full;
          Alcotest.test_case "only the full roster establishes page membership" `Quick test_full_roster_owns_the_displayed_page ] );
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
      ( "Work planning",
        [ Alcotest.test_case "entry reuses only the current Goals and Tasks read" `Quick
            test_work_entry_shares_the_current_planning_read ] );
      ( "dataset notices for slots the TUI reads",
        [ Alcotest.test_case "harness verdicts re-read the open Harness tab" `Quick
            test_harness_verdicts_notice_rereads_the_open_tab;
          Alcotest.test_case "harness verdicts on another tab wait for the tab" `Quick
            test_harness_verdicts_notice_on_another_tab_waits;
          Alcotest.test_case "harness verdicts during a read leave the answer stale" `Quick
            test_harness_verdicts_notice_during_a_read;
          Alcotest.test_case "clients re-read the open Connectors tab" `Quick
            test_clients_notice_rereads_the_open_tab;
          Alcotest.test_case "clients on another tab wait for the tab" `Quick
            test_clients_notice_on_another_tab_waits;
          Alcotest.test_case "late binding replies refresh Connectors on return" `Quick
            test_binding_ack_outside_connectors;
          Alcotest.test_case
            "mcp_clients filter preserves underlying clients and read_failures"
            `Quick test_mcp_clients_filter_preserves_snapshot_and_read_failures;
          Alcotest.test_case "account emails re-read where they are drawn" `Quick
            test_account_emails_notice_reads_where_they_are_drawn;
          Alcotest.test_case "account emails elsewhere only mark stale" `Quick
            test_account_emails_notice_elsewhere_only_marks_stale;
          Alcotest.test_case "a different repository cannot refresh Git state" `Quick
            test_repository_observation_wrong_identity;
          Alcotest.test_case "repositories re-read the list and stale every detail" `Quick
            test_repositories_notice_rereads_the_list_only;
          Alcotest.test_case "repositories on another tab wait for the tab" `Quick
            test_repositories_notice_on_another_tab_waits;
          Alcotest.test_case "Keeper costs re-read where they are drawn" `Quick
            test_keeper_costs_notice_reads_where_they_are_drawn;
          Alcotest.test_case "Keeper costs on a hidden view wait for the plan" `Quick
            test_keeper_costs_notice_leaves_a_hidden_slot_for_the_plan;
          Alcotest.test_case "Keeper costs re-read under the context drawer" `Quick
            test_keeper_costs_notice_reads_under_the_context_drawer;
          Alcotest.test_case "Keeper metrics re-read the shown Keeper" `Quick
            test_keeper_metrics_notice_rereads_the_shown_keeper;
          Alcotest.test_case "Keeper metrics of another Keeper wait" `Quick
            test_keeper_metrics_notice_for_another_keeper_waits;
          Alcotest.test_case "Keeper metrics of an unknown Keeper add no entry" `Quick
            test_keeper_metrics_notice_for_an_unknown_keeper_adds_nothing;
          Alcotest.test_case "Keeper metrics with another section shown wait" `Quick
            test_keeper_metrics_notice_with_another_section_shown_waits;
          Alcotest.test_case "the observations sent with runtime_metrics outdate the slot"
            `Quick test_observations_sent_with_runtime_metrics_outdate_the_slot;
          Alcotest.test_case "notices that start no read here" `Quick
            test_notices_that_start_no_read_here;
          Alcotest.test_case "the account list notice reads where the list is drawn" `Quick
            test_provider_accounts_notice_reads_where_the_list_is_drawn;
          Alcotest.test_case "the personal Keepers notice reads where the list is drawn" `Quick
            test_personal_keepers_notice_reads_where_the_list_is_drawn;
          Alcotest.test_case "the shell notice reads the Shell" `Quick
            test_shell_notice_reads_the_shell ] );
      ( "Rocq",
        [ Alcotest.test_case "defer hidden reads and honor access" `Quick test_rocq_visibility;
          Alcotest.test_case "replacement notice owns the result" `Quick test_rocq_replacement;
          Alcotest.test_case "a reply settles an outstanding read once" `Quick test_rocq_repeated_reply;
          Alcotest.test_case "a generation alone cannot start a read" `Quick test_rocq_unrequested_reply ] );
      ( "tool metric notices",
        [ Alcotest.test_case "the visible consumer owns the request" `Quick
            test_tool_metric_reads_follow_the_visible_scope
        ; Alcotest.test_case "catalog and Keeper replies may overtake each other" `Quick
            test_catalog_keeper_race ] );
      ( "gate notices",
        [ Alcotest.test_case "each Gate notice reads what it names" `Quick
            test_gate_notices_read_by_name ] );
      ( "notice names this build lacks",
        [ Alcotest.test_case "re-read the screen and record each name once" `Quick
            test_unknown_topic_rereads_the_screen_and_records_the_name_once;
          Alcotest.test_case "read the rail's lists on every screen" `Quick
            test_unknown_topic_reads_the_rail_on_every_screen ] );
      ( "dropped notices",
        [ Alcotest.test_case "re-read the screen and outdate the hidden ones" `Quick
            test_dropped_notices_reread_every_screen;
          Alcotest.test_case "read again what is open, as it is open" `Quick
            test_dropped_notices_read_what_is_open;
          Alcotest.test_case "a pending revision belongs to its publication" `Quick
            test_a_pending_revision_belongs_to_its_publication;
          Alcotest.test_case "a page left behind is read again" `Quick
            test_a_page_left_behind_is_read_again;
          Alcotest.test_case "the fleet's reading is as old as its stream" `Quick
            test_the_fleet_reading_is_as_old_as_its_stream ] );
      ( "Board notices and the open post",
        [ Alcotest.test_case "a notice brings the new comment" `Quick
            test_a_board_notice_brings_the_new_comment;
          Alcotest.test_case "a notice during the read asks once more" `Quick
            test_a_board_notice_while_the_post_is_read;
          Alcotest.test_case "so does a notice while the Board opens" `Quick
            test_a_board_notice_while_the_board_opens;
          Alcotest.test_case "an answer on another tab reaches the post" `Quick
            test_an_answer_on_another_tab_reaches_the_post;
          Alcotest.test_case "a post refused for good is left alone" `Quick
            test_a_post_refused_for_good_is_not_read_again;
          Alcotest.test_case "a notice on another screen waits for the Board"
            `Quick test_a_board_notice_on_another_screen_waits_for_the_board;
          Alcotest.test_case "an answer behind an inspector reaches the post"
            `Quick test_an_answer_behind_an_inspector_reaches_the_post;
          Alcotest.test_case "a re-read leaves the reader in place" `Quick
            test_a_reread_leaves_the_reader_in_place ] );
      ( "schedule queue notices",
        [ Alcotest.test_case "invalidate a hidden schedule page" `Quick
            test_queue_notice_invalidates_hidden_schedule_page;
          Alcotest.test_case "reread after an in-flight queue notice" `Quick
            test_queue_notice_during_initial_schedule_read ] );
    ]
