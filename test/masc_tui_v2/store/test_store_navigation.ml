open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let pulse_at ~starts_at turns : Wire_turn_pulse.turn_pulse =
  {
    known_since = Float.of_int starts_at;
    slots =
      [
        {
          starts_at;
          ok = turns;
          rested = 0;
          failed = 0;
          scheduled = 0;
          reacted = 0;
          chat = 0;
          own = turns;
          unknown = 0;
        };
      ];
  }

let test_nav_fix1_keepers_grouped_order_collapse_and_resync () =
  let wall_slot = 1_795_251_600 in
  let wall_unix = Float.of_int (wall_slot + 60) in
  (* Scrambled raw order across 4 generic groups *)
  let raw_ks =
    [
      grouped_keeper ~group:"org-zeta" "zeta-1";
      grouped_keeper ~group:"org-alpha" "alpha-2";
      grouped_keeper ~group:"org-mid" "mid-1";
      grouped_keeper ~group:"org-beta" "beta-2";
      grouped_keeper ~group:"org-alpha" "alpha-1";
      grouped_keeper ~group:"org-beta" "beta-1";
    ]
  in
  let expected_grouped =
    [ "alpha-1"; "alpha-2"; "beta-1"; "beta-2"; "mid-1"; "zeta-1" ]
  in
  let f0 =
    Fleet_state.empty
    |> Fleet_roster.set_wall_unix wall_unix
    |> Fleet_roster.apply_keepers ~observed_at:t0 raw_ks
    |> Fleet_roster.apply_roster_extras
         {
           sandbox_profiles = [];
           candle_balances_milli = [];
           candle_summary = None;
           turn_pulses =
             [
               ("zeta-1", pulse_at ~starts_at:wall_slot 5);
               ("alpha-2", pulse_at ~starts_at:wall_slot 1);
               ("mid-1", pulse_at ~starts_at:wall_slot 9);
               ("beta-2", pulse_at ~starts_at:wall_slot 3);
               ("alpha-1", pulse_at ~starts_at:wall_slot 2);
               ("beta-1", pulse_at ~starts_at:wall_slot 8);
             ];
           diagnostics = [];
           roster_total = None;
           roster_truncated = false;
         }
  in
  let names_of ks =
    List.map (fun (k : Wire_keepers_roster.keeper_summary) -> k.name) ks
  in
  Alcotest.(check (list string))
    "Fleet_companies filtered_keepers matches exact Keeper_companies.group_by_company order"
    expected_grouped
    (names_of (Fleet_roster.filtered_keepers f0));
  let flattened_groups =
    Fleet_roster.company_groups f0
    |> List.concat_map (fun (g : Keeper_companies.company_group) -> g.keepers)
    |> names_of
  in
  Alcotest.(check (list string))
    "filtered_keepers equals flattened company_groups"
    flattened_groups
    (names_of (Fleet_roster.filtered_keepers f0));
  Alcotest.(check (option string))
    "initial selection is first visual keeper (alpha-1)" (Some "alpha-1")
    f0.selected_keeper;
  Alcotest.(check int) "initial selected_index = 0" 0 f0.selected_index;
  (* Sequential Down presses walk strictly 0..5, then Up reverses cleanly *)
  let rec step_down f n acc =
    if n = 0 then List.rev acc
    else
      let f' = Fleet_roster.move_selection ~viewport_rows:20 ~delta:1 f in
      step_down f' (n - 1) ((f'.selected_index, f'.selected_keeper) :: acc)
  in
  let down_trace = step_down f0 5 [ (f0.selected_index, f0.selected_keeper) ] in
  Alcotest.(check (list (pair int (option string))))
    "sequential Down walks strictly through grouped order"
    [
      (0, Some "alpha-1");
      (1, Some "alpha-2");
      (2, Some "beta-1");
      (3, Some "beta-2");
      (4, Some "mid-1");
      (5, Some "zeta-1");
    ]
    down_trace;
  (* Poll re-ordering preserves selected_keeper and syncs selected_index so next Down advances *)
  let f_mid = Fleet_roster.select_keeper "mid-1" f0 in
  let f_reordered =
    Fleet_roster.apply_keepers ~observed_at:t1 (List.rev raw_ks) f_mid
  in
  Alcotest.(check (option string))
    "poll reorder preserves selected_keeper=mid-1" (Some "mid-1")
    f_reordered.selected_keeper;
  Alcotest.(check int) "poll reorder keeps selected_index=4" 4
    f_reordered.selected_index;
  let f_after_down = Fleet_roster.move_selection ~delta:1 f_reordered in
  Alcotest.(check (option string))
    "Down after poll reorder advances forward to zeta-1" (Some "zeta-1")
    f_after_down.selected_keeper;
  (* UX-20: Collapsing org-beta anchors cursor on the collapsed org-beta header
     so users can immediately re-expand it with Space/Enter or step past it. *)
  let f_on_beta = Fleet_roster.select_keeper "beta-1" f0 in
  let f_collapsed = Fleet_roster.toggle_company_collapsed "org-beta" f_on_beta in
  Alcotest.(check (list string))
    "collapsed org-beta skipped from filtered_keepers"
    [ "alpha-1"; "alpha-2"; "mid-1"; "zeta-1" ]
    (names_of (Fleet_roster.filtered_keepers f_collapsed));
  Alcotest.(check (option string))
    "collapsing active group anchors selected_collapsed_company on org-beta"
    (Some "org-beta") f_collapsed.selected_collapsed_company;
  let f_reexpanded =
    Fleet_roster.toggle_company_collapsed "org-beta" f_collapsed
  in
  Alcotest.(check (option string))
    "re-expanding org-beta clears selected_collapsed_company" None
    f_reexpanded.selected_collapsed_company;
  Alcotest.(check (option string))
    "re-expanding org-beta selects first member (beta-1)" (Some "beta-1")
    f_reexpanded.selected_keeper;
  let f_a2 = Fleet_roster.select_keeper "alpha-2" f_collapsed in
  let f_visit_collapsed = Fleet_roster.move_selection ~delta:1 f_a2 in
  Alcotest.(check (option string))
    "Down from alpha-2 visits collapsed org-beta header" (Some "org-beta")
    f_visit_collapsed.selected_collapsed_company;
  let f_past_collapsed =
    Fleet_roster.move_selection ~delta:1 f_visit_collapsed
  in
  Alcotest.(check (option string))
    "Down again from collapsed org-beta advances to mid-1" (Some "mid-1")
    f_past_collapsed.selected_keeper;
  Alcotest.(check (option string))
    "stepping off collapsed header clears selected_collapsed_company" None
    f_past_collapsed.selected_collapsed_company;
  (* A live roster refresh must not leave a ghost selected_collapsed_company: the
     header selection survives only while that company still has a nav row. *)
  let raw_without_beta =
    List.filter
      (fun (k : Wire_keepers_roster.keeper_summary) ->
        not (String.equal k.company "org-beta"))
      raw_ks
  in
  let f_beta_vanished =
    Fleet_roster.apply_keepers ~observed_at:t1 raw_without_beta f_collapsed
  in
  Alcotest.(check (option string))
    "roster refresh dropping the collapsed company clears selected_collapsed_company"
    None f_beta_vanished.selected_collapsed_company;
  let f_roster_empty = Fleet_roster.apply_keepers ~observed_at:t1 [] f_collapsed in
  Alcotest.(check (option string))
    "empty roster refresh clears selected_collapsed_company" None
    f_roster_empty.selected_collapsed_company;
  let f_roster_kept =
    Fleet_roster.apply_keepers ~observed_at:t1 (List.rev raw_ks) f_collapsed
  in
  Alcotest.(check (option string))
    "roster refresh keeping the collapsed company keeps selected_collapsed_company"
    (Some "org-beta") f_roster_kept.selected_collapsed_company;
  (* Collapsing ALL companies still leaves collapsed headers navigable via companies_nav_rows *)
  let f_all_collapsed =
    f0
    |> Fleet_roster.toggle_company_collapsed "org-alpha"
    |> Fleet_roster.toggle_company_collapsed "org-beta"
    |> Fleet_roster.toggle_company_collapsed "org-mid"
    |> Fleet_roster.toggle_company_collapsed "org-zeta"
  in
  Alcotest.(check int)
    "all-collapsed companies_nav_rows contains all 4 collapsed company headers" 4
    (List.length (Fleet_roster.companies_nav_rows f_all_collapsed));
  Alcotest.(check (option string))
    "all-collapsed keeps highlight on last collapsed company header"
    (Some "org-zeta") f_all_collapsed.selected_collapsed_company;
  (* set_fleet_mode re-syncs selected_index to selected_keeper in new sort order *)
  let f_wall = Fleet_roster.set_fleet_mode Nav.Fleet_pulse_wall f_mid in
  Alcotest.(check (option string))
    "set_fleet_mode preserves selected_keeper=mid-1" (Some "mid-1")
    f_wall.selected_keeper;
  Alcotest.(check int)
    "set_fleet_mode re-syncs selected_index=0 (highest 24h pulse)" 0
    f_wall.selected_index;
  (* set_filter hides selected keeper -> picks nearest visible cleanly *)
  let f_filt = Fleet_roster.set_filter "alpha" f_mid in
  Alcotest.(check (option string))
    "set_filter hiding selected keeper picks nearest visible" (Some "alpha-1")
    f_filt.selected_keeper;
  Alcotest.(check int) "set_filter syncs selected_index=0" 0
    f_filt.selected_index

let test_nav_fix7_symmetric_viewport_scrolling_all_stores () =
  (* Verify smooth symmetric scroll with explicit ?viewport_rows:5:
     scrolling down pushes window forward, then pressing Up inside window keeps
     scroll_offset constant until cursor hits top edge! *)
  let vr = 5 in
  (* 1. Fleet_store (grouped Fleet_companies with headers + flat Fleet_attention) *)
  let fleet_ks =
    List.init 12 (fun i ->
        let grp = Printf.sprintf "org-%02d" (i / 3) in
        grouped_keeper ~group:grp (Printf.sprintf "k-%02d" i))
  in
  let f0 = Fleet_roster.apply_keepers ~observed_at:t0 fleet_ks Fleet_state.empty in
  let f_deep =
    List.fold_left
      (fun acc _ -> Fleet_roster.move_selection ~viewport_rows:vr ~delta:1 acc)
      f0 (List.init 8 Fun.id)
  in
  (* Index 8 in 4 groups of 3 = group 2 member 2 -> visual row = 2*(1+3) + 1 + 2 = 11 *)
  Alcotest.(check int) "Fleet grouped scroll_offset tracks visual row (11 - 5 + 1 = 7)"
    7 f_deep.scroll_offset;
  let f_up1 = Fleet_roster.move_selection ~viewport_rows:vr ~delta:(-1) f_deep in
  Alcotest.(check int) "Fleet grouped Up inside window keeps scroll_offset=7"
    7 f_up1.scroll_offset;
  let f_up2 = Fleet_roster.move_selection ~viewport_rows:vr ~delta:(-1) f_up1 in
  Alcotest.(check int) "Fleet grouped second Up inside window keeps scroll_offset=7"
    7 f_up2.scroll_offset;
  let f_up_past =
    Fleet_roster.move_selection ~viewport_rows:vr ~delta:(-4) f_up2
  in
  Alcotest.(check bool) "Fleet grouped Up past top edge pulls scroll_offset down"
    true (f_up_past.scroll_offset < 7);

  (* 2. Work_store *)
  let goals15 = List.init 15 (fun i -> sample_goal ~id:(Printf.sprintf "g-%02d" i) ()) in
  let w0 =
    Work_store.empty
    |> Work_store.apply_planning ~observed_at:t0 { goals = goals15; tasks = [] }
  in
  let w_deep = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:10 w0 in
  Alcotest.(check int) "Work scroll_offset = 10 - 5 + 1 = 6" 6 w_deep.scroll_offset;
  let w_up1 = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-1) w_deep in
  Alcotest.(check int) "Work Up inside window keeps scroll_offset = 6" 6
    w_up1.scroll_offset;
  let w_up_edge = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-4) w_up1 in
  Alcotest.(check int) "Work Up past top edge pulls scroll_offset = 5" 5
    w_up_edge.scroll_offset;

  (* 3. Knowledge_store *)
  let mk_post i : Wire_board.board_post =
    {
      id = Printf.sprintf "p-%02d" i;
      title = "Post";
      body = "Body";
      author = "alpha-1";
      hearth = None;
      post_kind = Some Wire_board.Human_post;
      visibility = Some Wire_board.Vis_public;
      created_at_unix = float_of_int (1000 - i);
      updated_at_unix = None;
      score = 0;
      comment_count = 0;
      author_karma = Observed.unreported;
      line = None;
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let k0 =
    Knowledge_state.empty
    |> Knowledge_board_store.apply_board ~observed_at:t0
         {
           posts = List.init 15 mk_post;
           has_more = false;
           unreadable_sources = [];
         }
  in
  let k_deep = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:10 k0 in
  Alcotest.(check int) "Knowledge scroll_offset = 6" 6 k_deep.scroll_offset;
  let k_up1 = Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-1) k_deep in
  Alcotest.(check int) "Knowledge Up inside window keeps scroll_offset = 6" 6
    k_up1.scroll_offset;

  (* 4. Infra_store *)
  let repos15 =
    List.init 15 (fun i : Wire_infra.repository ->
        {
          id = Printf.sprintf "r-%02d" i;
          name = Printf.sprintf "repo-%02d" i;
          codebase = None;
          url = "https://example.invalid/repo";
          resolved_local_path = "/tmp/repo";
          default_branch = "main";
          status = Wire_infra.Repo_active;
          keepers = [];
          auto_sync = false;
        })
  in
  let inf0 =
    Infra_store.empty
    |> Infra_store.set_tab Nav.Infra_repos_changes
    |> Infra_store.apply_repositories ~observed_at:t0 repos15
  in
  let inf_deep = Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:Fleet_state.empty ~viewport_rows:vr ~delta:10 inf0 in
  Alcotest.(check int) "Infra scroll_offset = 6" 6 inf_deep.scroll_offset;
  let inf_up1 = Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:Fleet_state.empty ~viewport_rows:vr ~delta:(-1) inf_deep in
  Alcotest.(check int) "Infra Up inside window keeps scroll_offset = 6" 6
    inf_up1.scroll_offset;

  (* 5. Incidents *)
  let inc0 =
    List.fold_left
      (fun acc i ->
        let acc', _ =
          Incidents.push ~occurred_at_unix:(float_of_int i)
            ~source:(Health.Source_keeper "alpha-1")
            ~summary:(Say.make ~ko:"경고" ~en:"Warn")
            ~detail:"detail" ~status:Health.Resolved acc
        in
        acc')
      Incidents.empty (List.init 15 Fun.id)
  in
  let inc_deep = Incidents.move_selection ~viewport_rows:vr ~delta:10 inc0 in
  Alcotest.(check int) "Incidents scroll_offset = 6" 6 inc_deep.scroll_offset;
  let inc_up1 = Incidents.move_selection ~viewport_rows:vr ~delta:(-1) inc_deep in
  Alcotest.(check int) "Incidents Up inside window keeps scroll_offset = 6" 6
    inc_up1.scroll_offset

let test_nav_left_right_subtab_cycling_and_guards () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
  (* 1. Keepers: '['/']' cycle Companies -> Attention -> Pulse_wall; Left/Right move spatially (Sidebar <-> Pane 0 <-> Pane 1) *)
  let m_k = { m0 with nav = { m0.nav with workspace = Nav.Keepers } } in
  let m_k_r, _ = step m_k (key Keymap.Input.Right) in
  Alcotest.(check bool) "Keepers Right never cycles fleet_mode" true
    (Nav.equal_keepers_fleet_mode m_k_r.fleet.fleet_mode Nav.Fleet_companies);
  let m_k_sb, _ = step m_k (key Keymap.Input.Left) in
  Alcotest.(check bool) "Keepers pane 0 Left enters docked sidebar focus" true
    (Sidebar_layout.sidebar_has_focus m_k_sb);
  let m_k1, _ = step m_k (char_key "]") in
  Alcotest.(check bool) "Keepers ']' -> Fleet_attention" true
    (Nav.equal_keepers_fleet_mode m_k1.fleet.fleet_mode Nav.Fleet_attention);
  let m_k2, _ = step m_k1 (char_key "]") in
  Alcotest.(check bool) "Keepers second ']' -> Fleet_pulse_wall" true
    (Nav.equal_keepers_fleet_mode m_k2.fleet.fleet_mode Nav.Fleet_pulse_wall);
  let m_k3, _ = step m_k2 (char_key "[") in
  Alcotest.(check bool) "Keepers '[' -> Fleet_attention" true
    (Nav.equal_keepers_fleet_mode m_k3.fleet.fleet_mode Nav.Fleet_attention);

  (* 2. Work, Knowledge, Runtime, Infra cycle sub-tabs ONLY on '['/']', while Left/Right move spatially across panes & sidebar *)
  let m_w = { m0 with nav = { m0.nav with workspace = Nav.Work } } in
  let m_w_r, _ = step m_w (key Keymap.Input.Right) in
  Alcotest.(check bool) "Work Right stays on Work_pipeline (spatial pane move)" true
    (Nav.equal_work_tab m_w_r.work.active_tab Nav.Work_pipeline);
  Alcotest.(check int) "Work Right moves pane_index 0 -> 1" 1
    m_w_r.nav.pane_index;
  let m_w_l, _ = step m_w_r (key Keymap.Input.Left) in
  Alcotest.(check int) "Work pane 1 Left moves pane_index 1 -> 0" 0
    m_w_l.nav.pane_index;
  let m_w_sb, _ = step m_w_l (key Keymap.Input.Left) in
  Alcotest.(check bool) "Work pane 0 Left enters sidebar focus" true
    (Sidebar_layout.sidebar_has_focus m_w_sb);
  let m_w1, _ = step m_w (char_key "]") in
  Alcotest.(check bool) "Work ']' -> Work_tasks" true
    (Nav.equal_work_tab m_w1.work.active_tab Nav.Work_tasks);
  let m_w2, _ = step m_w1 (char_key "]") in
  Alcotest.(check bool) "Work second ']' -> Work_schedules" true
    (Nav.equal_work_tab m_w2.work.active_tab Nav.Work_schedules);
  let m_w0, _ = step m_w1 (char_key "[") in
  Alcotest.(check bool) "Work '[' -> Work_pipeline" true
    (Nav.equal_work_tab m_w0.work.active_tab Nav.Work_pipeline);

  let m_kn = { m0 with nav = { m0.nav with workspace = Nav.Knowledge } } in
  let m_kn_r, _ = step m_kn (key Keymap.Input.Right) in
  Alcotest.(check bool) "Knowledge Right stays on Knowledge_board" true
    (Nav.equal_knowledge_tab m_kn_r.knowledge.active_tab Nav.Knowledge_board);
  let m_kn1, _ = step m_kn (char_key "]") in
  Alcotest.(check bool) "Knowledge ']' -> Knowledge_wiki" true
    (Nav.equal_knowledge_tab m_kn1.knowledge.active_tab Nav.Knowledge_wiki);
  let m_kn2, _ = step m_kn1 (char_key "]") in
  Alcotest.(check bool) "Knowledge second ']' -> Knowledge_artifacts" true
    (Nav.equal_knowledge_tab m_kn2.knowledge.active_tab Nav.Knowledge_artifacts);

  let m_rt = { m0 with nav = { m0.nav with workspace = Nav.Runtime } } in
  let m_rt_r, _ = step m_rt (key Keymap.Input.Right) in
  Alcotest.(check bool) "Runtime Right stays on initial tab" true
    (Nav.equal_runtime_tab m_rt_r.runtime.active_tab m_rt.runtime.active_tab);
  let m_rt1, _ = step m_rt (char_key "]") in
  Alcotest.(check bool) "Runtime ']' -> Runtime_efficiency_spend" true
    (Nav.equal_runtime_tab m_rt1.runtime.active_tab
       Nav.Runtime_efficiency_spend);

  let m_in = { m0 with nav = { m0.nav with workspace = Nav.Infra } } in
  let m_in_r, _ = step m_in (key Keymap.Input.Right) in
  Alcotest.(check bool) "Infra Right stays on initial tab" true
    (Nav.equal_infra_tab m_in_r.infra.active_tab m_in.infra.active_tab);
  let m_in1, _ = step m_in (char_key "]") in
  Alcotest.(check bool) "Infra ']' -> Infra_repos_changes" true
    (Nav.equal_infra_tab m_in1.infra.active_tab Nav.Infra_repos_changes);

  (* 3. Keepers Focus Mode unfocused: '['/']' cycle Chat -> Context -> Tool_calls *)
  let m_dive =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha-1"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let m_d_r, _ = step m_dive (key Keymap.Input.Right) in
  Alcotest.(check bool) "Keepers Focus Mode Right does NOT cycle tab" true
    (Nav.equal_keeper_tab m_d_r.fleet.keeper_dive_tab Nav.Keeper_chat);
  let m_d1, _ = step m_dive (char_key "]") in
  Alcotest.(check bool) "Keepers Focus Mode ']' -> Keeper_trace" true
    (Nav.equal_keeper_tab m_d1.fleet.keeper_dive_tab Nav.Keeper_trace);
  let m_d2, _ = step m_d1 (char_key "]") in
  Alcotest.(check bool) "Keepers Focus Mode second ']' -> Keeper_memory" true
    (Nav.equal_keeper_tab m_d2.fleet.keeper_dive_tab Nav.Keeper_memory);
  let m_d0, _ = step m_d1 (char_key "[") in
  Alcotest.(check bool) "Keepers Focus Mode '[' -> Keeper_chat" true
    (Nav.equal_keeper_tab m_d0.fleet.keeper_dive_tab Nav.Keeper_chat);

  (* 4. Queue_context overlay cycles tabs on '['/']' and Tab; Left/Right are no-ops *)
  let m_qc =
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.Queue_context Nav.Drawer_queue) };
    }
  in
  let m_qc_r, _ = step m_qc (key Keymap.Input.Right) in
  Alcotest.(check bool) "Queue_context Right is no-op (stays Drawer_queue)" true
    (Option.equal Nav.equal_overlay m_qc_r.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue)));
  let m_qc1, _ = step m_qc (char_key "]") in
  Alcotest.(check bool) "Queue_context ']' -> Drawer_context" true
    (Option.equal Nav.equal_overlay m_qc1.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_context)));
  let m_qc0, _ = step m_qc1 (char_key "[") in
  Alcotest.(check bool) "Queue_context '[' -> Drawer_queue" true
    (Option.equal Nav.equal_overlay m_qc0.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue)));

  (* 5. Focused composer guard: Left/Right moves text cursor, NEVER switches tab *)
  let m_comp =
    {
      m_dive with
      drafts =
        m_dive.drafts
        |> Drafts.set_active_keeper "alpha-1"
        |> Drafts.set_focus true
        |> Drafts.insert_text "hello";
    }
  in
  let m_comp_l, _ = step m_comp (key Keymap.Input.Left) in
  Alcotest.(check bool) "Focused composer Left does NOT switch Keeper Dive tab"
    true (Nav.equal_keeper_tab m_comp_l.fleet.keeper_dive_tab Nav.Keeper_chat);
  Alcotest.(check int) "Focused composer Left moves cursor 5 -> 4" 4
    (Drafts.current_draft m_comp_l.drafts).cursor;

  (* 6. Settings overlay guard: Left/Right stays on same Settings tab (tree expand/collapse) *)
  let m_set =
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.Settings Nav.Settings_general_ui);
        };
      config = Config_store.set_tab Nav.Settings_general_ui m0.config;
    }
  in
  let m_set_r, _ = step m_set (key Keymap.Input.Right) in
  Alcotest.(check bool) "Settings Right does NOT cycle settings tab" true
    (Option.equal Nav.equal_overlay m_set_r.nav.overlay
       (Some (Nav.Settings Nav.Settings_general_ui)))

let test_p2_grouped_top_header_row0_restoration () =
  let vr = 5 in
  (* 1. Fleet_store Fleet_companies *)
  let fleet_ks =
    List.init 12 (fun i ->
        grouped_keeper
          ~group:(Printf.sprintf "org-%02d" (i / 3))
          (Printf.sprintf "k-%02d" i))
  in
  let f0 = Fleet_roster.apply_keepers ~observed_at:t0 fleet_ks Fleet_state.empty in
  let f_deep =
    List.fold_left
      (fun acc _ -> Fleet_roster.move_selection ~viewport_rows:vr ~delta:1 acc)
      f0 (List.init 8 Fun.id)
  in
  Alcotest.(check bool) "Fleet scrolled down past row 0" true
    (f_deep.scroll_offset > 1);
  let f_back_step =
    List.fold_left
      (fun acc _ -> Fleet_roster.move_selection ~viewport_rows:vr ~delta:(-1) acc)
      f_deep (List.init 8 Fun.id)
  in
  Alcotest.(check int) "Fleet stepping Up to index 0 restores scroll_offset=0 (header visible)"
    0 f_back_step.scroll_offset;
  let f_home = Fleet_roster.move_selection ~viewport_rows:vr ~delta:(-100000) f_deep in
  Alcotest.(check int) "Fleet Home restores scroll_offset=0" 0
    f_home.scroll_offset;

  (* 2. Runtime_store Runtime_efficiency_spend *)
  let mk_eff i : Wire_keeper_efficiency.keeper_efficiency_row =
    {
      keeper = Printf.sprintf "k-%02d" i;
      turns = 10;
      input_tokens = 1000;
      cache_read_tokens = Observed.known ~observed_at:t0 500;
      cache_paired_read_tokens = Some 500;
      cache_paired_input_tokens = Some 1000;
      cache_creation_tokens = Observed.known ~observed_at:t0 0;
      output_tokens = 100;
      cache_hit_pct = Observed.known ~observed_at:t0 50.0;
      cost_usd = float_of_int (20 - i);
      cost_complete = true;
      calls = 10;
      failed = 0;
      deferred = 0;
      tool_ms = 50.0;
    }
  in
  let eff : Wire_keeper_efficiency.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd;
      generated_at_unix = 1_795_200_000.0;
      days_covered = 22;
      keepers = List.init 12 mk_eff;
      velocity = [];
    }
  in
  let rt0 =
    Runtime_state.empty
    |> Runtime_spend_store.sync_keeper_companies fleet_ks
    |> Runtime_state.set_tab Nav.Runtime_efficiency_spend
    |> Runtime_spend_store.apply_efficiency ~observed_at:t0 eff
  in
  let rt_deep =
    List.fold_left
      (fun acc _ -> Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:1 acc)
      rt0 (List.init 8 Fun.id)
  in
  Alcotest.(check bool) "Runtime efficiency scrolled down past row 0" true
    (rt_deep.scroll_offset > 1);
  let rt_back_step =
    List.fold_left
      (fun acc _ ->
        Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-1) acc)
      rt_deep (List.init 8 Fun.id)
  in
  Alcotest.(check int)
    "Runtime efficiency stepping Up to index 0 restores scroll_offset=0" 0
    rt_back_step.scroll_offset;
  let rt_home =
    Runtime_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-100000) rt_deep
  in
  Alcotest.(check int) "Runtime efficiency Home restores scroll_offset=0" 0
    rt_home.scroll_offset;

  (* 3. Knowledge_store Wiki clusters *)
  let empty_lint : Wire_wiki.wiki_index_lint =
    {
      counts =
        {
          broken_link = 0;
          unsupported_link = 0;
          broken_media_embed = 0;
          broken_wiki_embed = 0;
          broken_artifact_embed = 0;
          invalid_embed = 0;
          unsupported_embed = 0;
          orphan = 0;
          orphan_unconfirmed = 0;
          missing_sources = 0;
          hearsay_only = 0;
          unreadable_page = 0;
          revision_log_gap = 0;
          revision_log_hole = 0;
          duplicate_title_candidates = 0;
        };
      orphans = [];
      duplicate_title_candidates = [];
    }
  in
  let wiki12 =
    List.init 12 (fun i : Wire_wiki.wiki_page_summary ->
        {
          slug = Printf.sprintf "page-%02d" i;
          file = Printf.sprintf "page-%02d.md" i;
          title = Printf.sprintf "Page %02d" i;
          summary = "s";
          source = Wire_wiki.Source_research;
          author = "alpha-1";
          created = "2026-11-01";
          updated = "2026-11-22";
          revision = 1;
          tags = [ Printf.sprintf "topic-%02d" (i / 3) ];
          backlink_count = 0;
          outgoing_link_count = 0;
          sources_count = 1;
          hearsay_count = 0;
          sha256 = "sha";
        })
  in
  let kw0 =
    Knowledge_state.empty
    |> Knowledge_store.set_tab Nav.Knowledge_wiki
    |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0
         {
           pages_total = 12;
           pages = wiki12;
           lint = empty_lint;
         }
  in
  let kw_deep =
    List.fold_left
      (fun acc _ -> Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:1 acc)
      kw0 (List.init 8 Fun.id)
  in
  Alcotest.(check bool) "Wiki scrolled down past row 0" true
    (kw_deep.scroll_offset > 1);
  let kw_back =
    List.fold_left
      (fun acc _ ->
        Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-1) acc)
      kw_deep (List.init 8 Fun.id)
  in
  Alcotest.(check int) "Wiki stepping Up to index 0 restores scroll_offset=0" 0
    kw_back.scroll_offset;
  let kw_home =
    Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-100000) kw_deep
  in
  Alcotest.(check int) "Wiki Home restores scroll_offset=0" 0
    kw_home.scroll_offset;

  (* 4. Knowledge_store Board with expanded first succession chain *)
  let mk_bpost ?line i : Wire_board.board_post =
    {
      id = Printf.sprintf "bp-%02d" i;
      title = Printf.sprintf "Post %02d" i;
      body = "Body";
      author = "alpha-1";
      hearth = None;
      post_kind = Some Wire_board.Human_post;
      visibility = Some Wire_board.Vis_public;
      created_at_unix = float_of_int (2000 - i);
      updated_at_unix = None;
      score = 0;
      comment_count = 0;
      author_karma = Observed.unreported;
      line;
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let board_posts =
    [
      mk_bpost ~line:{ Wire_board.root_id = "root-0"; position = 1; length = 2 } 0;
      mk_bpost ~line:{ Wire_board.root_id = "root-0"; position = 2; length = 2 } 1;
    ]
    @ List.init 8 (fun i -> mk_bpost (i + 2))
  in
  let kb0 =
    Knowledge_state.empty
    |> Knowledge_board_store.apply_board ~observed_at:t0
         {
           posts = board_posts;
           has_more = false;
           unreadable_sources = [];
         }
    |> Knowledge_board_store.toggle_succession_chain ~root_id:"root-0"
  in
  let kb_deep =
    List.fold_left
      (fun acc _ -> Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:1 acc)
      kb0 (List.init 8 Fun.id)
  in
  Alcotest.(check bool) "Board expanded chain scrolled past row 0" true
    (kb_deep.scroll_offset > 1);
  let kb_back =
    List.fold_left
      (fun acc _ ->
        Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-1) acc)
      kb_deep (List.init kb_deep.selected_index Fun.id)
  in
  Alcotest.(check int)
    "Board expanded chain stepping Up reaches index 0" 0
    kb_back.selected_index;
  Alcotest.(check int)
    "Board expanded chain stepping Up to index 0 restores scroll_offset=0" 0
    kb_back.scroll_offset;
  let kb_home =
    Knowledge_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:vr ~delta:(-100000) kb_deep
  in
  Alcotest.(check int) "Board expanded chain Home restores scroll_offset=0" 0
    kb_home.scroll_offset

let test_p2_schedules_attention_scroll_and_filter_guard () =
  (* 1. Work_tasks_schedules: independent schedules_scroll_offset *)
  let mk_task i : Wire_tasks.task =
    {
      id = Printf.sprintf "t-%02d" i;
      title = Printf.sprintf "Task %02d" i;
      description = None;
      priority = 1;
      status = Wire_tasks.Todo;
      goal_link = Wire_tasks.Unlinked;
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let mk_sched i : Wire_schedules.schedule_row =
    {
      schedule_instance_id = Printf.sprintf "si-%02d" i;
      schedule_id = Printf.sprintf "s-%02d" i;
      status = Wire_schedules.Sched_scheduled;
      source = "keeper.toml";
      due_at_unix = 1_800_000_000.0;
      next_due_at_unix = None;
      recurrence_kind = "cron";
      recurrence_summary = "0 * * * *";
      payload_kind = None;
      payload_support = "prompt";
      payload_target = None;
      payload_keeper_name = Some "alpha-1";
      payload_summary = None;
      last_wake_unix = None;
      last_disposition = Wire_schedules.Wake_never;
      observation = None;
    }
  in
  let w0 =
    Work_store.empty
    |> Work_store.set_tab Nav.Work_tasks
    |> Work_store.apply_planning ~observed_at:t0
         { goals = []; tasks = List.init 10 mk_task }
    |> Work_store.apply_schedules ~observed_at:t0
         (List.init 10 mk_sched, None)
  in
  let w_tasks = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:5 ~delta:9 w0 in
  Alcotest.(check int) "Tasks scroll_offset = 5" 5 w_tasks.scroll_offset;
  let w_sched0 = Work_store.set_tab Nav.Work_schedules w0 in
  let w_scheds = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:5 ~delta:8 w_sched0 in
  Alcotest.(check int)
    "Schedules tab scroll_offset scrolls symmetrically (8 - 5 + 1 = 4)" 4
    w_scheds.schedules_scroll_offset;
  let w_scheds_up1 = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~viewport_rows:5 ~delta:(-1) w_scheds in
  Alcotest.(check int) "Schedules Up inside window keeps scroll_offset=4" 4
    w_scheds_up1.schedules_scroll_offset;

  (* 2. Attention.move_triage symmetric triage_scroll_offset *)
  let asks10 =
    List.init 10 (fun i ->
        sample_ask ~id:(Printf.sprintf "ask-%02d" i) ~keeper:"alpha-1" ())
  in
  let att0 =
    Attention.rebuild ~asks:asks10 ~tool_approvals:[] ~gate_pending:[]
      ~goals:[] Attention.empty
  in
  let att_deep = Attention.move_triage ~viewport_rows:5 ~delta:8 att0 in
  Alcotest.(check int) "Attention triage_scroll_offset = 8 - 5 + 1 = 4" 4
    att_deep.triage_scroll_offset;
  let att_up1 = Attention.move_triage ~viewport_rows:5 ~delta:(-1) att_deep in
  Alcotest.(check int) "Attention Up inside window keeps triage_scroll_offset=4"
    4 att_up1.triage_scroll_offset;
  let att_up_past =
    Attention.move_triage ~viewport_rows:5 ~delta:(-4) att_up1
  in
  Alcotest.(check int) "Attention Up past top edge pulls triage_scroll_offset=3"
    3 att_up_past.triage_scroll_offset;

  (* 3. Update_nav_move.apply_move allows live Up/Down while filter_focused = true,
     and blocks Left/Right so cursor/tab cycling never hijacks filter typing *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let m_filt =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work; filter_focused = true };
      work = w0;
    }
  in
  let m_after_dn, _ = Update_nav_move.apply_move m_filt Keymap.Down in
  Alcotest.(check int) "apply_move Down moves live when filter_focused=true" 1
    m_after_dn.work.selected_index;
  let m_after_r, _ = Update_nav_move.apply_move m_filt Keymap.Right in
  Alcotest.(check bool) "apply_move Right does not cycle tab when filter_focused=true"
    true
    (Nav.equal_work_tab m_after_r.work.active_tab Nav.Work_tasks)

let test_unified_navigation_sidebar_focus_ring_and_mouse () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let step m msg = Update.step ~now:t0 m msg in
  let press_key m k = step m (Msg.Key_event (key k)) in
  let press_shift_tab m =
    step m
      (Msg.Key_event
         { key = Keymap.Input.Tab; mods = { ctrl = false; alt = false; shift = true } })
  in
  let press_char m c = press_key m (Keymap.Input.Char c) in
  (* 1. Wide docks sidebar automatically; Shift+Tab from pane 0 jumps straight left into Menu *)
  Alcotest.(check bool) "Wide auto-docks left sidebar" true
    (Sidebar_layout.sidebar_docked m0);
  Alcotest.(check bool) "Body owns initial focus" true (Pane_focus.body_has_focus m0);
  let m_sb, _ = press_shift_tab m0 in
  Alcotest.(check bool) "Shift+Tab from pane 0 enters sidebar" true
    m_sb.nav.sidebar_focused;
  Alcotest.(check bool) "Body yields focus when sidebar focused" false
    (Pane_focus.body_has_focus m_sb);
  (* 2. Down in sidebar moves cursor non-destructively (keeps workspace & inspector intact) *)
  let m_goals_cur, cmds_cur = press_key m_sb Keymap.Input.Down in
  Alcotest.(check bool)
    "Arrow browsing in sidebar keeps current Pulse workspace until Enter" true
    (Nav.equal_workspace m_goals_cur.nav.workspace Nav.Pulse);
  Alcotest.(check int) "Arrow Down moves sidebar cursor to Work > Goals"
    (Nav.menu_item_index (Nav.Menu_work Nav.Work_pipeline))
    m_goals_cur.nav.sidebar_cursor;
  Alcotest.(check bool) "Focus remains in sidebar during arrow browsing" true
    m_goals_cur.nav.sidebar_focused;
  Alcotest.(check int) "Arrow browsing emits 0 premature view fetches" 0
    (List.length cmds_cur);
  (* 3. Enter in sidebar commits navigation to Work > Goals and hands focus cleanly into Body pane 0 *)
  let m_body, cmds_goals = press_key m_goals_cur Keymap.Input.Enter in
  Alcotest.(check bool) "Enter switches to Work workspace" true
    (Nav.equal_workspace m_body.nav.workspace Nav.Work);
  Alcotest.(check bool) "Enter lands on Goals tab" true
    (Nav.equal_work_tab m_body.work.active_tab Nav.Work_pipeline);
  Alcotest.(check bool) "Enter issues view fetches" true
    (cmds_goals <> []);
  Alcotest.(check bool) "Enter transfers focus to body" false
    m_body.nav.sidebar_focused;
  Alcotest.(check bool) "Body has focus after Enter" true
    (Pane_focus.body_has_focus m_body);
  Alcotest.(check int) "Body enters at pane 0" 0 m_body.nav.pane_index;
  (* 4. System overlay item (Settings) does NOT pop modal on arrow hover; opens on Enter *)
  let settings_idx = Nav.menu_item_index Nav.Menu_settings in
  let m_before_sys =
    {
      m_sb with
      nav = { m_sb.nav with sidebar_cursor = settings_idx - 1 };
    }
  in
  let m_hover_sys, _ = press_key m_before_sys Keymap.Input.Down in
  Alcotest.(check int) "Cursor lands on Settings item" settings_idx
    m_hover_sys.nav.sidebar_cursor;
  Alcotest.(check bool) "Hovering Settings does not pop modal" true
    (Option.is_none m_hover_sys.nav.overlay);
  let m_open_sys, _ = press_key m_hover_sys Keymap.Input.Enter in
  Alcotest.(check bool) "Enter on Settings opens Settings overlay" true
    (match m_open_sys.nav.overlay with Some (Nav.Settings _) -> true | _ -> false);
  (* 5. 'b' focuses docked sidebar, 2nd 'b' collapses it; compact opens floating drawer *)
  let m_b1, _ = press_char m0 "b" in
  Alcotest.(check bool) "First 'b' focuses docked sidebar" true
    m_b1.nav.sidebar_focused;
  let m_b2, _ = press_char m_b1 "b" in
  Alcotest.(check bool) "Second 'b' collapses docked sidebar" false
    (Sidebar_layout.sidebar_visible m_b2);
  let m_narrow = Model.initial ~auth_session:Rbac.admin_session ~cols:96 ~rows:28 () in
  Alcotest.(check bool) "Narrow hides sidebar by default" false
    (Sidebar_layout.sidebar_visible m_narrow);
  let m_drawer, _ = press_char m_narrow "b" in
  Alcotest.(check bool) "Narrow 'b' opens floating drawer" true
    (Sidebar_layout.sidebar_drawer_open m_drawer && m_drawer.nav.sidebar_focused);
  let m_esc_drawer, _ = press_key m_drawer Keymap.Input.Escape in
  Alcotest.(check bool) "Esc closes compact floating drawer" false
    (Sidebar_layout.sidebar_drawer_open m_esc_drawer || m_esc_drawer.nav.sidebar_focused);
  (* 6. Ctrl+K Palette indexes all 21 screens including Artifacts and Goals *)
  let m_pal =
    {
      m0 with
      nav = { m0.nav with overlay = Some Nav.Palette };
      palette = { mode = Model.Palette_commands; query = "Artifacts"; selected = 0 };
    }
  in
  let pal_entries = Palette_search.palette_entries m_pal in
  Alcotest.(check bool) "Ctrl+K finds first-class Artifacts route" true
    (List.exists
       (fun (e : Palette_search.palette_entry) ->
         match e.action with
         | Palette_search.Pal_menu_target (Nav.Menu_knowledge Nav.Knowledge_artifacts) -> true
         | _ -> false)
       pal_entries);
  (* 7. Mouse click on Sidebar item navigates directly to Artifacts; clicking right pane focuses pane 1 *)
  let sr = Option.get (Pane_layout.sidebar_rect m0) in
  let art_idx = Nav.menu_item_index (Nav.Menu_knowledge Nav.Knowledge_artifacts) in
  let art_vis_row = Sidebar_layout.sidebar_cursor_visual_row ~cursor:art_idx in
  let click_x_1based = sr.x + 3 + 1 in
  let click_y_1based = sr.y + 1 + art_vis_row + 1 in
  let m_clicked_art, cmds_art =
    step m0
      (Msg.Mouse_event
         (Keymap.Input.Left_press { col = click_x_1based; row = click_y_1based }))
  in
  Alcotest.(check bool) "Mouse click on Artifacts opens Knowledge > Artifacts" true
    (Nav.equal_workspace m_clicked_art.nav.workspace Nav.Knowledge
     && Nav.equal_knowledge_tab m_clicked_art.knowledge.active_tab
          Nav.Knowledge_artifacts);
  Alcotest.(check bool) "Mouse click hands focus to body" false
    m_clicked_art.nav.sidebar_focused;
  Alcotest.(check bool) "Mouse click triggers view fetches" true (cmds_art <> []);
  let body_r = Pane_layout.body_rect m_clicked_art in
  let right_col_1based = body_r.x + (body_r.w * 3 / 4) + 1 in
  let body_row_1based = body_r.y + 4 + 1 in
  let m_clicked_p1, _ =
    step m_clicked_art
      (Msg.Mouse_event
         (Keymap.Input.Left_press
            { col = right_col_1based; row = body_row_1based }))
  in
  Alcotest.(check int) "Clicking right half of 2-pane body focuses pane 1" 1
    m_clicked_p1.nav.pane_index;
  (* Clicking top-left [b] button toggles/focuses sidebar *)
  let m_clicked_b, _ =
    step m_clicked_p1
      (Msg.Mouse_event (Keymap.Input.Left_press { col = 3; row = 1 }))
  in
  Alcotest.(check bool) "Clicking top-left [b] focuses sidebar" true
    m_clicked_b.nav.sidebar_focused;
  (* Review regression 1: resizing narrower while docked sidebar is focused
     clears sidebar_focused and returns focus to body without trapping keys *)
  let m_shrunk, _ = step m_clicked_b (Msg.Resize { cols = 100; rows = 30 }) in
  Alcotest.(check bool) "Shrink <132 hides auto-docked sidebar" false
    (Sidebar_layout.sidebar_visible m_shrunk);
  Alcotest.(check bool) "Shrink <132 clears sidebar_focused" false
    m_shrunk.nav.sidebar_focused;
  Alcotest.(check bool) "Shrink <132 clears sidebar_has_focus" false
    (Sidebar_layout.sidebar_has_focus m_shrunk);
  Alcotest.(check bool) "Shrink <132 restores body_has_focus" true
    (Pane_focus.body_has_focus m_shrunk);
  let m_shrunk_next, _ =
    step m_shrunk (Msg.Key_event (char_key "]"))
  in
  Alcotest.(check bool) "After shrink, ']' cycles Knowledge sub-tab normally" true
    (Nav.equal_knowledge_tab m_shrunk_next.knowledge.active_tab
       Nav.Knowledge_memory);
  (* Review regression 2: Mouse Wheel over unfocused docked sidebar focuses it
     and scrolls cleanly onto System overlay items (Settings) without snapping back *)
  let m_infra_logs, _ =
    Nav_open.navigate_menu_target m0 (Nav.Menu_infra Nav.Infra_activity_logs)
  in
  Alcotest.(check bool) "Unfocused docked sidebar on Infra > Logs" false
    (Sidebar_layout.sidebar_has_focus m_infra_logs);
  let sr_logs =
    match Pane_layout.sidebar_rect m_infra_logs with
    | Some r -> r
    | None -> Alcotest.fail "expected docked sidebar rect on 140x40"
  in
  let m_wheel_settings, _ =
    step m_infra_logs
      (Msg.Mouse_event
         (Keymap.Input.Wheel
            {
              dir = Keymap.Input.Wheel_down;
              col = sr_logs.x + 3 + 1;
              row = sr_logs.y + 3 + 1;
            }))
  in
  (* UX-27: Wheel over unfocused sidebar only scrolls sidebar_scroll without
     stealing focus, switching workspace, wiping inspector, or popping modals. *)
  Alcotest.(check bool) "Wheel over unfocused sidebar keeps focus in body" false
    (Sidebar_layout.sidebar_has_focus m_wheel_settings);
  Alcotest.(check bool) "Wheel over sidebar stays on Infra workspace" true
    (Nav.equal_workspace m_wheel_settings.nav.workspace Nav.Infra);
  Alcotest.(check bool) "Wheel over sidebar does not auto-pop modal" true
    (Option.is_none m_wheel_settings.nav.overlay);
  (* Review regression 3: Compact Auto_folded_pill click above footer does NOT
     falsely focus composer when Pane_layout.composer_rect is None *)
  let m_compact = Model.initial ~auth_session:Rbac.admin_session ~cols:85 ~rows:26 ~lang:Say.Lang_ko () in
  Alcotest.(check bool) "Compact Pulse idle has no composer_rect" true
    (Option.is_none (Pane_layout.composer_rect m_compact));
  let m_compact_click, _ =
    step m_compact
      (Msg.Mouse_event (Keymap.Input.Left_press { col = 10; row = 24 }))
  in
  Alcotest.(check bool) "Click when composer auto-folded leaves composer unfocused"
    false (Drafts.is_focused m_compact_click.drafts)

let test_layer2_pane_scroll_nav_wayfinding () =
  let step m msg = Update.step ~now:t0 m msg in
  let step_k m k = step m (Msg.Key_event k) in

  (* #4: Pulse pane_rects matches left-column [Attention; Companies; Goals] + right full World *)
  let m_pulse =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    let work =
      base.work
      |> Work_store.apply_asks ~observed_at:t0
           [ sample_ask ~id:"ask-p" ~keeper:"alpha" () ]
    in
    let fleet =
      Fleet_roster.apply_roster ~observed_at:t0
        (roster_of [ sample_keeper "alpha" ])
        base.fleet
    in
    { base with work; fleet } |> Model.rebuild_attention
  in
  let p_rects = Pane_layout.pane_rects m_pulse in
  Alcotest.(check int) "#4: Wide Pulse with attention has 4 pane_rects" 4
    (List.length p_rects);
  (match p_rects with
  | [ r_attn; r_comp; r_goals; r_world ] ->
      Alcotest.(check bool) "#4: World sits in right column beside left stack"
        true (r_world.x > r_goals.x && r_world.x > r_comp.x && r_world.x > r_attn.x);
      Alcotest.(check bool) "#4: World spans full main height (taller than Goals)"
        true (r_world.h > r_goals.h);
      Alcotest.(check bool) "#4: Left column stacks Attention -> Companies -> Goals"
        true (r_attn.y < r_comp.y && r_comp.y < r_goals.y);
      let m_click_world, _ =
        step m_pulse
          (Msg.Mouse_event
             (Keymap.Input.Left_press
                { col = r_world.x + 2 + 1; row = r_world.y + 2 + 1 }))
      in
      Alcotest.(check int) "#4: Clicking right column focuses Pulse World (pane 3)"
        3 m_click_world.nav.pane_index;
      let m_click_goals, _ =
        step m_click_world
          (Msg.Mouse_event
             (Keymap.Input.Left_press
                { col = r_goals.x + 2 + 1; row = r_goals.y + 1 + 1 }))
      in
      Alcotest.(check int) "#4: Clicking bottom-left focuses Pulse Goals (pane 2)"
        2 m_click_goals.nav.pane_index
  | _ -> Alcotest.fail "expected 4 Pulse pane rects");

  (* #5a & #5b: Tools_usage_calls summary-only scroll + Tool_dive 2-pane series scroll *)
  let buckets =
    List.init 40 (fun i ->
        {
          Wire_tool_series.start_unix = 1_795_200_000.0 +. float_of_int (i * 3600);
          activity =
            Wire_tool_series.Series_active
              { calls = i + 1; failures = 0; deferred = 0; p95_ms = 12.0 };
        })
  in
  let summary : Wire_tool_series.summary =
    {
      tool_filter = None;
      total_calls = 820;
      total_failures = 0;
      total_deferred = 0;
      p50_ms = Some 5.0;
      p95_ms = Some 12.0;
      failure_classes =
        {
          dependency_unavailable = 0;
          policy_rejection = 0;
          runtime_failure = 0;
          workflow_rejection = 0;
          operator_cancelled = 0;
          unclassified = 0;
        };
      series =
        {
          generated_at_unix = 1_795_254_000.0;
          bucket_width = `Hour;
          utc_offset_min = 0;
          buckets;
        };
    }
  in
  let m_tools_usage =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    let runtime =
      base.runtime
      |> Runtime_state.set_tab Nav.Runtime_tools_usage
      |> Runtime_state.set_tools_subview Runtime_state.Tools_usage_calls
      |> Runtime_tools_store.map_tool_usage (Tool_usage.publish ~observed_at:t0 summary)
    in
    { base with nav = { base.nav with workspace = Nav.Runtime }; runtime }
  in
  let m_tu_dn, _ = step_k m_tools_usage (key Keymap.Input.Down) in
  Alcotest.(check bool)
    "#5b: Tools_usage_calls scrolls using the selected report"
    true (m_tu_dn.runtime.scroll_offset > 0);
  let m_tu_clamped = Nav_clamp.clamp_for_pane m_tu_dn in
  Alcotest.(check int)
    "#5b: clamp_for_pane preserves Tools_usage_calls scroll_offset (no snap to 0)"
    m_tu_dn.runtime.scroll_offset m_tu_clamped.runtime.scroll_offset;

  let m_tool_dive =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    let runtime =
      base.runtime
      |> Runtime_tools_store.map_tool_usage (fun usage ->
        let query = Option.get (Tool_usage.for_tool usage "bash") in
        match Tool_usage.receive ~started_at:t0 ~observed_at:t0 ~inspector:(Some "bash")
                query (Ok {summary with tool_filter = Some "bash"}) usage with
        | Received next -> next
        | Ignored | Failed _ -> Alcotest.fail "the inspected tool did not receive its report")
    in
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Runtime;
          inspector = Some (Nav.Tool_inspector "bash");
          pane_index = 0;
        };
      runtime;
    }
  in
  Alcotest.(check int) "#5a: Tool_dive exposes 2 focusable panes" 2
    (Pane_layout.focusable_pane_count m_tool_dive);
  let m_td_tab, _ = step_k m_tool_dive (key Keymap.Input.Tab) in
  Alcotest.(check int) "#5a: Tab in Tool_dive focuses bucket series pane 1" 1
    m_td_tab.nav.pane_index;
  let m_td_dn, _ = step_k m_td_tab (key Keymap.Input.Down) in
  Alcotest.(check bool) "#5a: Down on Tool_dive pane 1 scrolls bucket table" true
    (m_td_dn.runtime.scroll_offset > 0);

  (* #6: Keepers zoomed & split preview reach right detail pane on Keeper_tool_calls *)
  let big_fields =
    List.init 40 (fun i -> (Printf.sprintf "k%02d" i, `String "val"))
  in
  let tc_page : Wire_keeper_tool_calls.keeper_tool_calls_page =
    {
      keeper = "alpha";
      count = 1;
      health = Some "healthy";
      stale_reason = None;
      entries =
        [
          {
            ts_unix = 1_795_252_000.0;
            tool = "bash";
            execution_id = Some "exec-1";
            tool_use_id = None;
            turn_kind = Some "direct";
            duration_ms = Some 10.0;
            outcome = Wire_keeper_tool_calls.Succeeded;
            failure_class = None;
            execution_mode = None;
            batch_index = None;
            batch_size = None;
            definition_source = Some "builtin";
            input = `Assoc big_fields;
            output = "{}";
            original_bytes = Some 512;
            truncated_to = None;
            file_target = None;
          };
        ];
    }
  in
  let m_kp_tc_base =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    let fleet =
      base.fleet
      |> Fleet_roster.apply_roster ~observed_at:t0
           (roster_of [ sample_keeper "alpha" ])
      |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace
    in
    let keeper_context =
      Keeper_context_store.apply_tool_calls ~observed_at:t0 ~keeper:"alpha"
        tc_page base.keeper_context
      |> Keeper_context_store.set_trace_section ~keeper:"alpha"
           Keeper_context_store.Trace_tool_calls
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers; pane_index = 0 };
      fleet;
      keeper_context;
    }
  in
  Alcotest.(check int)
    "#6: Keepers split with Keeper_tool_calls exposes 3 panes (Fleet/Calls/Detail)"
    3 (Pane_layout.focusable_pane_count m_kp_tc_base);
  let m_kp_p1, _ = step_k m_kp_tc_base (key Keymap.Input.Tab) in
  let m_kp_p2, _ = step_k m_kp_p1 (key Keymap.Input.Tab) in
  Alcotest.(check int) "#6: 2nd Tab focuses right call detail pane (2)" 2
    m_kp_p2.nav.pane_index;
  let m_kp_p2_dn, _ = step_k m_kp_p2 (key Keymap.Input.Down) in
  Alcotest.(check bool)
    "#6: Down on Keepers split pane 2 scrolls tool call detail" true
    ((Keeper_context_store.get_keeper ~keeper:"alpha" m_kp_p2_dn.keeper_context)
       .call_detail_scroll_offset
    > 0);
  let m_kp_zoomed =
    {
      m_kp_tc_base with
      nav = { m_kp_tc_base.nav with zoomed = true; pane_index = 0 };
    }
  in
  Alcotest.(check int)
    "#6: Keepers zoomed Keeper_tool_calls exposes 2 inner panes" 2
    (Pane_layout.focusable_pane_count m_kp_zoomed);
  let m_kp_z_tab, _ = step_k m_kp_zoomed (key Keymap.Input.Tab) in
  let m_kp_z_dn, _ = step_k m_kp_z_tab (key Keymap.Input.Down) in
  Alcotest.(check bool)
    "#6: Down on Keepers zoomed pane 1 scrolls tool call detail" true
    ((Keeper_context_store.get_keeper ~keeper:"alpha" m_kp_z_dn.keeper_context)
       .call_detail_scroll_offset
    > 0);

  (* #12: Non-destructive sidebar browsing preserves active inspector until Enter *)
  let m_in_dive =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 () in
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          inspector = Some (Nav.Verification_inspector "ver-keep");
        };
    }
  in
  let m_sb_open, _ = step_k m_in_dive (char_key "b") in
  let m_sb_dn, cmds_sb_dn = step_k m_sb_open (key Keymap.Input.Down) in
  Alcotest.(check bool) "#12: Sidebar Down preserves active inspector" true
    (Option.is_some (Model.active_inspector m_sb_dn));
  Alcotest.(check int) "#12: Sidebar Down emits 0 premature fetches" 0
    (List.length cmds_sb_dn);
  let m_sb_esc, _ = step_k m_sb_dn (key Keymap.Input.Escape) in
  Alcotest.(check bool) "#12: Esc from sidebar returns to untouched Verification_inspector"
    true
    (match Model.active_inspector m_sb_esc with
    | Some (Nav.Verification_inspector "ver-keep") -> true
    | _ -> false);

  (* #14a: Zoomed Goal Measure/Procedure scrolls via J/K *)
  let long_goal =
    let base_g = sample_goal ~id:"g-long" ~phase:Wire_goals.Executing () in
    let long_txt =
      String.concat "\n\n"
        (List.init 25 (fun i -> Printf.sprintf "Criterion paragraph %02d" i))
    in
    { base_g with measure = long_txt; procedure = long_txt }
  in
  let m_gd =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    let m_seeded =
      {
        base with
        work =
          Work_store.apply_planning ~observed_at:t0
            { goals = [ long_goal ]; tasks = [] }
            base.work;
      }
    in
    fst (Nav_jump.jump_to_goal ~zoomed:true m_seeded "g-long")
  in
  let m_gd_j, _ = step_k m_gd (char_key "J") in
  Alcotest.(check bool) "#14a: [J] in zoomed Goal scrolls Measure/Procedure down"
    true (m_gd_j.work.detail_scroll_offset > 0);
  let m_gd_k, _ = step_k m_gd_j (char_key "K") in
  Alcotest.(check int) "#14a: [K] in zoomed Goal scrolls Measure/Procedure back to 0"
    0 m_gd_k.work.detail_scroll_offset;

  (* #14b: Empty Work > Inbox scrolls Recent Decisions Audit (24h) *)
  let decisions =
    List.init 30 (fun i ->
        {
          Work_store.at_unix = 1_795_254_000.0 -. float_of_int (i * 60);
          kind = Work_store.Decision_tool_approved;
          target_id = Printf.sprintf "dec-%02d" i;
          keeper = Some "alpha";
          summary = Printf.sprintf "Approved %02d" i;
        })
  in
  let m_inb_empty =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:26 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work =
        {
          (Work_store.set_tab Nav.Work_inbox base.work) with
          recent_decisions_24h = decisions;
        };
    }
    |> Model.rebuild_attention
  in
  let m_inb_dn, _ = step_k m_inb_empty (key Keymap.Input.Down) in
  Alcotest.(check bool)
    "#14b: Down on empty Work_inbox scrolls Recent Decisions Audit table" true
    (m_inb_dn.work.detail_scroll_offset > 0);

  (* #14c: Body mouse wheel hit-tests hovered pane without stealing keyboard focus *)
  let td_rects = Pane_layout.pane_rects m_tool_dive in
  (match td_rects with
  | [ _; r_series ] ->
      let m_whl, _ =
        step m_tool_dive
          (Msg.Mouse_event
             (Keymap.Input.Wheel
                {
                  dir = Keymap.Input.Wheel_down;
                  col = r_series.x + 2 + 1;
                  row = r_series.y + 2 + 1;
                }))
      in
      Alcotest.(check bool)
        "#14c: Wheel over Tool_dive pane 1 scrolls series table while pane 0 is focused"
        true (m_whl.runtime.scroll_offset > 0);
      Alcotest.(check int)
        "#14c: Wheel over hovered pane preserves keyboard focus on pane 0" 0
        m_whl.nav.pane_index
  | _ -> Alcotest.fail "expected 2 Tool_dive rects");

  (* #15c: Overlay inline zoom in Incidents & Dive return path for Ask_answer *)
  let inc_store, _ =
    Incidents.push ~occurred_at_unix:1_795_254_000.0
      ~source:Health.Source_client_http
      ~summary:(Say.literal "Timeout") ~detail:"GET /health timed out"
      ~status:Health.Resolved Incidents.empty
  in
  let m_inc =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    {
      base with
      nav = { base.nav with overlay = Some Nav.Incidents };
      incidents = inc_store;
    }
  in
  let m_inc_zoom, _ = step_k m_inc (key Keymap.Input.Enter) in
  Alcotest.(check bool) "#15c: Enter in Incidents expands inline (no dive)" true
    (m_inc_zoom.incidents.zoomed
    && Option.is_none (Model.active_inspector m_inc_zoom)
    && Option.equal Nav.equal_overlay m_inc_zoom.nav.overlay (Some Nav.Incidents));
  let m_inc_back, _ = step_k m_inc_zoom (key Keymap.Input.Escape) in
  Alcotest.(check bool) "#15c: Esc collapses zoomed incident back to Incidents list"
    true
    ((not m_inc_back.incidents.zoomed)
    && Option.equal Nav.equal_overlay m_inc_back.nav.overlay (Some Nav.Incidents));

  let ask = sample_ask ~id:"ask-ret-1" ~keeper:"alpha" () in
  let m_ask_ov =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    {
      base with
      nav = { base.nav with overlay = Some Nav.Ask_answer };
      ask_modal = Some (Ask_modal_draft.ask_modal_for ask);
    }
  in
  let m_ask_chat, _ = step_k m_ask_ov (char_key "C") in
  let m_ask_back, _ = step_k m_ask_chat (key Keymap.Input.Escape) in
  Alcotest.(check bool)
    "#15c: Esc from Ask_answer [C] chat dive restores Ask_answer with modal intact"
    true
    (Option.equal Nav.equal_overlay m_ask_back.nav.overlay (Some Nav.Ask_answer)
    && Option.is_some m_ask_back.ask_modal);

  (* #15e: Infra > Code right_mode & Runtime > Addons catalog_mode exit on Esc *)
  let m_code_git =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 1 };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_code
        |> Infra_store.set_code_right_mode Infra_store.Code_git_status;
    }
  in
  let m_code_esc, _ = step_k m_code_git (key Keymap.Input.Escape) in
  Alcotest.(check bool) "#15e: Esc in Infra > Code exits Git mode back to Code_file"
    true
    (Infra_store.equal_code_right_mode m_code_esc.infra.code.right_mode
       Infra_store.Code_file);

  let m_addon_cat =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime };
      runtime =
        {
          (Runtime_state.set_tab Nav.Runtime_addons_browser base.runtime) with
          addon_view = Catalog;
        };
    }
  in
  let m_addon_esc, _ = step_k m_addon_cat (key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc returns to installed Add-ons"
    true (m_addon_esc.runtime.addon_view = Installations);

  (* #16a & #16c: Media_viewer via [M] on Artifacts, Window_revs pin via [D] on Memory *)
  let art : Wire_artifacts.artifact_entry =
    {
      id = "art-mv-1";
      revision = 1;
      title = "Media Test";
      summary = "";
      author = "alpha";
      created_at_unix = 1_795_254_000.0;
      body = { sha256 = "sha-mv-1"; bytes = 32; mime = "text/markdown" };
    }
  in
  let m_art =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_artifacts
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art ];
    }
  in
  let m_mv, _ = step_k m_art (char_key "M") in
  Alcotest.(check bool) "#16a: [M] on Knowledge > Artifacts opens Media_viewer"
    true
    (Option.equal Nav.equal_overlay m_mv.nav.overlay
       (Some (Nav.System_gate Nav.Media_viewer)));

  let mdiff : Wire_memory_diff.memory_diff =
    {
      scope = Wire_memory_diff.Scope_world;
      range =
        {
          window = Some "24h";
          from_rev = Some 1;
          to_rev = Some 4;
          end_total = None;
          from_unix = None;
          to_unix = None;
        };
      retrieval_heat =
        Some {
          hot = 0;
          warm = 0;
          cold = 0;
          never_retrieved = 0;
          total_events = 0;
          unreadable_event_lines = 0;
        };
      body =
        Wire_memory_diff.World_diff
          {
            counts =
              {
                total_claims_now = 1;
                added = 1;
                updated = 0;
                retracted = 0;
                incomplete_batches = 0;
                aborted_batches = 0;
              };
            history = None;
            unparseable_timestamps = 0;
            revisions = [];
            added = [];
            updated = [];
            retracted = [];
          };
    }
  in
  let m_mem =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    let k0 =
      Knowledge_state.empty
      |> Knowledge_store.set_tab Nav.Knowledge_memory
      |> Knowledge_memory_store.set_memory_diff ~keeper:None
           ~window:Knowledge_state.Window_24h
           (Observed.known ~observed_at:t0 mdiff)
    in
    { base with nav = { base.nav with workspace = Nav.Knowledge; pane_index = 1 }; knowledge = k0 }
  in
  let m_mem_d, _ = step_k m_mem (char_key "D") in
  Alcotest.(check bool) "#16c: [D] on Knowledge > Memory pins Window_revs and zooms in place"
    true
    (Option.is_none (Model.active_inspector m_mem_d)
    && m_mem_d.nav.zoomed
    && Knowledge_state.equal_memory_diff_window
         m_mem_d.knowledge.memory_diff_window
         (Knowledge_state.Window_revs { from_rev = 1; to_rev = 4 }));

  List.iter
    (fun kt ->
      let m_k =
        let base = Model.initial ~auth_session:Rbac.admin_session () in
        {
          base with
          nav = { base.nav with workspace = Nav.Keepers };
          fleet = Fleet_roster.set_keeper_dive_tab kt base.fleet;
        }
      in
      Alcotest.(check bool) "#17: active_menu_target maps keeper tab 1:1" true
        (Nav.equal_menu_target (Sidebar_layout.active_menu_target m_k)
           (Nav.Menu_keeper_tab kt)))
    Nav.all_keeper_tabs;

  (* Work > Pipeline cannot submit a verdict before observing the verification queue. *)
  let m_wp_empty =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 1 };
      work = Work_store.set_tab Nav.Work_pipeline base.work;
    }
  in
  let m_wp_a, cmds = step_k m_wp_empty (char_key "a") in
  Alcotest.(check bool) "an unread queue cannot emit a verification verdict" true
    (m_wp_a.work.verifications = Observed.unreported
     && not (List.exists (function
          | Cmd.Http_post { req = Cmd.Post_verification_verdict _; _ } -> true
          | _ -> false) cmds));

  (* #18d: Tools_keeper_skills pane 0 preserves scroll_offset when pane 1 skills is empty *)
  let tools_owner = sample_keeper "alpha" in
  let tools_snap : Wire_tool_catalog.tools_dashboard_snapshot =
    {
      entries = [];
      total_calls = 0;
      distinct_tools_called = 0;
      registered_count = 35;
      effective_keeper_surface =
        Some
          (Wire_tool_catalog.Keeper_surface_available
             {
               keeper_name = tools_owner.name;
               runtime_id = "rt-1";
               tool_delivery = "inline";
               tool_surface_bytes = 1024;
               skill_tool_surface_bytes = 0;
               skill_discovery_bytes = 0;
               skill_body_bytes = 0;
               tool_surface_sha256 = None;
               tools =
                 List.init 35 (fun i ->
                     {
                       Wire_tool_catalog.name = Printf.sprintf "tool_%02d" i;
                       origin = "builtin";
                     });
               skills_left_out = [];
               lane_addon_conflicts = [];
             });
    }
  in
  let tools_model keepers =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:26 () in
    let fleet = Fleet_roster.apply_roster ~observed_at:t0 (roster_of keepers) base.fleet in
    let runtime =
      {
        (base.runtime
        |> Runtime_state.set_tab Nav.Runtime_tools_usage
        |> Runtime_state.set_tools_subview Runtime_state.Tools_keeper_skills
        |> Runtime_tools_store.apply_tools_dashboard ~observed_at:t0 tools_snap)
        with
        scroll_offset = 3;
      }
    in
    { base with nav = { base.nav with workspace = Nav.Runtime; pane_index = 0 }; fleet; runtime }
  in
  let m_tks_clamped = Nav_clamp.clamp_for_pane (tools_model [ tools_owner ]) in
  Alcotest.(check (option string)) "the roster selects the loaded surface owner"
    (Some tools_owner.name) (Model.tools_surface_keeper m_tks_clamped);
  Alcotest.(check int)
    "#18d: Tools_keeper_skills pane 0 clamp_for_pane keeps scroll_offset=3" 3
    m_tks_clamped.runtime.scroll_offset;
  List.iter
    (fun (keepers, selected) ->
      let clamped = Nav_clamp.clamp_for_pane (tools_model keepers) in
      Alcotest.(check (option string)) "the snapshot cannot nominate its own Keeper"
        selected (Model.tools_surface_keeper clamped);
      Alcotest.(check int) "an unselected surface cannot retain a tools scroll"
        0 clamped.runtime.scroll_offset)
    [ [], None; [ sample_keeper "bravo" ], Some "bravo" ];

  (* #20b & #20c: Verification_inspector tab resets on open_inspector; has_active_memory_reading is scoped *)
  let m_vtab =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      work =
        Work_store.set_verification_dive_tab Work_store.Verif_tab_rocq base.work;
    }
  in
  let m_vdive, _ =
    Nav_open.open_inspector m_vtab (Nav.Verification_inspector "v-1")
  in
  Alcotest.(check bool)
    "#20b: open_inspector Verification_inspector resets tab to Verif_tab_evidence" true
    (Work_store.equal_verification_dive_tab m_vdive.work.verification_dive_tab
       Work_store.Verif_tab_evidence);
  let fake_reading =
    Knowledge_state.Reading_diff_item
      {
        keeper = Some "other-keeper";
        item =
          Knowledge_state.World_added
            {
              seq = 1;
              batch_id = "b-1";
              fact_id = "f-1";
              summary = "claim";
              recorded_at = "2026-01-01T00:00:00Z";
              claim_id = None; author_keeper = None;
              claim_text = None;
              payload = `Null;
            };
      }
  in
  let m_stale_mr =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      knowledge = Knowledge_memory_store.open_memory_reading fake_reading base.knowledge;
    }
  in
  Alcotest.(check bool)
    "#20c: has_active_memory_reading is false outside Memory scope" false
    (Pane_layout.has_active_memory_reading m_stale_mr)

let test_ungrouped_dash_prefix_keepers_stay_in_other_across_fleet_spend_palette () =
  let ungrouped name =
    { (sample_keeper name) with group = None; company = "Other" }
  in
  let ks =
    [
      ungrouped "foo-a";
      ungrouped "foo-b";
      grouped_keeper ~group:"Platform" "eng-1";
    ]
  in
  let fleet = Fleet_roster.apply_keepers ~observed_at:t0 ks Fleet_state.empty in
  let groups = Fleet_roster.company_groups fleet in
  Alcotest.(check (list string))
    "Fleet company_groups keeps shared dash-prefix ungrouped keepers in Other"
    [ "Platform"; "Other" ]
    (List.map (fun (g : Keeper_companies.company_group) -> g.company) groups);
  let rt = Runtime_spend_store.sync_keeper_companies ks Runtime_state.empty in
  Alcotest.(check (list (pair string (option string))))
    "Runtime_spend_store maps ungrouped dash-prefix keepers to Other"
    [
      ("foo-a", Some "Other");
      ("foo-b", Some "Other");
      ("eng-1", Some "Platform");
    ]
    (List.map
       (fun name -> (name, Runtime_state.String_map.find_opt name rt.keeper_companies))
       [ "foo-a"; "foo-b"; "eng-1" ]);
  let m =
    { (Model.initial ~auth_session:Rbac.admin_session ()) with fleet; runtime = rt }
  in
  let company_titles =
    Palette_search.palette_entries m
    |> List.filter_map (fun (e : Palette_search.palette_entry) ->
           match e.section with
           | Palette_search.Pal_sec_companies -> Some e.title
           | Palette_search.Pal_sec_commands
           | Palette_search.Pal_sec_workspaces
           | Palette_search.Pal_sec_keepers
           | Palette_search.Pal_sec_goals_tasks
           | Palette_search.Pal_sec_board_wiki
           | Palette_search.Pal_sec_sandboxes
           | Palette_search.Pal_sec_settings
           | Palette_search.Pal_sec_slash -> None)
  in
  Alcotest.(check (list string))
    "Palette company entries list server groups and Other without synthetic prefix group"
    [ "Platform"; "Other" ]
    company_titles

let suites =
  [ ( "arrow_navigation"
    , [ Alcotest.test_case "Fix 1: Keepers grouped visual order, collapse & poll/mode re-sync"
            `Quick test_nav_fix1_keepers_grouped_order_collapse_and_resync
      ; Alcotest.test_case "Ungrouped dash-prefix keepers stay in Other across Fleet, Spend & Palette"
            `Quick test_ungrouped_dash_prefix_keepers_stay_in_other_across_fleet_spend_palette
      ; Alcotest.test_case "Fix 7: Smooth symmetric viewport scrolling across all stores"
            `Quick test_nav_fix7_symmetric_viewport_scrolling_all_stores
      ; Alcotest.test_case "Left/Right sub-tab cycling & composer/Settings guards"
            `Quick test_nav_left_right_subtab_cycling_and_guards
      ; Alcotest.test_case "P2 #4: Grouped views restore header row 0 on return to index 0 / Home"
            `Quick test_p2_grouped_top_header_row0_restoration
      ; Alcotest.test_case "P2 #5: Schedules/Attention independent symmetric scroll & filter_focused guard"
            `Quick test_p2_schedules_attention_scroll_and_filter_guard
      ; Alcotest.test_case "Unified navigation: Left Sidebar, Tab focus ring, live preview, Palette & mouse"
            `Quick test_unified_navigation_sidebar_focus_ring_and_mouse
      ] )
  ; ( "panes"
    , [ Alcotest.test_case
            "Layer 2: pane geometry, scroll, sidebar, wayfinding & orphan fixes"
            `Quick test_layer2_pane_scroll_nav_wayfinding
      ] )
  ]
