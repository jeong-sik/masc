open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_feature_wave1_store_and_polish_nits () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let has_cmd pred cmds = List.exists pred cmds in

  (* === Feature 1: Artifacts auto-detail fetch, stale guard, [y]/[H]/[e]/[o] === *)
  let art_a : Wire_artifacts.artifact_entry =
    {
      id = "art-alpha";
      revision = 2;
      title = "Alpha Brief";
      summary = "Alpha HTML";
      author = "alpha";
      created_at_unix = 1795254000.0;
      body = { sha256 = "sha-alpha-111"; bytes = 128; mime = "text/html" };
    }
  in
  let art_b : Wire_artifacts.artifact_entry =
    {
      art_a with
      id = "art-beta";
      title = "Beta Note";
    }
  in
  let m_art =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art_a; art_b ];
    }
  in
  let m_art2, cmds_move =
    Update.step ~now:t1 m_art (Msg.Key_event (char_key "j"))
  in
  Alcotest.(check bool) "moving artifact selection fetches Get_artifact_detail(art-beta)"
    true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id = "art-beta"; _ }; _ } ->
             true
         | _ -> false)
       cmds_move);
  (* A content digest can be shared by two publications. *)
  let stale_detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = art_a;
      content = "<h1>STALE ALPHA</h1>";
      revisions = [];
      sharing = Some { access = Wire_artifacts.Private; version = 0 };
    }
  in
  let m_art_after_stale, _ =
    Update.step ~now:t1 m_art2
      (Msg.Http_reply
         {
           epoch = m_art2.epoch;
           reply = Msg.Reply_artifact_detail { id = "art-alpha"; requested_at = t0; result = Ok stale_detail };
         })
  in
  Alcotest.(check bool) "stale detail with the same body digest is ignored" true
    (Option.is_none (Observed.to_option m_art_after_stale.knowledge.active_artifact_detail));
  let _, cmds_e =
    Update.step ~now:t1 m_art (Msg.Key_event (char_key "e"))
  in
  Alcotest.(check bool) "Artifacts [e] emits Export_artifact(open_after=false, .html)"
    true
    (has_cmd
       (function
         | Cmd.Export_artifact { id = "art-alpha"; ext = ".html"; open_after = false; _ } ->
             true
         | _ -> false)
       cmds_e);
  let _, cmds_o =
    Update.step ~now:t1 m_art (Msg.Key_event (char_key "o"))
  in
  Alcotest.(check bool) "Artifacts [o] emits Export_artifact(open_after=true, .html)"
    true
    (has_cmd
       (function
         | Cmd.Export_artifact { id = "art-alpha"; ext = ".html"; open_after = true; _ } ->
             true
         | _ -> false)
       cmds_o);
  let _, cmds_h =
    Update.step ~now:t1 m_art (Msg.Key_event (char_key "H"))
  in
  Alcotest.(check bool) "Artifacts [H] copies SHA-256" true
    (has_cmd
       (function Cmd.Copy_clipboard "sha-alpha-111" -> true | _ -> false)
       cmds_h);

  (* === Feature 2: Runtime_addons_browser, stale tab guard, Space/t/y/o, SSE invalidation === *)
  let client_1 : Wire_browser_lane.browser_client_row =
    {
      client_id = "ego-1";
      browser = "Ego Browser";
      version = "131.0";
      engine_version = "131.0";
      transport = "ego";
      space = Some { space_id = 1; space_name = "research" };
      ownership = Some "agent";
      presence_state = Some "live";
      presence_reason = None;
      interactions = [];
      last_activities = [];
    }
  in
  let tab_1 : Wire_browser_lane.browser_tab_row =
    {
      id = 7;
      title = "Docs";
      url = "https://example.com/docs";
      active = true;
      window_id = Some 1;
      opened_by = Some Wire_browser_lane.Tab_origin_agent;
      label = None;
      dialog_present = false;
      dialog_kind = None;
    }
  in
  let m_ab =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; pane_index = 1 };
      runtime =
        Runtime_state.empty
        |> Runtime_state.set_tab Nav.Runtime_addons_browser
        |> Runtime_addons_store.set_view Browser
        |> Runtime_browser_store.apply_browser_lane ~observed_at:t0
             {
               ok = true;
               available = true;
               inventory_complete = true;
               client_count = 1;
               issue_count = 0;
               automatic_browse_ok = true;
               detail = None;
               clients = [ client_1 ];
               issues = [];
             };
    }
  in
  Alcotest.(check int) "Runtime_addons_browser has 2 focusable panes" 2
    (Pane_layout.focusable_pane_count m_ab);
  let m_ab, cmds_t = Update.step ~now:t1 m_ab (Msg.Key_event (char_key "t")) in
  let generation = Runtime_state.String_map.find "ego-1" m_ab.runtime.pending_tab_reads in
  Alcotest.(check bool) "[t] emits Post_browser_tabs for selected client" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_browser_tabs { client_id = "ego-1"; generation = sent }; _ } ->
             Int.equal generation sent
         | _ -> false)
       cmds_t);
  (* Stale Reply_browser_tabs for wrong client_id must be ignored *)
  let m_ab_stale, _ =
    Update.step ~now:t1 m_ab
      (Msg.Http_reply
         {
           epoch = m_ab.epoch;
           reply =
             Msg.Reply_browser_tabs
               {
                 client_id = "other-client"; generation;
                 result =
                   Ok
                     (Wire_browser_lane.Tabs_read {
                       client_id = "other-client"; space_id = None;
                       tabs = [ tab_1 ];
                       coverage = All_tabs;
                     });
               };
         })
  in
  Alcotest.(check bool) "stale Reply_browser_tabs ignored" true
    (Option.is_none
       (Observed.to_option
          (Runtime_browser_store.browser_tabs_for ~client_id:"other-client"
             m_ab_stale.runtime)));
  let m_ab_tabs, _ =
    Update.step ~now:t1 m_ab
      (Msg.Http_reply
         {
           epoch = m_ab.epoch;
           reply =
             Msg.Reply_browser_tabs
               {
                 client_id = "ego-1"; generation;
                 result =
                   Ok
                     (Wire_browser_lane.Tabs_read {
                       client_id = "ego-1"; space_id = Some 1;
                       tabs = [ tab_1 ];
                       coverage = All_tabs;
                     });
               };
         })
  in
  (* Space switches browser_right_focus Clients -> Tabs; y copies URL; o opens URL *)
  let m_ab_tab_focus, _ =
    Update.step ~now:t1 m_ab_tabs (Msg.Key_event (char_key " "))
  in
  Alcotest.(check bool) "[Space] toggles right focus to `Tabs" true
    (m_ab_tab_focus.runtime.browser_right_focus = `Tabs);
  let _, cmds_tab_y =
    Update.step ~now:t1 m_ab_tab_focus (Msg.Key_event (char_key "y"))
  in
  Alcotest.(check bool) "[y] on tab copies tab URL" true
    (has_cmd
       (function Cmd.Copy_clipboard "https://example.com/docs" -> true | _ -> false)
       cmds_tab_y);
  let _, cmds_tab_o =
    Update.step ~now:t1 m_ab_tab_focus (Msg.Key_event (char_key "o"))
  in
  Alcotest.(check bool) "[o] on tab emits Open_external_url" true
    (has_cmd
       (function
         | Cmd.Open_external_url url -> String.equal (url :> string) "https://example.com/docs"
         | _ -> false)
       cmds_tab_o);
  (* SSE lane_addons notice triggers Get_lane_addons refetch when viewing Runtime *)
  let _, cmds_sse_addon =
    Update.step ~now:t1 m_ab
      (Msg.Sse_event
         {
           epoch = m_ab.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 10;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Dataset_changed
                        { dataset = `Lane_addons; keeper = None });
               };
         })
  in
  Alcotest.(check bool) "SSE lane_addons notice refetches Get_lane_addons on Runtime"
    true
    (has_cmd
       (function Cmd.Http_get { req = Cmd.Get_lane_addons; _ } -> true | _ -> false)
       cmds_sse_addon);

  (* === Feature 3: [M] toggles Memory Flow mode on Knowledge > Memory & Keeper_memory (freeing [g] for Home) === *)
  let m_mem =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory Knowledge_state.empty;
    }
  in
  let next_mode m = fst (Update.step ~now:t1 m (Msg.Key_event (char_key "M"))) in
  let charts = next_mode m_mem in
  Alcotest.(check bool) "World memory opens the flow chart on request" true
    (charts.knowledge.world_chart = Some Masc_tui_ui.Memory_flow.Flow_io);
  let net = next_mode charts in
  Alcotest.(check bool) "World memory chart switches to net totals" true
    (net.knowledge.world_chart = Some Masc_tui_ui.Memory_flow.Net_total);
  Alcotest.(check bool) "World memory returns to its reading list" true
    (Option.is_none (next_mode net).knowledge.world_chart);

  (* === Feature 4: Honest Per-View SSOT mode + Unified Infra timeline [s] === *)
  let live_fr =
    {
      m0.freshness with
      observer = Health.Live { last_event_ns = t0; revision = 1 };
      fleet = Health.Live { last_event_ns = t0; revision = 1 };
      view_stream = Some (Health.Live { last_event_ns = t0; revision = 1 });
    }
  in
  let m_live =
    let health = sample_health () in
    {
      m0 with
      auth_session = Rbac.admin_session;
      freshness = live_fr;
      server_identity = { m0.server_identity with health = Some health };
    }
  in
  (match View_freshness.mode m_live with
  | View_freshness.Live_sse _ -> ()
  | View_freshness.Synced_snapshot _ | View_freshness.Snapshot_only _ ->
      Alcotest.fail "Pulse should be Live_sse");
  let m_work = { m_live with nav = { m_live.nav with workspace = Nav.Work } } in
  (match View_freshness.mode m_work with
  | View_freshness.Synced_snapshot _ -> ()
  | View_freshness.Live_sse _ | View_freshness.Snapshot_only _ ->
      Alcotest.fail "Work should be Synced_snapshot");
  let m_repos =
    {
      m_live with
      nav = { m_live.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_repos_changes m_live.infra;
    }
  in
  (match View_freshness.mode m_repos with
  | View_freshness.Snapshot_only _ -> ()
  | View_freshness.Live_sse _ | View_freshness.Synced_snapshot _ ->
      Alcotest.fail "Infra > Repos & Changes should be Snapshot_only");
  let log_row : Wire_infra.system_log_entry =
    {
      seq = 1;
      ts = "2026-11-23T01:00:00Z";
      level = Wire_infra.Log_info;
      source = "server";
      module_name = "server";
      message = "server boot log";
      keeper = Some "alpha";
      turn_id = None;
      category = None;
      details = `Assoc [];
    }
  in
  let m_logs =
    {
      m_live with
      nav = { m_live.nav with workspace = Nav.Infra };
      infra =
        Infra_store.empty
        |> Infra_store.set_tab Nav.Infra_activity_logs
        |> Infra_store.apply_log_snapshot [ log_row ]
        |> Infra_store.push_activity
             {
               Infra_store.at_unix = 1795400000.0;
               kind = Infra_store.Activity_tool_call;
               keeper = Some "beta";
               summary = "tool_done";
               detail = Some "ran cargo test";
             };
    }
  in
  Alcotest.(check int) "Source_all merges 1 log + 1 event = 2" 2
    (List.length (Infra_store.visible_timeline m_logs.infra));
  let _, cmds_evt_y = Update.step ~now:t1 m_logs (Msg.Key_event (char_key "y")) in
  Alcotest.(check bool) "[y] on newest Entry_event copies event detail" true
    (has_cmd
       (function
         | Cmd.Copy_clipboard s ->
             Text_util.contains_ci ~needle:"ran cargo test" s
         | _ -> false)
       cmds_evt_y);
  let m_logs_s1, _ = Update.step ~now:t1 m_logs (Msg.Key_event (char_key "s")) in
  Alcotest.(check bool) "[s] 1st press -> Source_logs" true
    (m_logs_s1.infra.source_filter = Infra_store.Source_logs);
  Alcotest.(check int) "Source_logs has 1 item" 1
    (List.length (Infra_store.visible_timeline m_logs_s1.infra));
  let m_logs_s2, _ = Update.step ~now:t1 m_logs_s1 (Msg.Key_event (char_key "s")) in
  Alcotest.(check bool) "[s] 2nd press -> Source_events" true
    (m_logs_s2.infra.source_filter = Infra_store.Source_events);
  Alcotest.(check int) "Source_events has 1 item" 1
    (List.length (Infra_store.visible_timeline m_logs_s2.infra));

  (* === 4 Polish Nits (#373/#374) === *)
  (* Nit 2: Left_press in apply_mouse does NOT cancel editing_field_key; Wheel DOES *)
  let edit_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-edit";
      sections =
        [
          {
            id = "tui";
            category = Wire_config.Cat_general_ui;
            title = "TUI";
            fields =
              [
                {
                  table = "tui";
                  key = "audio_input_device";
                  full_key = "tui.audio_input_device";
                  label = "Audio Input Device";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_string;
                  value = Wire_config.Val_string "default";
                  default_value = None;
                  provenance = Wire_config.Prov_project;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Hot_reload;
                  secret = false;
                  writable = true;
                };
              ];
          };
        ];
    }
  in
  let m_edit =
    let cfg =
      match
        Config_store.empty
        |> Config_store.set_tab Nav.Settings_general_ui
        |> Config_store.apply_schema ~observed_at:t0 edit_schema
        |> Config_store.begin_edit_selected
      with
      | Ok c -> c
      | Error msg -> Alcotest.fail ("begin_edit_selected failed: " ^ msg)
    in
    {
      m0 with
      config = cfg;
      nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_general_ui) };
    }
  in
  Alcotest.(check bool) "editing started" true
    (Config_store.is_editing_field m_edit.config);
  let m_after_click, _ =
    Update.step ~now:t1 m_edit
      (Msg.Mouse_event (Keymap.Input.Left_press { col = 10; row = 5 }))
  in
  Alcotest.(check bool) "Nit 2: Left_press preserves editing_field_key" true
    (Config_store.is_editing_field m_after_click.config);
  let m_after_wheel, _ =
    Update.step ~now:t1 m_after_click
      (Msg.Mouse_event
         (Keymap.Input.Wheel { col = 10; row = 5; dir = Keymap.Input.Wheel_down }))
  in
  Alcotest.(check bool) "Nit 2: Wheel_down cancels editing_field_key" false
    (Config_store.is_editing_field m_after_wheel.config);
  (* Nit 4: Incidents [J] scrolls bracket-prefixed embedded JSON via Json_tree line count *)
  let big_json =
    "[HTTP 500] {"
    ^ String.concat ","
        (List.init 30 (fun i -> Printf.sprintf "\"k%02d\":\"val-%02d\"" i i))
    ^ "}"
  in
  let incidents_with_json, _ =
    Incidents.push ~occurred_at_unix:1795254000.0
      ~source:Health.Source_client_http ~summary:(Say.literal "HTTP fail")
      ~detail:big_json ~status:Health.Resolved Incidents.empty
  in
  let m_inc =
    {
      m0 with
      nav = { m0.nav with overlay = Some Nav.Incidents };
      incidents = incidents_with_json;
    }
  in
  let m_inc_j, _ = Update.step ~now:t1 m_inc (Msg.Key_event (char_key "J")) in
  Alcotest.(check bool) "Nit 4: Incidents [J] scrolls bracket-prefixed embedded JSON"
    true (m_inc_j.incidents.detail_scroll_offset > 0);

  (* === Review #389 Regressions (Items 6, 9, 13) === *)
  (* Item 9: view_stream cleared on tab change, stale freshness ignored, Keepers Focus Mode SSOT *)
  let m_eff_live =
    {
      m_live with
      nav = { m_live.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_efficiency_spend m_live.runtime;
      freshness =
        {
          m_live.freshness with
          view_stream = Some (Health.Live { last_event_ns = t0; revision = 1 });
        };
    }
  in
  (match View_freshness.mode m_eff_live with
  | View_freshness.Live_sse { live_count = 3; planned_count = 3; _ } -> ()
  | _ -> Alcotest.fail "expected Live_sse 3/3 on Runtime_efficiency_spend");
  let m_failover, _ =
    Update.step ~now:t1 m_eff_live (Msg.Key_event (char_key "]"))
  in
  Alcotest.(check bool) "Item 9: switching away from view-stream tab clears view_stream"
    true (Option.is_none m_failover.freshness.view_stream);
  let m_after_stale_sse, _ =
    Update.step ~now:t1 m_failover
      (Msg.Sse_freshness
         {
           epoch = m_failover.epoch;
           stream = Subscriptions.Stream_model_metrics;
           freshness =
             Health.Disconnected { since_ns = t1; reason = Health.Stream_eof };
         })
  in
  Alcotest.(check bool) "Item 9: stale view_stream Disconnected ignored after tab switch"
    true (Option.is_none m_after_stale_sse.freshness.view_stream);
  let m_dive_mem =
    {
      m_eff_live with
      fleet =
        m_eff_live.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          m_eff_live.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  Alcotest.(check int) "Item 9: Keepers Focus Mode drops view-scoped stream from Subscriptions.plan"
    2 (List.length (Subscriptions.plan m_dive_mem));
  (match View_freshness.mode m_dive_mem with
  | View_freshness.Synced_snapshot _ -> ()
  | _ -> Alcotest.fail "Item 9: Keepers Keeper_memory must report Synced_snapshot");
  let m_dive_chat =
    {
      m_eff_live with
      fleet =
        m_eff_live.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
      nav =
        {
          m_eff_live.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  (match View_freshness.mode m_dive_chat with
  | View_freshness.Live_sse { live_count = 2; planned_count = 2; _ } -> ()
  | _ -> Alcotest.fail "Item 9: Keepers Keeper_chat must report Live_sse 2/2 (not inherited 3/3)");
  let m_personal =
    {
      m_dive_mem with
      fleet = Fleet_roster.set_fleet_mode Nav.Fleet_personal m_dive_mem.fleet;
      nav = { m_dive_mem.nav with zoomed = false; pane_index = 1 };
    }
  in
  (match View_freshness.mode m_personal with
  | View_freshness.Live_sse _ -> ()
  | View_freshness.Synced_snapshot _ | View_freshness.Snapshot_only _ ->
      Alcotest.fail "a personal conversation has the freshness of its own view, not of a Keeper's tab");

  (* Item 13: Runtime_addons_browser pane 1 [y] respects browser_right_focus *)
  let bl_snap : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = true;
      client_count = 1;
      issue_count = 0;
      automatic_browse_ok = true;
      detail = None;
      clients =
        [
          {
            client_id = "ego-client-focus-1";
            browser = "Ego";
            version = "131";
            engine_version = "131";
            transport = "ego";
            space = None;
            ownership = Some "agent";
            presence_state = Some "present";
            presence_reason = None;
            interactions = [];
            last_activities = [];
          };
        ];
      issues = [];
    }
  in
  let tabs_snap : Wire_browser_lane.browser_tabs_response =
    Wire_browser_lane.Tabs_read {
      client_id = "ego-client-focus-1"; space_id = None;
      tabs =
        [
          {
            id = 7;
            title = "Focus Tab";
            url = "https://example.com/focus-tab";
            active = true;
            window_id = Some 1;
            opened_by = Some Wire_browser_lane.Tab_origin_agent;
            label = None;
            dialog_present = false;
            dialog_kind = None;
          };
        ];
      coverage = All_tabs;
    }
  in
  let m_ab_p1 =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; pane_index = 1 };
      runtime =
        Runtime_state.empty
        |> Runtime_state.set_tab Nav.Runtime_addons_browser
        |> Runtime_addons_store.set_view Browser
        |> Runtime_browser_store.apply_browser_lane ~observed_at:t0 bl_snap
        |> Runtime_browser_store.apply_browser_tabs ~observed_at:t0
             ~client_id:"ego-client-focus-1" tabs_snap;
    }
  in
  let _, cmds_cl_y = Update.step ~now:t1 m_ab_p1 (Msg.Key_event (char_key "y")) in
  Alcotest.(check bool) "Item 13: Clients focus [y] copies client_id" true
    (has_cmd
       (function Cmd.Copy_clipboard s -> String.equal s "ego-client-focus-1" | _ -> false)
       cmds_cl_y);
  let m_ab_tabs, _ = Update.step ~now:t1 m_ab_p1 (Msg.Key_event (char_key " ")) in
  let _, cmds_tb_y = Update.step ~now:t1 m_ab_tabs (Msg.Key_event (char_key "y")) in
  Alcotest.(check bool) "Item 13: Tabs focus [y] copies tab URL" true
    (has_cmd
       (function Cmd.Copy_clipboard s -> String.equal s "https://example.com/focus-tab" | _ -> false)
       cmds_tb_y);

  (* Item 6: Reply_artifact_detail Error on zoomed Knowledge > Artifacts marks detail failed *)
  let sha_art : Wire_artifacts.artifact_entry =
    {
      id = "artifact-aabbccdd11223344";
      revision = 1;
      title = "SHA Doc";
      summary = "";
      author = "alpha";
      created_at_unix = 1795254000.0;
      body = { sha256 = "sha-target-999"; bytes = 128; mime = "text/html" };
    }
  in
  let m_sha_zoom =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ sha_art ]
        |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:"sha-target-999";
    }
  in
  let m_sha_err, _ =
    Update.step ~now:t1 m_sha_zoom
      (Msg.Http_reply
         {
           epoch = m_sha_zoom.epoch;
           reply =
             Msg.Reply_artifact_detail
               {
                 id = "artifact-aabbccdd11223344";
                 requested_at = t0;
                 result =
                   Error (Msg.Http_error { status = 404; body = "gone"; api_error = None });
               };
         })
  in
  (match m_sha_err.knowledge.active_artifact_detail with
  | Observed.Failed _ -> ()
  | _ -> Alcotest.fail "Item 6: expected active_artifact_detail = Observed.Failed on zoomed Artifacts")

let test_pr54465_p2_fixes () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let t1 = Clock.Mono.of_ns 2_000_000_000L in
  let has_cmd pred cmds = List.exists pred cmds in

  (* P2-1: Browser tabs keyed per client_id — client A failure never leaks to client B *)
  let mk_client cid : Wire_browser_lane.browser_client_row =
    {
      client_id = cid;
      browser = "Ego Browser";
      version = "131.0";
      engine_version = "131.0";
      transport = "ego";
      space = Some { space_id = 1; space_name = cid };
      ownership = Some "agent";
      presence_state = Some "present";
      presence_reason = None;
      interactions = [];
      last_activities = [];
    }
  in
  let bl : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = true;
      client_count = 2;
      issue_count = 0;
      automatic_browse_ok = true;
      detail = None;
      clients = [ mk_client "ego-a"; mk_client "ego-b" ];
      issues = [];
    }
  in
  let m_bl =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; pane_index = 1 };
      runtime =
        Runtime_state.empty
        |> Runtime_state.set_tab Nav.Runtime_addons_browser
        |> Runtime_addons_store.set_view Browser
        |> Runtime_browser_store.apply_browser_lane ~observed_at:t0 bl;
    }
  in
  let m_bl, _ = Update.step ~now:t1 m_bl (Msg.Key_event (char_key "t")) in
  let generation = Runtime_state.String_map.find "ego-a" m_bl.runtime.pending_tab_reads in
  let m_bl_err, _ =
    Update.step ~now:t1 m_bl
      (Msg.Http_reply
         {
           epoch = m_bl.epoch;
           reply =
             Msg.Reply_browser_tabs
               {
                 client_id = "ego-a"; generation;
                 result =
                   Error
                     (Msg.Http_error
                        { status = 500; body = "ego-a boom"; api_error = None });
               };
         })
  in
  (match Runtime_browser_store.browser_tabs_for ~client_id:"ego-a" m_bl_err.runtime with
  | Observed.Failed _ -> ()
  | _ -> Alcotest.fail "P2-1: expected ego-a browser_tabs slot to be Failed");
  (match Runtime_browser_store.browser_tabs_for ~client_id:"ego-b" m_bl_err.runtime with
  | Observed.Absent -> ()
  | _ -> Alcotest.fail "P2-1: expected ego-b browser_tabs slot to stay Absent");

  (* P2-2: Filtered-empty Knowledge > Artifacts emits 0 cmds on [y]/[o]/[e]/[H] *)
  let art_a : Wire_artifacts.artifact_entry =
    {
      id = "art-existing";
      revision = 1;
      title = "Existing Artifact";
      summary = "Real";
      author = "alpha";
      created_at_unix = 1795254000.0;
      body = { sha256 = "sha-existing"; bytes = 64; mime = "text/html" };
    }
  in
  let m_missing_art =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art_a ]
        |> Knowledge_store.set_filter "art-nonexistent";
    }
  in
  List.iter
    (fun key ->
      let _, cmds =
        Update.step ~now:t1 m_missing_art (Msg.Key_event (char_key key))
      in
      Alcotest.(check int)
        (Printf.sprintf "P2-2: Knowledge_artifacts [%s] emits 0 cmds when filtered empty"
           key)
        0 (List.length cmds))
    [ "y"; "o"; "e"; "H" ];

  (* P2-3 & P3-1: Artifact detail failure is target-scoped and non-retryable skips refire *)
  let art_b : Wire_artifacts.artifact_entry =
    {
      art_a with
      id = "art-other";
      title = "Other Artifact";
      body = { sha256 = "sha-other"; bytes = 32; mime = "text/markdown" };
    }
  in
  let k_fail =
    Knowledge_state.empty
    |> Knowledge_store.set_tab Nav.Knowledge_artifacts
    |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art_a; art_b ]
    |> Knowledge_documents_store.mark_artifact_detail_failed ~target:"art-existing" ~at:t1
         ~reason:"HTTP 404: not found" ~retryable:false
  in
  Alcotest.(check bool) "P2-3: failure surfaces for matching artifact" true
    (Option.is_some (Knowledge_documents_store.artifact_detail_failure_for_entry art_a k_fail));
  Alcotest.(check bool) "P2-3: failure does not bleed to other artifact" false
    (Option.is_some (Knowledge_documents_store.artifact_detail_failure_for_entry art_b k_fail));
  let m_fail = { m0 with nav = { m0.nav with workspace = Nav.Knowledge }; knowledge = k_fail } in
  let moved, reads = Update.step ~now:t2 m_fail (Msg.Key_event (char_key "j")) in
  Alcotest.(check bool) "a failed publication cannot suppress the new selection's request"
    true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id = "art-other"; _ }; _ } ->
             true
         | _ -> false)
       reads);
  (match Knowledge_documents_store.selected_artifact_detail moved.knowledge with
   | Observed.Unreported | Observed.Loading _ -> ()
   | Observed.Absent | Observed.Failed _ | Observed.Value _ ->
       Alcotest.fail "the new publication has not answered yet");
  (match Knowledge_documents_store.artifact_observation_for_entry art_a moved.knowledge with
   | Observed.Failed { retryable = false; _ } -> ()
   | Observed.Failed { retryable = true; _ } | Observed.Absent | Observed.Value _
   | Observed.Unreported | Observed.Loading _ ->
       Alcotest.fail "the original failure belongs to the first publication");
  let reqs_no_force = View_fetches.fetches_for_current_view ~force:false m_fail in
  Alcotest.(check bool) "P3-1: non-retryable artifact detail failure does not refire"
    false
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id = "art-existing"; _ }; _ } ->
             true
         | _ -> false)
       reqs_no_force);
  let reqs_force = View_fetches.fetches_for_current_view ~force:true m_fail in
  Alcotest.(check bool) "P3-1: force refresh DOES refire failed artifact detail"
    true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id = "art-existing"; _ }; _ } ->
             true
         | _ -> false)
       reqs_force);

  (* P2-4: Reply_lane_addons 5xx marks lane_addons slot as Observed.Failed(retryable=true) *)
  let m_addons_err, _ =
    Update.step ~now:t1 m_bl
      (Msg.Http_reply
         {
           epoch = m_bl.epoch;
           reply =
             Msg.Reply_lane_addons
               (Error
                  (Msg.Http_error
                     { status = 502; body = "bad gateway"; api_error = None }));
         })
  in
  (match m_addons_err.runtime.lane_addons with
  | Observed.Failed { retryable = true; _ } -> ()
  | _ ->
      Alcotest.fail
        "P2-4: expected Reply_lane_addons 502 to mark lane_addons Failed(retryable=true)");
  Alcotest.(check bool) "P2-4: Reply_lane_addons 502 records HTTP incident" true
    (Incidents.count m_addons_err.incidents > Incidents.count m_bl.incidents)

let test_pr54538_reply_artifacts_dive_target_and_p3_guards () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let t1 = Clock.Mono.of_ns 2_000_000_000L in
  let has_cmd pred cmds = List.exists pred cmds in
  let art_a : Wire_artifacts.artifact_entry =
    {
      id = "art-alpha";
      revision = 1;
      title = "Alpha";
      summary = "First";
      author = "alpha";
      created_at_unix = 1795254000.0;
      body = { sha256 = "sha-alpha"; bytes = 64; mime = "text/html" };
    }
  in
  let art_b : Wire_artifacts.artifact_entry =
    {
      art_a with
      id = "art-beta";
      revision = 3;
      title = "Beta";
      body = { sha256 = "sha-beta"; bytes = 128; mime = "text/markdown" };
    }
  in
  (* P2 #2a: Knowledge_artifacts filtered to art-beta fetches art-beta, not art-alpha *)
  let m_art_b =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_store.set_filter "Beta";
    }
  in
  let _, cmds_art_b =
    Update.step ~now:t1 m_art_b
      (Msg.Http_reply
         {
           epoch = m_art_b.epoch;
           reply = Msg.Reply_artifacts { generation = 0; result = Ok [ art_a; art_b ] };
         })
  in
  Alcotest.(check bool)
    "P2 #2: Reply_artifacts on Knowledge_artifacts(Beta) fetches art-beta" true
    (has_cmd
       (function
         | Cmd.Http_get
             { req = Cmd.Get_artifact_detail { id = "art-beta"; revision = None }; _ } ->
             true
         | _ -> false)
       cmds_art_b);
  Alcotest.(check bool)
    "P2 #2: Reply_artifacts on Knowledge_artifacts(Beta) never fetches art-alpha"
    false
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_artifact_detail { id = "art-alpha"; _ }; _ } ->
             true
         | _ -> false)
       cmds_art_b);
  (* P2 #2b: Knowledge_artifacts with no matching selection emits 0 cmds *)
  let m_art_missing =
    {
      m_art_b with
      knowledge = Knowledge_store.set_filter "art-missing" m_art_b.knowledge;
    }
  in
  let _, cmds_art_missing =
    Update.step ~now:t1 m_art_missing
      (Msg.Http_reply
         {
           epoch = m_art_missing.epoch;
           reply = Msg.Reply_artifacts { generation = 0; result = Ok [ art_a; art_b ] };
         })
  in
  Alcotest.(check int)
    "P2 #2: Reply_artifacts with unmatched filter emits 0 cmds" 0
    (List.length cmds_art_missing);
  (* P3-1: Reply_artifacts does not refire non-retryable failed artifact detail *)
  let m_non_retry =
    {
      m_art_b with
      knowledge =
        m_art_b.knowledge
        |> Knowledge_documents_store.mark_artifact_detail_failed ~target:"art-beta" ~at:t0
             ~reason:"HTTP 404: not found" ~retryable:false;
    }
  in
  let _, cmds_non_retry =
    Update.step ~now:t1 m_non_retry
      (Msg.Http_reply
         {
           epoch = m_non_retry.epoch;
           reply = Msg.Reply_artifacts { generation = 0; result = Ok [ art_a; art_b ] };
         })
  in
  Alcotest.(check int)
    "P3-1: Reply_artifacts skips refire on non-retryable detail failure" 0
    (List.length cmds_non_retry);
  (* P3-2: Moving browser client cursor to client with fresh/non-retryable tabs emits 0 cmds *)
  let mk_client cid : Wire_browser_lane.browser_client_row =
    {
      client_id = cid;
      browser = "Ego";
      version = "131.0";
      engine_version = "131.0";
      transport = "ego";
      space = None;
      ownership = Some "agent";
      presence_state = Some "present";
      presence_reason = None;
      interactions = [];
      last_activities = [];
    }
  in
  let bl : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = true;
      client_count = 2;
      issue_count = 0;
      automatic_browse_ok = true;
      detail = None;
      clients = [ mk_client "ego-1"; mk_client "ego-2" ];
      issues = [];
    }
  in
  let m_bl_fresh =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; pane_index = 1 };
      runtime =
        Runtime_state.empty
        |> Runtime_state.set_tab Nav.Runtime_addons_browser
        |> Runtime_addons_store.set_view Browser
        |> Runtime_browser_store.apply_browser_lane ~observed_at:t0 bl
        |> Runtime_browser_store.mark_browser_tabs_failed ~at:t0 ~client_id:"ego-2"
             ~reason:"HTTP 403" ~retryable:false;
    }
  in
  let _, cmds_move_bl =
    Update.step ~now:t1 m_bl_fresh (Msg.Key_event (char_key "j"))
  in
  Alcotest.(check int)
    "P3-2: cursor move to client with non-retryable tab error emits 0 cmds" 0
    (List.length cmds_move_bl)

let suites =
  [ ( "artifacts"
    , [ Alcotest.test_case "Feature Wave 1: Artifacts, Addons/Browser, Memory Flow, SSOT/Logs & 4 Polish Nits"
            `Quick test_feature_wave1_store_and_polish_nits
      ; Alcotest.test_case "PR #54465 P2-1..4 & P3-1 regressions" `Quick
            test_pr54465_p2_fixes
      ; Alcotest.test_case
            "PR #54538 P2 #2 Reply_artifacts dive target & P3 refire guards"
            `Quick test_pr54538_reply_artifacts_dive_target_and_p3_guards
      ] )
  ]
