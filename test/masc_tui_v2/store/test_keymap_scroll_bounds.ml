open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture
module Diff_fixture = Tui_memory_diff_fixture

(* ---------- Pillar 2: All 16 ArrowDown / End / Viewport Scroll Bounds ---------- *)

let test_pillar2_scroll_bounds_all_surfaces () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  (* 1. Keeper_memory & Keeper_work_candle: >160 rows, End reaches exact bottom, no overshoot, ArrowUp steps -1 *)
  let big_facts =
    List.init 220 (fun i ->
        Wire_memory_diff.Fact_added
          {
            fact =
              Diff_fixture.fact
                ~id:(Printf.sprintf "fact-%03d" i)
                (Printf.sprintf "Detail fact line %03d" i);
          })
  in
  let big_diff =
    Diff_fixture.keeper_diff ~total_facts_now:220
      ~retrieval_heat:(Diff_fixture.heat ~total_events:220 220)
      (big_facts
      @ [ Wire_memory_diff.Fact_retracted
            (Diff_fixture.retraction ~id:"inv-1"
               ~missing_premise_ids:[ "prem-secret-99" ] "Invalidated stale premise") ])
  in
  let m_kmem =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      knowledge =
        base.knowledge
        |> Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
        |> Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_diff
        |> Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha")
             ~window:Knowledge_state.Window_24h
             (Observed.known ~observed_at:t0 big_diff);
    }
  in
  let m_kmem_end, _ = step m_kmem (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "Keeper_memory End goes past old 160 cap (>180)" true
    (m_kmem_end.nav.keeper_detail_scroll_offset > 180);
  let m_kmem_dn, _ = step m_kmem_end (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Keeper_memory Down at End does NOT overshoot"
    m_kmem_end.nav.keeper_detail_scroll_offset m_kmem_dn.nav.keeper_detail_scroll_offset;
  let m_kmem_up, _ = step m_kmem_end (mk_key Keymap.Input.Up) in
  Alcotest.(check int) "Keeper_memory Up from End immediately decrements by 1"
    (m_kmem_end.nav.keeper_detail_scroll_offset - 1) m_kmem_up.nav.keeper_detail_scroll_offset;
  (* 2. Keeper_work_candle: >160 rows (tasks + schedules + posts), no skip > 0 jump, exact clamp *)
  let many_alpha_tasks =
    List.init 100 (fun i ->
        mk_task
          ~id:(Printf.sprintf "alpha-task-%03d" i)
          ~title:(Printf.sprintf "Alpha deliverable %03d" i)
          ~goal_id:(Some "goal-1"))
  in
  let many_alpha_scheds =
    List.init 100 (fun i ->
        mk_schedule
          ~id:(Printf.sprintf "alpha-sched-%03d" i)
          ~name:(Printf.sprintf "alpha-cron-%03d" i)
          ~keeper:"alpha")
  in
  let many_alpha_posts =
    List.init 20 (fun i ->
        mk_post
          ~id:(Printf.sprintf "alpha-post-%03d" i)
          ~title:(Printf.sprintf "Alpha board update %03d" i)
          ~author:"alpha" ~signal:true)
  in
  let m_kwc =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      work =
        base.work
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:(Work_store.goals base.work) ~tasks:many_alpha_tasks)
        |> Work_store.apply_schedules ~observed_at:t0 (many_alpha_scheds, None);
      knowledge =
        Knowledge_board_store.apply_board ~observed_at:t0
          {
            posts = many_alpha_posts;
            has_more = false;
            unreadable_sources = [];
          }
          base.knowledge;
    }
  in
  let m_kwc_end, _ = step m_kwc (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "Keeper_work_candle End goes past old 160 cap" true
    (m_kwc_end.nav.keeper_detail_scroll_offset > 160);
  let m_kwc_dn, _ = step m_kwc_end (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Keeper_work_candle Down at End clamps cleanly"
    m_kwc_end.nav.keeper_detail_scroll_offset m_kwc_dn.nav.keeper_detail_scroll_offset;
  (* 3. Keepers Split pane 1 Keeper_chat uses ~embedded:true geometry & renders exact top msg *)
  let m_split_chat =
    let m_kp0 = { base with nav = { base.nav with workspace = Nav.Keepers } } in
    let m_kp_alpha, _ = step m_kp0 (mk_key Keymap.Input.Down) in
    {
      m_kp_alpha with
      nav = { m_kp_alpha.nav with workspace = Nav.Keepers; pane_index = 1 };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat m_kp_alpha.fleet;
    }
  in
  let m_split_home, _ = step m_split_chat (mk_key Keymap.Input.Home) in
  Alcotest.(check bool)
    "Keepers Split pane 1 Keeper_chat Home scrolls > 0" true
    (m_split_home.fleet.chat_scroll_offset > 0);
  let m_split_up, _ = step m_split_home (mk_key Keymap.Input.Up) in
  Alcotest.(check int) "Keepers Split pane 1 Keeper_chat Up at Home clamps"
    m_split_home.fleet.chat_scroll_offset m_split_up.fleet.chat_scroll_offset;
  let m_split_dn, _ = step m_split_home (mk_key Keymap.Input.Down) in
  Alcotest.(check int)
    "Keepers Split pane 1 Keeper_chat Down from Home decrements by 1"
    (m_split_home.fleet.chat_scroll_offset - 1)
    m_split_dn.fleet.chat_scroll_offset;
  (* 4. Knowledge > Artifacts pane 1 detail_scroll_offset works and renders scrolled slice *)
  let many_artifacts =
    List.init 60 (fun i : Wire_artifacts.artifact_entry ->
        {
          id = Printf.sprintf "artifact-%032d" i;
          revision = 1;
          title = Printf.sprintf "Artifact Report %02d" i;
          summary = "Scroll fixture";
          author = "alpha";
          created_at_unix = 1700000000.0;
          body =
            {
              sha256 = Printf.sprintf "sha-%04d-abcdef" i;
              bytes = 1024 * (i + 1);
              mime = "text/markdown";
            };
        })
  in
  let first_art_detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = List.hd many_artifacts;
      content = "";
      revisions = [];
      sharing = Some { access = Wire_artifacts.Private; version = 0 };
    }
  in
  let m_art_tall =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        base.knowledge
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 many_artifacts
        |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 first_art_detail
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts;
    }
  in
  let m_art_tall_end, _ = step m_art_tall (mk_key Keymap.Input.End) in
  Alcotest.(check int)
    "Knowledge > Artifacts pane 1 (tall viewport) clamps 5-row detail cleanly to 0"
    0 m_art_tall_end.knowledge.detail_scroll_offset;
  let m_art_zoomed =
    {
      m_art_tall with
      nav = { m_art_tall.nav with zoomed = true; pane_index = 0 };
    }
  in
  let m_art_zoomed_end, _ = step m_art_zoomed (mk_key Keymap.Input.End) in
  Alcotest.(check bool)
    "Knowledge > Artifacts zoomed End scrolls 60 published fallback items > 0"
    true
    (m_art_zoomed_end.knowledge.detail_scroll_offset > 0);
  (* 4b. Knowledge > Wiki pane 1 with wide 22-col TOC rail wraps prose cleanly & reaches exact bottom *)
  let long_wiki_toc =
    {
      (mk_wiki_detail ~slug:"arch-overview" ~title:"Architecture Overview") with
      body_markdown =
        "# Architecture Overview\n\n## Section One\n\n"
        ^ (List.init 60 (fun i ->
               Printf.sprintf
                 "- Bullet %02d with enough wrapped prose width to exercise the \
                  22-column TOC rail layout cleanly"
                 i)
           |> String.concat "\n")
        ^ "\n\n## Final Marker\n\nFINAL_WIKI_BOTTOM_LINE";
    }
  in
  let m_wiki_toc =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        base.knowledge
        |> Knowledge_documents_store.set_wiki_page ~slug:long_wiki_toc.slug
             (Observed.known ~observed_at:t0 long_wiki_toc)
        |> Knowledge_store.set_tab Nav.Knowledge_wiki;
    }
  in
  let m_wiki_end, _ = step m_wiki_toc (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "Knowledge > Wiki pane 1 (22-col TOC) End scrolls > 40"
    true (m_wiki_end.knowledge.detail_scroll_offset > 40);
  let m_wiki_dn, _ = step m_wiki_end (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Knowledge > Wiki pane 1 Down at End clamps cleanly"
    m_wiki_end.knowledge.detail_scroll_offset
    m_wiki_dn.knowledge.detail_scroll_offset;
  (* 6. Queue_context (Ctrl+T) scrolls cleanly bounded *)
  let many_scheds =
    List.init 80 (fun i ->
        mk_schedule
          ~id:(Printf.sprintf "sched-inst-%03d" i)
          ~name:(Printf.sprintf "job-%03d" i)
          ~keeper:"alpha")
  in
  let m_q0 =
    {
      base with
      work =
        Work_store.apply_schedules ~observed_at:t0 (many_scheds, None) base.work;
    }
  in
  let m_q1, _ = step_keys m_q0 [ char_key ~ctrl:true "t"; char_key "]"; char_key "]" ] in
  let m_q_end, _ = step m_q1 (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "Queue_context (Ctrl+T) End scrolls > 0" true
    (m_q_end.nav.queue_scroll_offset > 0);
  let m_q_dn, _ = step m_q_end (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Queue_context Down at End clamps cleanly"
    m_q_end.nav.queue_scroll_offset m_q_dn.nav.queue_scroll_offset;
  (* 7. Work > Pipeline height-14 race: inner_body_height=14 => false, 15 => true *)
  let mk_wp_h ~rows =
    let m0 = populated_model ~cols:140 ~rows ~with_attention:true () in
    let drafts =
      m0.drafts
      |> Drafts.set_focus true
      |> Drafts.set_current_text "l1\nl2\nl3\nl4\nl5"
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      work = Work_store.set_tab Nav.Work_pipeline m0.work;
      drafts;
    }
  in
  let m_h14 = mk_wp_h ~rows:24 in
  let m_h15 = mk_wp_h ~rows:25 in
  Alcotest.(check int) "m_h14 inner_body_height = 14" 14
    (Pane_layout.inner_body_height m_h14);
  Alcotest.(check int) "m_h15 inner_body_height = 15" 15
    (Pane_layout.inner_body_height m_h15);
  Alcotest.(check bool)
    "work_pipeline_has_linked_card false when inner_body_height=14 (left_rect.h=13)"
    false (Pane_layout.work_pipeline_has_linked_card m_h14);
  Alcotest.(check bool)
    "work_pipeline_has_linked_card true when inner_body_height=15 (left_rect.h=14)"
    true (Pane_layout.work_pipeline_has_linked_card m_h15);
  (* 8. Knowledge > Memory filtered_memory_diff_items matches missing_premise_ids & pane 0 scrolls writers when conflicts=[] *)
  let k_prem =
    m_kmem.knowledge |> Knowledge_store.set_filter "prem-secret-99"
  in
  Alcotest.(check int)
    "filtered_memory_diff_items matches inv.missing_premise_ids" 1
    (List.length (Knowledge_memory_store.filtered_memory_diff_items k_prem));
  let many_writers =
    List.init 35 (fun i : Wire_world_memory.librarian_writer_row ->
        {
          keeper = Printf.sprintf "writer-%02d" i;
          state = Wire_world_memory.Writer_open;
          available_act_tokens = [];
          snapshot_file = None;
        })
  in
  let m_mem_w =
    let wm : Wire_world_memory.world_memory =
      {
        ledger_state = Wire_world_memory.World_ledger_available;
        claims = [];
        edges = [];
        conflicts = [];
        briefing =
          {
            status = Wire_world_memory.Briefing_missing;
            text = None;
            source_ids_count = 0;
          };
        librarian_writers =
          Wire_world_memory.Writers_running
            { error_count = 0; warn_count = 0; keepers = many_writers };
      }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge =
        base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.apply_world_memory ~observed_at:t0 wm;
    }
  in
  let m_mem_w_end, _ = step m_mem_w (mk_key Keymap.Input.End) in
  Alcotest.(check int)
    "Knowledge > Memory pane 0 scrolls World + librarian_writers when conflicts=[]"
    35 m_mem_w_end.knowledge.selected_index;
  Alcotest.(check (option string))
    "Selecting last writer updates memory_diff_keeper" (Some "writer-34")
    m_mem_w_end.knowledge.memory_diff_keeper;
  (* 9. Incidents detail J/K scrolls detail_scroll_offset *)
  let m_inc =
    let inc, _ =
      Incidents.push ~occurred_at_unix:1700000000.0
        ~source:Health.Source_client_http
        ~summary:(Say.make ~ko:"긴 트레이스" ~en:"long trace")
        ~detail:
          (List.init 40 (fun i -> Printf.sprintf "frame %02d: stack detail" i)
           |> String.concat "\n")
        ~status:Health.Resolved base.incidents
    in
    {
      base with
      incidents = inc;
      nav = { base.nav with overlay = Some Nav.Incidents };
    }
  in
  let m_inc_j, _ = step m_inc (char_key ~shift:true "J") in
  Alcotest.(check bool) "Incidents Shift+J scrolls detail_scroll_offset" true
    (m_inc_j.incidents.detail_scroll_offset > 0);
  ignore (render_full ~model:m_inc_j);
  (* 10. Zero-sticky-ArrowUp proof for EVERY fixed surface & all 9 Dives *)
  let assert_scroll_exact ~label ~get_off (m0 : Model.t) =
    let m_end, _ = step m0 (mk_key Keymap.Input.End) in
    let off_end = get_off m_end in
    Alcotest.(check bool) (label ^ ": End scrolls > 0") true (off_end > 0);
    let m_dn, _ = step m_end (mk_key Keymap.Input.Down) in
    Alcotest.(check int) (label ^ ": Down at End clamps cleanly (zero overshoot)")
      off_end (get_off m_dn);
    let m_up, _ = step m_end (mk_key Keymap.Input.Up) in
    Alcotest.(check int)
      (label ^ ": Up from End decrements by 1 (zero sticky ArrowUp)")
      (off_end - 1) (get_off m_up)
  in
  (* 10-wave1-a. Runtime > Addons & Browser: Left Addons, Right Clients, Right Tabs + compact clamp *)
  let many_addons : Wire_lane_addons.lane_addons_snapshot =
    {
      configuration_complete = true;
      declarations = [];
      issues = [];
      instances =
        List.init 30 (fun i : Wire_lane_addons.addon_instance ->
            {
              runtime_presence = Wire_lane_addons.Addon_live;
              instance_id = Printf.sprintf "inst-ab-%02d" i;
              addon_id =
                (if i = 0 then "dos-machine" else Printf.sprintf "addon-ab-%02d" i);
              title = Printf.sprintf "Addon Title %02d" i;
              revision = "r1";
              phase = Wire_lane_addons.Addon_observing;
              execution_kind = Some "host_process";
              resolved_image = None;
              observation_seq = i;
              rows_count = i;
              observation_pending = false;
              visibility_kind = Some "shared";
              visibility_keeper = None;
              host_cycles = Some i;
              host_waiting_count = 0;
              host_issue_kind = None;
              action_selector = Masc_tui_core.Nav.Action_choices
                [ {action_field="kind"; action_value="observe"} ];
              config_declaration_id = None;
            });
    }
  in
  let many_clients : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = false;
      client_count = 30;
      issue_count = 2;
      automatic_browse_ok = true;
      detail = None;
      clients =
        List.init 30 (fun i : Wire_browser_lane.browser_client_row ->
            {
              client_id = Printf.sprintf "ego-client-%02d" i;
              browser = "Ego";
              version = "131";
              engine_version = "131";
              transport = "ego";
              space = Some { space_id = i + 1; space_name = Printf.sprintf "space-%02d" i };
              ownership = Some "agent";
              presence_state = Some "present";
              presence_reason = None;
              interactions = [];
              last_activities = [];
            });
      issues =
        [
          {
            kind = "ego_user_owned_space";
            instance_id = Some "inst-0";
            client_id = None;
            space = Some "personal";
            space_id = None;
            message = "personal space";
          };
          {
            kind = "ego_space_missing";
            instance_id = Some "inst-1";
            client_id = None;
            space = Some "missing";
            space_id = Some 9;
            message = "missing space";
          };
        ];
    }
  in
  let many_tabs : Wire_browser_lane.browser_tabs_response =
    Wire_browser_lane.Tabs_read {
      client_id = "ego-client-00"; space_id = Some 1;
      coverage = All_tabs;
      tabs =
        List.init 25 (fun i : Wire_browser_lane.browser_tab_row ->
            {
              id = 100 + i;
              title = Printf.sprintf "TabSentinel-%02d" i;
              url = Printf.sprintf "https://example.com/tab-%02d" i;
              active = i = 0;
              window_id = Some 1;
              opened_by = Some Wire_browser_lane.Tab_origin_agent;
              label = None;
              dialog_present = false;
              dialog_kind = None;
            });
    }
  in
  let viewer_health =
    match
      Wire_common.decode_server_health
        (`Assoc
          [ ("version", `String "0.9"); ("ready", `Bool true);
            ("account_mode", `String "Multi_account") ])
    with
    | Ok health -> health
    | Error reason -> Alcotest.fail reason
  in
  let viewer_identity ~role : Wire_common.auth_whoami =
    {
      principal = { kind = Human; id = "viewer" };
      role;
      binding = { kind = Session; id = "viewer-session" };
    }
  in
  let m_ab_base =
    let admin = viewer_identity ~role:Rbac.Admin in
    {
      base with
      server_identity = { base.server_identity with health = Some viewer_health };
      auth_session =
        Rbac.Signed_in
          {
            principal = admin.principal;
            role = admin.role;
            binding = admin.binding;
            auth_methods = viewer_health.auth_methods;
          };
      nav =
        {
          base.nav with
          workspace = Nav.Runtime;
          pane_index = 0;
          sidebar_open = Some false;
        };
      runtime =
        base.runtime
        |> Runtime_state.set_tab Nav.Runtime_addons_browser
        |> Runtime_addons_store.apply_lane_addons ~observed_at:t0 many_addons
        |> Runtime_browser_store.apply_browser_lane ~observed_at:t0 many_clients
        |> Runtime_browser_store.apply_browser_tabs ~observed_at:t0
             ~client_id:"ego-client-00" many_tabs;
    }
  in
  let requests_machine ~epoch ~source cmds =
    has_cmd
      (function
        | Cmd.Sync_streams { epoch = requested; streams } ->
            Epoch.equal epoch requested
            && List.exists
                 (function
                   | Subscriptions.Stream_machine subscription ->
                       subscription.source = source
                   | (Subscriptions.Stream_observer
                     | Subscriptions.Stream_fleet
                     | Subscriptions.Stream_model_metrics | Subscriptions.Stream_tool_metrics_series
                     | Subscriptions.Stream_logs _) -> false)
                 streams
        | _ -> false)
      cmds
  in
  let machine_for model =
    Option.map
      (fun (view : Runtime_state.machine_view) -> view.subscription.source)
      (Model.active_machine_view model)
  in
  let enter_opens_dos_screen (model : Model.t) =
    let opened, _ = step model (mk_key Keymap.Input.Enter) in
    machine_for opened = Some Wire_machine_stream.Dos
  in
  let opened, subscribe = step m_ab_base (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Enter opens the selected live DOS subscription" true
    (requests_machine ~epoch:m_ab_base.epoch ~source:Wire_machine_stream.Dos subscribe);
  let original_view =
    match Model.active_machine_view opened with
    | Some view -> view
    | None -> Alcotest.fail "the selected live DOS stream did not open"
  in
  let publish_with_cmds ~epoch ~subscription model publication =
    Update.step ~now:t0 model
      (Msg.Sse_event { epoch; event = Msg.Sse_machine_publication (subscription, publication) })
  in
  let publish ~epoch ~subscription model publication =
    fst (publish_with_cmds ~epoch ~subscription model publication)
  in
  let receive model publication =
    publish ~epoch:model.Model.epoch ~subscription:original_view.subscription model publication
  in
  let image change_count =
    Wire_machine_stream.Frame { change_count; incarnation = "worker" }
  in
  (* #49804: a frame names its screen; the view reads the PNG after it, one
     read at a time, and the last announcement is always read. *)
  let screen_reads cmds =
    List.length
      (List.filter
         (function
           | Cmd.Http_get { req = Cmd.Get_machine_screen subscription; _ } ->
               Wire_machine_stream.equal_subscription subscription original_view.subscription
           | _ -> false)
         cmds)
  in
  let screen_reply model result =
    Update.step ~now:t0 model
      (Msg.Http_reply
         { epoch = model.Model.epoch;
           reply = Msg.Reply_machine_screen (original_view.subscription, result) })
  in
  let picture rgba = Ok { Masc_tui_term.Png_decode.width = 1; height = 1; rgba = Bytes.of_string rgba } in
  let shown model =
    match Model.active_machine_view model with
    | Some { screen = Runtime_state.Screen_shown { rgba; _ }; _ } -> Some (Bytes.to_string rgba)
    | Some _ | None -> None
  in
  let first, first_reads =
    publish_with_cmds ~epoch:opened.epoch ~subscription:original_view.subscription opened (image 1)
  in
  let latest, second_reads =
    publish_with_cmds ~epoch:first.epoch ~subscription:original_view.subscription first (image 2)
  in
  Alcotest.(check (pair int int)) "a frame starts one screen read; a frame during it waits" (1, 0)
    (screen_reads first_reads, screen_reads second_reads);
  Alcotest.(check (option int)) "successive publications replace the currently viewed frame" (Some 2)
    (match Model.active_machine_view latest with
    | Some { publication = Some (Wire_machine_stream.Frame { change_count; _ }); _ } ->
        Some change_count
    | Some _ | None -> None);
  let drawn, again = screen_reply latest (picture "\255\000\000\255") in
  Alcotest.(check (pair (option string) int)) "the answer is drawn and the waiting frame is read next"
    (Some "\255\000\000\255", 1) (shown drawn, screen_reads again);
  let redrawn, settled = screen_reply drawn (picture "\000\255\000\255") in
  Alcotest.(check (pair (option string) int)) "the last read replaces the picture and starts no other"
    (Some "\000\255\000\255", 0) (shown redrawn, screen_reads settled);
  let reading, _ = publish_with_cmds ~epoch:redrawn.epoch ~subscription:original_view.subscription redrawn (image 3) in
  let failed, _ = screen_reply reading (Error (Msg.Decode_error "not a PNG")) in
  Alcotest.(check bool) "a failed read is shown as a failure" true
    (match Model.active_machine_view failed with
    | Some { screen = Runtime_state.Screen_failed _; screen_read = Runtime_state.Screen_idle; _ } -> true
    | Some _ | None -> false);
  let stopped = receive (fst (publish_with_cmds ~epoch:redrawn.epoch
    ~subscription:original_view.subscription redrawn (image 4))) Wire_machine_stream.No_machine in
  let late, late_reads = screen_reply stopped (picture "\255\000\000\255") in
  Alcotest.(check (pair (option string) int)) "a picture read before the machine stopped is not drawn"
    (None, 0) (shown late, screen_reads late_reads);
  let unavailable = receive latest Wire_machine_stream.Unavailable in
  Alcotest.(check bool) "unavailable clears the previously visible frame" true
    (match Model.active_machine_view unavailable with
    | Some { publication = Some Wire_machine_stream.Unavailable; _ } -> true
    | Some _ | None -> false);
  let refuse status model =
    Update.step ~now:t0 model
      (Msg.Sse_freshness
         {
           epoch = model.Model.epoch;
           stream = Subscriptions.Stream_machine original_view.subscription;
           freshness =
             Health.Reconnecting
               { last_live_ns = None; attempt = 1; reason = Health.Http_status status };
         })
  in
  let sent_auth_probe =
    has_cmd (function Cmd.Http_get { req = Cmd.Get_auth_whoami; _ } -> true | _ -> false)
  in
  List.iter
    (fun status ->
      let denied, recheck = refuse status latest in
      Alcotest.(check bool)
        (Printf.sprintf "machine %d leaves the session to the canonical auth probe" status)
        true
        (Rbac.equal_auth_session latest.auth_session denied.auth_session
         && sent_auth_probe recheck);
      Alcotest.(check bool)
        (Printf.sprintf "machine %d clears the visible frame" status)
        true
        (match Model.active_machine_view denied with
        | Some { publication = Some Wire_machine_stream.Unavailable; _ } -> true
        | Some _ | None -> false))
    [ 401; 403 ];
  let scope_refused, scope_cmds = refuse 409 latest in
  Alcotest.(check bool) "machine instance refusal is local to the stream" true
    (Rbac.equal_auth_session latest.auth_session scope_refused.auth_session
     && not (sent_auth_probe scope_cmds)
     && match Model.active_machine_view scope_refused with
        | Some { publication = Some Wire_machine_stream.Unavailable; _ } -> true
        | Some _ | None -> false);
  let after_demotion, demotion_cmds =
    Update.step ~now:t0 latest
      (Msg.Http_reply
         {
           epoch = latest.epoch;
           reply =
             Msg.Reply_auth_whoami
               (Ok (viewer_identity ~role:Rbac.Worker));
         })
  in
  Alcotest.(check bool) "a new auth epoch closes the previous machine subscription"
    true
    (Rbac.is_allowed after_demotion.auth_session Rbac.Machine_play
     && Option.is_none after_demotion.runtime.machine_view
     && has_cmd
          (function
            | Cmd.Sync_streams { epoch; streams } ->
                Epoch.equal epoch after_demotion.epoch
                && Subscriptions.equal_plan streams
                     [ Subscriptions.Stream_observer; Subscriptions.Stream_fleet ]
            | _ -> false)
          demotion_cmds);
  let closed, unsubscribe = step latest (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Escape unsubscribes and keeps the selected add-on" true
    (Option.is_none (Model.active_machine_view closed)
     && Int.equal closed.runtime.addon_selected_index m_ab_base.runtime.addon_selected_index
     && has_cmd
          (function
            | Cmd.Sync_streams { streams; _ } ->
                Subscriptions.equal_plan
                  [Subscriptions.Stream_observer; Subscriptions.Stream_fleet] streams
            | _ -> false)
          unsubscribe);
  let reopened, _ = step closed (mk_key Keymap.Input.Enter) in
  let delayed = receive reopened (image 3) in
  Alcotest.(check bool) "reopening a machine rejects queued frames from its closed subscription" true
    (match Model.active_machine_view delayed with
    | Some { publication = None; _ } -> true
    | Some _ | None -> false);
  let delayed_denial, stale_recheck = refuse 401 reopened in
  Alcotest.(check bool) "a closed machine subscription cannot invalidate the reopened view"
    true
    (Rbac.equal_auth_session reopened.auth_session delayed_denial.auth_session
     && not (sent_auth_probe stale_recheck)
     && match Model.active_machine_view delayed_denial with
        | Some { publication = None; _ } -> true
        | Some _ | None -> false);
  let unfocused, _ =
    Nav_enter.dive_selected
      { m_ab_base with nav = { m_ab_base.nav with filter_focused = true } }
  in
  Alcotest.(check bool) "Enter's action requires focus on the Addons pane" true
    (Option.is_none (machine_for unfocused));
  let msx_addons =
    {
      many_addons with
      instances =
        List.map
          (fun (addon : Wire_lane_addons.addon_instance) ->
            if String.equal addon.addon_id "dos-machine" then { addon with addon_id = "msx-machine" }
            else addon)
          many_addons.instances;
    }
  in
  let msx_base = { m_ab_base with runtime = Runtime_addons_store.apply_lane_addons ~observed_at:t0 msx_addons m_ab_base.runtime } in
  let _, msx_subscribe = step msx_base (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Enter uses the same subscription for the selected live MSX source" true
    (requests_machine ~epoch:msx_base.epoch ~source:Wire_machine_stream.Msx msx_subscribe);
  let music_row : Wire_lane_addons.addon_instance =
    { (List.hd many_addons.instances) with addon_id = "music-studio";
      config_declaration_id = Some "music-studio" } in
  let music_model row =
    { m_ab_base with runtime = Runtime_addons_store.apply_lane_addons ~observed_at:t0
        { many_addons with instances = [row] } m_ab_base.runtime } in
  let opens_studio m =
    let _, cmds = step m (mk_key Keymap.Input.Enter) in
    has_cmd (function Cmd.Open_terminal_program (Cmd.Music_lane id) ->
      String.equal id music_row.instance_id | _ -> false) cmds in
  let studio = music_model music_row in
  Alcotest.(check bool) "Enter opens the selected declared Music Studio" true (opens_studio studio);
  Alcotest.(check bool) "Retained Music Studio cannot launch" false
    (opens_studio (music_model { music_row with runtime_presence = Wire_lane_addons.Addon_retained }));
  Alcotest.(check bool) "An unrelated manual attachment cannot open the editor" false
    (opens_studio (music_model { music_row with config_declaration_id = None }));
  Alcotest.(check bool) "Worker cannot enter the operator's Studio" false
    (opens_studio { studio with auth_session = Rbac.worker_session });
  let retained_addons =
    {
      many_addons with
      instances =
        List.map
          (fun (addon : Wire_lane_addons.addon_instance) ->
            if String.equal addon.addon_id "dos-machine" then
              { addon with runtime_presence = Wire_lane_addons.Addon_retained }
            else addon)
          many_addons.instances;
    }
  in
  Alcotest.(check bool) "Enter leaves a retained DOS screen closed" false
    (enter_opens_dos_screen
       {
         m_ab_base with
         runtime =
           Runtime_addons_store.apply_lane_addons ~observed_at:t0 retained_addons
             m_ab_base.runtime;
       });
  let m_ab_catalog, _ = step m_ab_base (char_key "p") in
  Alcotest.(check bool) "Enter leaves the DOS screen closed in the package catalog" false
    (enter_opens_dos_screen m_ab_catalog);
  let m_ab_l_end, _ = step m_ab_base (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "Enter leaves other add-ons alone" false
    (enter_opens_dos_screen m_ab_l_end);
  Alcotest.(check int) "AddonsBrowser Left End selects last addon (29)" 29
    m_ab_l_end.runtime.addon_selected_index;
  Alcotest.(check bool) "AddonsBrowser Left End scrolls addon_scroll_offset > 0"
    true (m_ab_l_end.runtime.addon_scroll_offset > 0);
  let m_ab_cl =
    { m_ab_base with nav = { m_ab_base.nav with pane_index = 1 };
      runtime = Runtime_addons_store.set_view Browser m_ab_base.runtime }
  in
  Alcotest.(check bool) "Enter leaves the DOS screen closed in the browser pane" false
    (enter_opens_dos_screen m_ab_cl);
  let m_ab_cl_end, _ = step m_ab_cl (mk_key Keymap.Input.End) in
  Alcotest.(check int) "AddonsBrowser Right Clients End selects last client (29)"
    29 m_ab_cl_end.runtime.browser_client_selected_index;
  Alcotest.(check bool)
    "AddonsBrowser Right Clients End scrolls browser_client_scroll_offset > 15 (exact clients_h)"
    true (m_ab_cl_end.runtime.browser_client_scroll_offset > 15);
  let m_ab_tb =
    {
      m_ab_cl with
      runtime = Runtime_browser_store.toggle_browser_right_focus m_ab_cl.runtime;
    }
  in
  let m_ab_tb_end, _ = step m_ab_tb (mk_key Keymap.Input.End) in
  Alcotest.(check int) "AddonsBrowser Right Tabs End selects last tab (24)" 24
    m_ab_tb_end.runtime.browser_tab_selected_index;
  Alcotest.(check bool)
    "AddonsBrowser Right Tabs End scrolls browser_tab_scroll_offset > 10"
    true (m_ab_tb_end.runtime.browser_tab_scroll_offset > 10);
  (* Compact short viewport clamp check: must never overflow or raise *)
  let m_ab_short =
    {
      m_ab_cl with
      viewport = { cols = 72; rows = 16 };
      breakpoint = Model.Compact;
    }
  in
  ignore (render_full ~model:m_ab_short);
  (* 10-wave1-b. Infra > Activity & Logs pane 1 Entry_event multi-line wrap parity *)
  let evt_long_detail =
    (List.init 35 (fun i ->
         Printf.sprintf "line-%02d: longtoken_without_spaces_%s" i
           (String.make 45 'x'))
     |> String.concat "\n")
    ^ "\nEVT_BOTTOM_SENTINEL"
  in
  let m_evt_det =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 1 };
      infra =
        Infra_store.empty
        |> Infra_store.set_tab Nav.Infra_activity_logs
        |> Infra_store.push_activity
             {
               Infra_store.at_unix = 1795400000.0;
               kind = Infra_store.Activity_tool_call;
               keeper = Some "alpha";
               summary = "Summary line 1\nSummary line 2";
               detail = Some evt_long_detail;
             };
    }
  in
  assert_scroll_exact ~label:"Infra/Logs pane 1 Entry_event"
    ~get_off:(fun m -> m.infra.detail_scroll_offset)
    m_evt_det;
  (* 10-wave1-c. Media_viewer overlay scroll bounds & bottom render *)
  let mv_preview =
    (List.init 24 (fun i -> Printf.sprintf "<p>Media preview line %02d</p>" i)
     |> String.concat "\n")
    ^ "\n<p>MEDIA_BOTTOM_SENTINEL</p>"
  in
  let mv_art : Wire_artifacts.artifact_entry =
    {
      id = "artifact-mv01";
      revision = 1;
      title = "Media Scroll Test";
      summary = "Media scroll fixture";
      author = "alpha";
      created_at_unix = 1795254000.0;
      body =
        {
          sha256 = "sha-mv-01";
          bytes = String.length mv_preview;
          mime = "text/html";
        };
    }
  in
  let mv_detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = mv_art;
      content = mv_preview;
      revisions = [];
      sharing = Some { access = Wire_artifacts.Private; version = 0 };
    }
  in
  let m_mv =
    {
      base with
      nav = { base.nav with overlay = Some (Nav.System_gate Nav.Media_viewer) };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ mv_art ]
        |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 mv_detail;
    }
  in
  assert_scroll_exact ~label:"Overlay/Media_viewer"
    ~get_off:(fun m -> m.knowledge.detail_scroll_offset)
    m_mv;
  let m_mv_end, _ = step m_mv (mk_key Keymap.Input.End) in
  let m_mv_home, _ = step m_mv_end (mk_key Keymap.Input.Home) in
  Alcotest.(check int) "Overlay/Media_viewer Home resets detail_scroll_offset to 0"
    0 m_mv_home.knowledge.detail_scroll_offset;
  (* 10c. Keeper_work_candle with Done & Cancelled tasks (matches Wire_tasks.assignee) *)
  let done_and_cancel_tasks =
    List.init 25 (fun i ->
        {
          (mk_task
             ~id:(Printf.sprintf "done-t-%02d" i)
             ~title:(Printf.sprintf "Done task %02d" i)
             ~goal_id:(Some "goal-1"))
          with
          status =
            if i mod 2 = 0 then
              Wire_tasks.Done
                {
                  assignee = "alpha";
                  completed_at = "2026-11-22T02:00:00Z";
                  notes = None;
                }
            else
              Wire_tasks.Cancelled
                {
                  cancelled_by = "alpha";
                  cancelled_at = "2026-11-22T02:00:00Z";
                  reason = Some "superseded";
                };
        })
  in
  let m_kwc_dc =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      work =
        base.work
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:(Work_store.goals base.work) ~tasks:done_and_cancel_tasks)
        |> Work_store.apply_schedules ~observed_at:t0
             (List.init 10 (fun i ->
                  mk_schedule
                    ~id:(Printf.sprintf "dc-s-%02d" i)
                    ~name:(Printf.sprintf "dc-sched-%02d" i)
                    ~keeper:"alpha")
             , None);
      knowledge =
        Knowledge_board_store.apply_board ~observed_at:t0
          {
            posts =
              List.init 8 (fun i ->
                  mk_post
                    ~id:(Printf.sprintf "dc-p-%02d" i)
                    ~title:
                      (if i = 7 then "CANDLE_LAST_POST"
                       else Printf.sprintf "Candle post %02d" i)
                    ~author:"alpha" ~signal:true);
            has_more = false;
            unreadable_sources = [];
          }
          base.knowledge;
    }
  in
  assert_scroll_exact ~label:"Keeper_work_candle (Done + Cancelled tasks)"
    ~get_off:(fun m -> m.nav.keeper_detail_scroll_offset)
    m_kwc_dc;
  (* 10d. 3 Knowledge > Board pane 1 (wrapped long post body, Fixed 1 + 0.48/0.54) *)
  let long_board_post =
    {
      (mk_post ~id:"post-long" ~title:"Long Wrapped Post" ~author:"alpha"
         ~signal:true)
      with
      body =
        (List.init 45 (fun i ->
             Printf.sprintf
               "Paragraph %02d with enough prose text to wrap cleanly inside \
                the 52%% board detail pane width."
               i)
         |> String.concat "\n\n")
        ^ "\n\nBOARD_LAST_SENTINEL";
    }
  in
  let m_board_p1 =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_board
        |> Knowledge_board_store.apply_board ~observed_at:t0
             {
               posts = [ long_board_post ];
               has_more = false;
               unreadable_sources = [];
             };
    }
  in
  assert_scroll_exact ~label:"Knowledge > Board pane 1 (wrapped post)"
    ~get_off:(fun m -> m.knowledge.detail_scroll_offset)
    m_board_p1;
  (* 10e. 3 Knowledge > Memory pane 1 & pinned Window_revs with World_diff (unconditional 2-row heat bar).
     The World pane opens on the list of statements; [cycle_world_chart]
     switches the fixture to the chart and change rows this section scrolls. *)
  let world_diff_40 =
    Diff_fixture.world_diff ~total_claims_now:40
      ~retrieval_heat:(Diff_fixture.heat ~total_events:0 0)
      (List.init 40 (fun i ->
           Wire_memory_diff.Claim_changed
             (Diff_fixture.claim_change ~seq:(i + 1) ~kind:Claim_added
                ~id:(Printf.sprintf "wf-%02d" i)
                (Printf.sprintf "WORLD_CLAIM_%02d" i))))
  in
  let m_mem_world =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.set_memory_diff ~keeper:None
             ~window:Knowledge_state.Window_24h
             (Observed.known ~observed_at:t0 world_diff_40)
        |> Knowledge_memory_store.cycle_world_chart;
    }
  in
  assert_scroll_exact ~label:"Knowledge > Memory pane 1 (World_diff)"
    ~get_off:(fun m -> m.knowledge.diff_scroll_offset)
    m_mem_world;
  (* Pinned Window_revs slot on zoomed Knowledge > Memory pane 1 *)
  let m_mem_pin_z =
    {
      m_mem_world with
      nav = { m_mem_world.nav with zoomed = true; pane_index = 0 };
      knowledge =
        m_mem_world.knowledge
        |> Knowledge_memory_store.pin_memory_diff_revs ~keeper:None ~from_rev:1
             ~to_rev:40
        |> Knowledge_memory_store.set_memory_diff ~keeper:None
             ~window:(Knowledge_state.Window_revs { from_rev = 1; to_rev = 40 })
             (Observed.known ~observed_at:t0 world_diff_40);
    }
  in
  assert_scroll_exact ~label:"Knowledge > Memory (Window_revs pinned + zoomed)"
    ~get_off:(fun m -> m.knowledge.diff_scroll_offset)
    m_mem_pin_z;
  (* 10f. 6 Infra > Sandboxes pane 1 (microVM + 35 logs), Logs pane 1 (long wrapped msg + 30-key JSON), Repos pane 1 (with sel_repo link_rect) *)
  let sb_35_logs =
    List.init 35 (fun i : Wire_infra.system_log_entry ->
        {
          seq = i + 1;
          ts = Printf.sprintf "2026-11-22T10:%02d:00Z" (i mod 60);
          level = Wire_infra.Log_info;
          source = "sandbox";
          module_name = "alpha";
          message = Printf.sprintf "SB_LOG_SENT_%02d" i;
          keeper = Some "alpha";
          turn_id = None;
          category = None;
          details = `Assoc [];
        })
  in
  let m_sb_p1 =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 1 };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_sandboxes
        |> Infra_store.apply_log_snapshot sb_35_logs;
    }
  in
  assert_scroll_exact ~label:"Infra > Sandboxes pane 1 (microVM + 35 logs)"
    ~get_off:(fun m -> m.infra.detail_scroll_offset)
    m_sb_p1;
  let rich_log_entry : Wire_infra.system_log_entry =
    {
      seq = 1;
      ts = "2026-11-22T10:00:00Z";
      level = Wire_infra.Log_warn;
      source = "server";
      module_name = "http";
      message =
        String.concat " "
          (List.init 30 (fun i -> Printf.sprintf "wrapped_token_%02d" i));
      keeper = Some "alpha";
      turn_id = None;
      category = None;
      details =
        `Assoc
          (List.init 30 (fun i ->
               ( Printf.sprintf "k_%02d" i
               , `String (Printf.sprintf "LOG_JSON_BOTTOM_%02d" i) )));
    }
  in
  let m_logs_p1 =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 1 };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_activity_logs
        |> Infra_store.apply_log_snapshot [ rich_log_entry ];
    }
  in
  assert_scroll_exact ~label:"Infra > Logs pane 1 (wrapped msg + 30-key JSON)"
    ~get_off:(fun m -> m.infra.detail_scroll_offset)
    m_logs_p1;
  let big_repo_body =
    List.init 45 (fun i -> Printf.sprintf "let repo_line_%02d = %d" i i)
    |> String.concat "\n"
  in
  let m_repos_p1 =
    let activity : Wire_infra.repository_activity =
      {
        window_hours = 24.0;
        changes =
          [
            {
              path = "lib/masc_tui/store/update_nav.ml";
              keeper = "alpha";
              turn_ref = None;
              change = Wire_infra.Change_write { content = big_repo_body };
              line_evidence = None;
              succeeded = true;
            };
          ];
        incomplete = 0;
        unattributed = 0;
      }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 2 };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_repos_changes
        |> Infra_store.apply_repo_activity ~repo_id:"repo-masc" ~observed_at:t0
             activity;
    }
  in
  assert_scroll_exact ~label:"Infra > Repos pane 2 (with sel_repo link row)"
    ~get_off:(fun m -> m.infra.diff_scroll_offset)
    m_repos_p1;
  (* 10g. 2 Work > Pipeline pane 2 (long Markdown + rejected completion_contract) *)
  let long_pipe_goal =
    {
      (mk_goal ~id:"goal-1" ~title:"Long Pipeline Goal"
         ~phase:Wire_goals.Executing)
      with
      measure =
        (List.init 35 (fun i -> Printf.sprintf "- Measure requirement %02d" i)
         |> String.concat "\n")
        ^ "\n- PIPE_MD_BOTTOM_34";
      procedure = "Verify bottom sentinel";
    }
  in
  let rejected_contract_verif : Wire_verification.verification_request =
    {
      (mk_verif ~req_id:"verif-1" ~task_id:"task-1" ~title:"Contract Check")
      with
      completion_contract =
        List.init 18 (fun i -> Printf.sprintf "CONTRACT_ITEM_%02d" i);
      required_artifacts = Ok [ "art-1.log"; "art-2.log" ];
      submitted_evidence = Wire_verification.Submitted [ "ev-1.log" ];
      review_observation =
        Some
          {
            state = Wire_verification.Review_rejected;
            actor = "verifier";
            detail = "Missing required contract items";
          };
    }
  in
  let m_pipe_p2 =
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 2 };
      work =
        base.work
        |> Work_store.set_tab Nav.Work_pipeline
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[ long_pipe_goal ] ~tasks:(Work_store.tasks base.work))
        |> Work_store.apply_verifications ~observed_at:t0
             [ rejected_contract_verif ];
    }
  in
  assert_scroll_exact ~label:"Work > Pipeline pane 2 (long Markdown + contract diff)"
    ~get_off:(fun m -> m.work.detail_scroll_offset)
    m_pipe_p2;
  let m_pipe_contract_only =
    let short_goal =
      {
        long_pipe_goal with
        measure = "Short measure";
        procedure = "Short procedure";
      }
    in
    {
      m_pipe_p2 with
      work =
        m_pipe_p2.work
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[ short_goal ] ~tasks:(Work_store.tasks base.work));
    }
  in
  assert_scroll_exact ~label:"Work > Pipeline pane 2 (completion_contract diff)"
    ~get_off:(fun m -> m.work.detail_scroll_offset)
    m_pipe_contract_only;
  (* 10h. 2 Work > Inbox pane 1: ALL 4 scrollable payloads (Tool_approval, Gate, Ask, Goal_confirmation) *)
  let mk_inbox_model payload =
    let entry : Attention.entry =
      {
        id = "inbox-test";
        kind =
          Health.Held_tool_approval
            { request_id = "req-1"; keeper = "alpha"; tool = "bash" };
        title = "Inbox Scroll Test";
        summary = "Testing band-subtracted scroll bounds";
        keeper = Some "alpha";
        created_at_unix = Some 1700000000.0;
        payload;
      }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 1 };
      work = Work_store.set_tab Nav.Work_inbox base.work;
      attention = { base.attention with items = [ entry ]; triage_index = 0 };
    }
  in
  let ta_json =
    `Assoc
      (List.init 30 (fun i ->
           ( Printf.sprintf "arg_%02d" i
           , `String (Printf.sprintf "TA_ARG_BOTTOM_%02d" i) )))
    |> Yojson.Safe.to_string
  in
  assert_scroll_exact ~label:"Work > Inbox pane 1 (Payload_tool_approval)"
    ~get_off:(fun m -> m.work.detail_scroll_offset)
    (mk_inbox_model
       (Attention.Payload_tool_approval
          {
            approval_id = "appr-big";
            tool_call_id = "tc-big";
            keeper = "alpha";
            tool = "bash";
            args_preview = ta_json;
            question = "Approve command?";
            because = Some "testing";
            asked_at = 1700000000.0;
            timeout_sec = Some 300.0;
            viewer_can_answer = true;
          }));
  let gate_json =
    `Assoc
      (List.init 32 (fun i ->
           ( Printf.sprintf "in_%02d" i
           , `String (Printf.sprintf "GATE_IN_BOTTOM_%02d" i) )))
    |> Yojson.Safe.to_string
  in
  assert_scroll_exact ~label:"Work > Inbox pane 1 (Payload_gate)"
    ~get_off:(fun m -> m.work.detail_scroll_offset)
    (mk_inbox_model
       (Attention.Payload_gate
          {
            id = "gate-big";
            keeper = "alpha";
            tool_name = "deploy";
            input_json = gate_json;
            decision_route = Some Dashboard_gate;
            waiting_s = Some 5.0;
            phase = "pending";
          }));
  assert_scroll_exact ~label:"Work > Inbox pane 1 (Payload_ask)"
    ~get_off:(fun m -> m.work.detail_scroll_offset)
    (mk_inbox_model
       (Attention.Payload_ask
          {
            ask_id = "ask-big";
            keeper = "alpha";
            asked_at = 1700000000.0;
            context = Some "Context header";
            questions =
              [
                {
                  question_id = "q-big";
                  header = "Long Ask";
                  prompt =
                    (List.init 35 (fun i -> Printf.sprintf "- Ask line %02d" i)
                     |> String.concat "\n")
                    ^ "\n- ASK_BOTTOM_34";
                  mode = Wire_approvals.Ask_single;
                  allow_free_text = false;
                  free_text_hint = None;
                  choices =
                    [ { choice_id = "ok"; label = "OK"; description = None } ];
                };
              ];
            resolution = Wire_approvals.Ask_open;
            viewer_can_answer = true;
          }));
  assert_scroll_exact ~label:"Work > Inbox pane 1 (Payload_goal_confirmation)"
    ~get_off:(fun m -> m.work.detail_scroll_offset)
    (mk_inbox_model
       (Attention.Payload_goal_confirmation
          {
            (mk_goal ~id:"goal-conf" ~title:"Confirm Me"
               ~phase:Wire_goals.Awaiting_confirmation)
            with
            measure = "Measure";
            procedure =
              (List.init 35 (fun i -> Printf.sprintf "- Conf step %02d" i)
               |> String.concat "\n")
              ^ "\n- CONF_BOTTOM_34";
          }));
  (* 10i. Help (?) on short terminals 100x28 & 80x24 (overlay_rect.h = rows - 2 -> modal_h = rows - 4) *)
  let m_help_28 =
    let m0 = populated_model ~cols:100 ~rows:28 ~lang:Say.Lang_en () in
    { m0 with nav = { m0.nav with overlay = Some Nav.Help } }
  in
  let m_help_end, _ = step m_help_28 (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "Help (100x28) End scrolls > 0" true
    (m_help_end.nav.help_scroll_offset > 0);
  let m_help_dn, _ = step m_help_end (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Help (100x28) Down at End clamps"
    m_help_end.nav.help_scroll_offset m_help_dn.nav.help_scroll_offset;
  let m_help_up, _ = step m_help_end (mk_key Keymap.Input.Up) in
  Alcotest.(check int) "Help (100x28) Up from End decrements by 1"
    (m_help_end.nav.help_scroll_offset - 1) m_help_up.nav.help_scroll_offset;
  (* 10j. Queue_context (Ctrl+T) at rows=24 for BOTH Drawer_queue and Drawer_schedules *)
  let m_q24 =
    let m0 = populated_model ~cols:100 ~rows:24 ~lang:Say.Lang_en () in
    let drafts =
      let rec add_tx i d =
        if i >= 25 then d
        else
          let d_text =
            Drafts.set_current_text (Printf.sprintf "TX_QUEUE_%02d" i) d
          in
          let d' =
            match
              Drafts.enqueue_submission ~now:t0 ~keeper:"alpha"
                ~mode:Drafts.Mode_follow_up d_text
            with
            | Some (d_next, _) -> d_next
            | None -> d_text
          in
          add_tx (i + 1) d'
      in
      add_tx 0 (Drafts.set_active_keeper "alpha" m0.drafts)
    in
    {
      m0 with
      drafts;
      work =
        Work_store.apply_schedules ~observed_at:t0 (many_scheds, None) m0.work;
      nav = { m0.nav with overlay = Some (Nav.Queue_context Nav.Drawer_queue) };
    }
  in
  assert_scroll_exact ~label:"Queue_context Drawer_queue (rows=24)"
    ~get_off:(fun m -> m.nav.queue_scroll_offset)
    m_q24;
  let m_q24_sched =
    {
      m_q24 with
      nav =
        { m_q24.nav with overlay = Some (Nav.Queue_context Nav.Drawer_schedules) };
    }
  in
  assert_scroll_exact ~label:"Queue_context Drawer_schedules (rows=24)"
    ~get_off:(fun m -> m.nav.queue_scroll_offset)
    m_q24_sched;
  (* 10k. Incidents detail J/K with compact 1-line embedded JSON (flattens to 30+ lines!) *)
  let compact_inc_json =
    "payload "
    ^ (`Assoc
         (List.init 28 (fun i ->
              ( Printf.sprintf "k%02d" i
              , `String (Printf.sprintf "INC_JSON_LAST_%02d" i) )))
       |> Yojson.Safe.to_string)
  in
  let m_inc_json =
    let inc, _ =
      Incidents.push ~occurred_at_unix:1700000000.0
        ~source:Health.Source_client_http
        ~summary:(Say.make ~ko:"컴팩트 JSON" ~en:"compact json")
        ~detail:compact_inc_json ~status:Health.Resolved base.incidents
    in
    {
      base with
      incidents = inc;
      nav = { base.nav with overlay = Some Nav.Incidents };
    }
  in
  let m_inc_json_bot =
    List.init 40 (fun _ -> char_key ~shift:true "J")
    |> step_keys m_inc_json |> fst
  in
  Alcotest.(check bool) "Incidents Shift+J scrolls compact 1-line JSON > 0" true
    (m_inc_json_bot.incidents.detail_scroll_offset > 0);
  let m_inc_json_k, _ = step m_inc_json_bot (char_key ~shift:true "K") in
  Alcotest.(check int)
    "Incidents Shift+K from bottom immediately decrements by 1"
    (m_inc_json_bot.incidents.detail_scroll_offset - 1)
    m_inc_json_k.incidents.detail_scroll_offset;
  (* 10l. Populated long fixtures for ALL 9 non-chat Dives (bottom-row rendered + zero sticky Up!) *)
  let long_comments =
    List.init 45 (fun i : Wire_board.board_comment ->
        let body =
          if i = 0 then
            (List.init 45 (fun j ->
                 Printf.sprintf "Comment paragraph %02d with verification detail" j)
             |> String.concat "\n\n")
            ^ "\n\nTHREAD_COMMENT_BOTTOM_44"
          else Printf.sprintf "Comment number %02d with verification detail" i
        in
        {
          id = Printf.sprintf "c-%02d" i;
          parent_id = None;
          author_karma = Observed.unreported;
          audience_label = None;
          author = "alpha";
          body;
          created_at_unix = 1700000100.0 +. float_of_int i;
          score = 1;
          attachments = [];
        })
  in
  let post1 =
    let base_post =
      match Knowledge_board_store.selected_post base.knowledge with
      | Some p -> p
      | None -> mk_post ~id:"post-1" ~title:"Post 1" ~author:"alpha" ~signal:true
    in
    let body =
      (List.init 45 (fun i ->
           Printf.sprintf "Post paragraph %02d with verification detail" i)
       |> String.concat "\n\n")
      ^ "\n\nTHREAD_POST_BOTTOM_44"
    in
    { base_post with body }
  in
  let dive_tasks =
    List.init 35 (fun i ->
        {
          (mk_task
             ~id:(Printf.sprintf "task-%02d" (i + 1))
             ~title:(Printf.sprintf "GD_TASK_%02d" i)
             ~goal_id:(Some "goal-1"))
          with
          description =
            Some
              ((List.init 40 (fun j -> Printf.sprintf "- Desc line %02d" j)
                |> String.concat "\n")
               ^ "\n- TD_DESC_39");
        })
  in
  let dive_verif : Wire_verification.verification_request =
    {
      (mk_verif ~req_id:"verif-1" ~task_id:"task-01" ~title:"GD_TASK_00")
      with
      completion_contract =
        List.init 25 (fun i -> Printf.sprintf "VD_CONTRACT_%02d" i);
      required_artifacts =
        Ok (List.init 15 (fun i -> Printf.sprintf "vd-art-%02d.log" i));
      submitted_evidence = Wire_verification.Submitted [ "vd-art-00.log" ];
      review_observation =
        Some
          {
            state = Wire_verification.Review_rejected;
            actor = "verifier";
            detail = "Missing artifacts";
          };
    }
  in
  let dive_logs =
    List.init 45 (fun i : Wire_infra.system_log_entry ->
        {
          seq = i + 1;
          ts = Printf.sprintf "2026-11-22T11:%02d:00Z" (i mod 60);
          level = Wire_infra.Log_info;
          source = "server";
          module_name = "alpha";
          message = Printf.sprintf "DIVE_LOG_%02d" i;
          keeper = if i = 0 then None else Some "alpha";
          turn_id = None;
          category = None;
          details = `Assoc [];
        })
  in
  let dive_inc, _ =
    Incidents.push ~occurred_at_unix:1700000000.0
      ~source:(Health.Source_keeper "alpha")
      ~summary:(Say.make ~ko:"모듈 로그 매칭" ~en:"module log match")
      ~detail:"short incident detail" ~status:Health.Resolved base.incidents
  in
  let m_dives_base =
    {
      base with
      work =
        base.work
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[ long_pipe_goal ] ~tasks:dive_tasks)
        |> Work_store.apply_verifications ~observed_at:t0 [ dive_verif ];
      knowledge =
        base.knowledge
        |> Knowledge_board_store.apply_thread ~observed_at:t0 (post1, long_comments)
        |> Knowledge_documents_store.set_wiki_page ~slug:long_wiki_toc.slug
             (Observed.known ~observed_at:t0 long_wiki_toc)
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 many_artifacts
        |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0
             first_art_detail;
      infra = Infra_store.apply_log_snapshot dive_logs base.infra;
      incidents = dive_inc;
    }
  in
  let dives_to_scroll =
    let insp_off (m : Model.t) = m.nav.inspector_scroll_offset in
    [
      ( "Verification_inspector"
      , Nav.Verification_inspector "verif-1"
      , insp_off );
    ]
  in
  List.iter
    (fun (dname, insp, get_off) ->
      let md0 =
        { m_dives_base with nav = { m_dives_base.nav with inspector = Some insp } }
      in
      assert_scroll_exact ~label:dname ~get_off md0)
    dives_to_scroll;
  let m_work_goal_z, _ =
    Nav_jump.jump_to_goal ~zoomed:true m_dives_base "goal-1"
  in
  assert_scroll_exact ~label:"Work > Goals zoomed (Linked Tasks)"
    ~get_off:(fun (m : Model.t) -> m.work.goal_dive_task_index)
    m_work_goal_z;
  let m_work_task_z, _ =
    Nav_jump.jump_to_task ~zoomed:true m_dives_base "task-01"
  in
  assert_scroll_exact ~label:"Work > Tasks zoomed (Description)"
    ~get_off:(fun (m : Model.t) -> m.work.task_dive_desc_scroll)
    m_work_task_z;
  let m_know_board_z =
    let board_with_long_post1 =
      match Observed.to_option m_dives_base.knowledge.board with
      | Some feed ->
          let posts =
            List.map
              (fun (p : Wire_board.board_post) ->
                if String.equal p.id "post-1" then post1 else p)
              feed.posts
          in
          Knowledge_board_store.apply_board ~observed_at:t0 { feed with posts }
            m_dives_base.knowledge
      | None -> m_dives_base.knowledge
    in
    {
      m_dives_base with
      nav =
        {
          m_dives_base.nav with
          workspace = Nav.Knowledge;
          zoomed = true;
          pane_index = 0;
        };
      knowledge =
        board_with_long_post1
        |> Knowledge_board_store.select_post_by_id ~read:(Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0) ~post_id:"post-1"
        |> Knowledge_board_store.apply_thread ~observed_at:t0 (post1, long_comments);
    }
  in
  let m_know_board_post_only =
    {
      m_know_board_z with
      knowledge =
        Knowledge_board_store.apply_thread ~observed_at:t0 (post1, [])
          m_know_board_z.knowledge;
    }
  in
  assert_scroll_exact ~label:"Knowledge > Board zoomed (Post view)"
    ~get_off:(fun (m : Model.t) -> m.knowledge.detail_scroll_offset)
    m_know_board_post_only;
  let m_thread_comments, _ = step m_know_board_z (char_key "v") in
  assert_scroll_exact ~label:"Knowledge > Board zoomed (Comments view via [v])"
    ~get_off:(fun (m : Model.t) -> m.knowledge.thread_comment_scroll)
    m_thread_comments;
  let m_know_wiki_z =
    {
      m_dives_base with
      nav =
        {
          m_dives_base.nav with
          workspace = Nav.Knowledge;
          zoomed = true;
          pane_index = 0;
        };
      knowledge =
        Knowledge_documents_store.select_wiki_slug ~slug:"arch-overview"
          m_dives_base.knowledge;
    }
  in
  assert_scroll_exact ~label:"Knowledge > Wiki zoomed (66/34 Links+Lint)"
    ~get_off:(fun (m : Model.t) -> m.knowledge.detail_scroll_offset)
    m_know_wiki_z;
  let m_know_art_z =
    {
      m_dives_base with
      nav =
        {
          m_dives_base.nav with
          workspace = Nav.Knowledge;
          zoomed = true;
          pane_index = 0;
        };
      knowledge =
        Knowledge_documents_store.select_artifact_by_id
          ~id_or_sha:(List.hd many_artifacts).id m_dives_base.knowledge;
    }
  in
  assert_scroll_exact ~label:"Knowledge > Artifacts zoomed (Published fallback)"
    ~get_off:(fun (m : Model.t) -> m.knowledge.detail_scroll_offset)
    m_know_art_z;
  let m_inc_zoomed =
    {
      m_dives_base with
      nav = { m_dives_base.nav with overlay = Some Nav.Incidents };
      incidents = Incidents.set_zoomed true m_dives_base.incidents;
    }
  in
  assert_scroll_exact ~label:"Zoomed Incidents overlay + related logs"
    ~get_off:(fun m -> m.incidents.detail_scroll_offset)
    m_inc_zoomed

let test_palette_visual_row_scroll_parity () =
  let base = populated_model ~cols:80 ~rows:24 ~lang:Say.Lang_en () in
  let m_pal, _ = Palette_search.open_palette base Model.Palette_commands in
  let bounds0 = Palette_search.visual_bounds m_pal in
  Alcotest.(check bool)
    "multi-section Palette_commands has visual headers/overflow beyond selectable_len"
    true (bounds0.total_rows > bounds0.selectable_len && bounds0.selectable_len > 15);
  (* End jumps to last selectable entry with scroll in visual-row coordinates *)
  let m_end, _ = step m_pal (mk_key Keymap.Input.End) in
  let last_idx = bounds0.selectable_len - 1 in
  Alcotest.(check int) "End selects last palette item" last_idx m_end.palette.selected;
  let bounds_end = Palette_search.visual_bounds m_end in
  let list_h_cmd = Palette_search.list_height m_end in
  let expected_end_scroll = Int.max 0 (bounds_end.selected_row_pos - list_h_cmd + 1) in
  Alcotest.(check int) "End stores visual-row palette_scroll_offset"
    expected_end_scroll m_end.nav.palette_scroll_offset;
  Alcotest.(check bool) "visual-row scroll exceeds stale selectable-only scroll" true
    (m_end.nav.palette_scroll_offset > Int.max 0 (last_idx - list_h_cmd + 1));
  (* Pressing Up from End moves highlight up inside viewport without re-scroll bottom-pinning *)
  let m_up, _ = step m_end (mk_key Keymap.Input.Up) in
  Alcotest.(check int) "Up decrements selected by 1" (last_idx - 1) m_up.palette.selected;
  Alcotest.(check int)
    "Up from End keeps palette_scroll_offset steady so selection moves up inside viewport"
    m_end.nav.palette_scroll_offset m_up.nav.palette_scroll_offset;
  let bounds_up = Palette_search.visual_bounds m_up in
  Alcotest.(check bool) "selection is strictly above bottom row of viewport after Up"
    true
    (bounds_up.selected_row_pos >= m_up.nav.palette_scroll_offset
     && bounds_up.selected_row_pos < m_up.nav.palette_scroll_offset + list_h_cmd - 1);
  (* Tab / Shift+Tab cycle_focus_pane also keeps visual-row scroll parity *)
  let m_tab_prev, _ = step m_end (mk_key ~shift:true Keymap.Input.Tab) in
  Alcotest.(check int) "Shift+Tab from End keeps visual-row scroll steady"
    m_end.nav.palette_scroll_offset m_tab_prev.nav.palette_scroll_offset;
  (* Palette_discord_replies omits mode bar so list_h = inner_h - 2 (not inner_h - 3) *)
  let ws_id : Wire_common.workspace_identity =
    { instance_id = Some "srv"; base_path = "/workspace";
      masc_root = "/workspace/.masc"; workspace_sha256 = None }
  in
  let ws : Wire_common.expected_workspace =
    { base_path = ws_id.base_path; masc_root = ws_id.masc_root }
  in
  let sources =
    List.init 25 (fun i : Model.discord_source ->
        {
          target =
            {
              keeper = "alpha";
              chat_id = Printf.sprintf "c-%02d" i;
              origin =
                {
                  guild_id = Some "g-1";
                  channel_id = "ch-1";
                  original_message_id = Printf.sprintf "100000000000%02d" i;
                };
            };
          speaker = Printf.sprintf "user-%02d" i;
          excerpt = Printf.sprintf "Discord message %02d" i;
        })
  in
  let m_base_ws =
    { base with server_identity = { base.server_identity with workspace = Some ws_id } }
  in
  let m_disc, _ =
    Palette_search.open_palette m_base_ws
      (Model.Palette_discord_replies
         { epoch = m_base_ws.epoch; workspace = ws; sources })
  in
  Alcotest.(check bool) "Palette_discord_replies hides mode bar" false
    (Palette_search.show_mode_bar ~inner_h:18 m_disc.palette.mode);
  Alcotest.(check int) "Palette_discord_replies list_height_for_inner = inner_h - 2"
    16 (Palette_search.list_height_for_inner ~inner_h:18 m_disc.palette.mode);
  Alcotest.(check int) "Palette_discord_replies list_height at 24 rows = 16"
    16 (Palette_search.list_height m_disc);
  Alcotest.(check int) "Palette_commands list_height at 24 rows = 15"
    15 (Palette_search.list_height m_pal);
  let m_disc_end, _ = step m_disc (mk_key Keymap.Input.End) in
  Alcotest.(check int) "Palette_discord_replies End scroll uses inner_h - 2 (24 - 16 + 1 = 9)"
    9 m_disc_end.nav.palette_scroll_offset

let suites =
  [ ( "scroll_bounds"
    , [ Alcotest.test_case
            "Pillar 2: All 16 ArrowDown / End / Viewport scroll bounds" `Quick
            test_pillar2_scroll_bounds_all_surfaces;
        Alcotest.test_case
            "Ctrl+K Palette visual-row scroll parity and Discord mode list_h"
            `Quick test_palette_visual_row_scroll_parity
      ] )
  ]
