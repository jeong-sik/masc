open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture

(* ---------- Wave 2: Automated 100% Menu Reachability Matrix & Zero-Collision Proof ---------- *)

let test_wave2_100pct_menu_reachability_matrix () =
  (* 0. Keymap.collisions SSOT must be empty across all scopes *)
  Alcotest.(check int) "Keymap.collisions () = []" 0
    (List.length (Keymap.collisions ()));
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let step_keys m keys =
    List.fold_left (fun cur ev -> fst (step cur ev)) m keys
  in
  (* 1. Keyboard reachability from initial startup state:
        - ALL 6 workspaces via '1'..'6'
        - ALL 5 Work tabs via '2' + ']'*n
        - ALL 4 Knowledge tabs via '3' + ']'*n
        - ALL 3 Keepers fleet modes via '4' + ']'*n
        - ALL Keeper tabs in BOTH Split right pane ('4' + Tab + ']'*n) AND Focus Mode ('4' + Enter + ']'*n)
        - ALL 6 Runtime tabs via '5' + ']'*n
        - ALL 3 Infra tabs via '6' + ']'*n
        - ALL overlays: Settings (all 7 tabs via ',' + ']'*n), Incidents ('I'),
          Queue_context (all 3 tabs via Ctrl+T + ']'*n), Help ('?'), Palette (Ctrl+K) *)
  let reached_ws = ref [] in
  List.iteri
    (fun idx _ws ->
      record_case ();
      let m' = step_keys base [ char_key (Int.to_string (idx + 1)) ] in
      if not (List.exists (Nav.equal_workspace m'.nav.workspace) !reached_ws) then
        reached_ws := m'.nav.workspace :: !reached_ws)
    Nav.all_workspaces;
  Alcotest.(check int) "100% of 6 workspaces reachable via 1..6"
    (List.length Nav.all_workspaces) (List.length !reached_ws);

  let reach_subtabs ~start_key ~count ~extract ~equal =
    let m0 = step_keys base start_key in
    let seen = ref [ extract m0 ] in
    let cur = ref m0 in
    for _ = 1 to count - 1 do
      record_case ();
      cur := fst (step !cur (char_key "]"));
      let v = extract !cur in
      if not (List.exists (equal v) !seen) then seen := v :: !seen
    done;
    List.length !seen
  in
  Alcotest.(check int) "100% of 5 Work tabs reachable via keyboard"
    (List.length Nav.all_work_tabs)
    (reach_subtabs ~start_key:[ char_key "2" ]
       ~count:(List.length Nav.all_work_tabs)
       ~extract:(fun m -> m.work.active_tab)
       ~equal:Nav.equal_work_tab);
  Alcotest.(check int) "100% of 4 Knowledge tabs reachable via keyboard"
    (List.length Nav.all_knowledge_tabs)
    (reach_subtabs ~start_key:[ char_key "3" ]
       ~count:(List.length Nav.all_knowledge_tabs)
       ~extract:(fun m -> m.knowledge.active_tab)
       ~equal:Nav.equal_knowledge_tab);
  Alcotest.(check int) "100% of 4 Keepers fleet modes reachable via keyboard"
    (List.length Nav.all_keepers_fleet_modes)
    (reach_subtabs ~start_key:[ char_key "4" ]
       ~count:(List.length Nav.all_keepers_fleet_modes)
       ~extract:(fun m -> m.fleet.fleet_mode)
       ~equal:Nav.equal_keepers_fleet_mode);
  Alcotest.(check int) "100% of 7 Keeper tabs reachable in Keepers Split pane 1"
    (List.length Nav.all_keeper_tabs)
    (reach_subtabs
       ~start_key:[ char_key "4"; mk_key Keymap.Input.Tab ]
       ~count:(List.length Nav.all_keeper_tabs)
       ~extract:(fun m -> m.fleet.keeper_dive_tab)
       ~equal:Nav.equal_keeper_tab);
  Alcotest.(check int) "100% of Keeper tabs reachable in full-screen Keepers Focus Mode"
    (List.length Nav.all_keeper_tabs)
    (reach_subtabs
       ~start_key:[ char_key "4"; mk_key Keymap.Input.Enter ]
       ~count:(List.length Nav.all_keeper_tabs)
       ~extract:(fun m -> m.fleet.keeper_dive_tab)
       ~equal:Nav.equal_keeper_tab);
  Alcotest.(check int) "100% of 6 Runtime tabs reachable via keyboard"
    (List.length Nav.all_runtime_tabs)
    (reach_subtabs ~start_key:[ char_key "5" ]
       ~count:(List.length Nav.all_runtime_tabs)
       ~extract:(fun m -> m.runtime.active_tab)
       ~equal:Nav.equal_runtime_tab);
  Alcotest.(check int) "100% of 3 Infra tabs reachable via keyboard"
    (List.length Nav.all_infra_tabs)
    (reach_subtabs ~start_key:[ char_key "6" ]
       ~count:(List.length Nav.all_infra_tabs)
       ~extract:(fun m -> m.infra.active_tab)
       ~equal:Nav.equal_infra_tab);
  Alcotest.(check int) "100% of 7 Settings tabs reachable via keyboard"
    (List.length Nav.all_settings_tabs)
    (reach_subtabs ~start_key:[ char_key "," ]
       ~count:(List.length Nav.all_settings_tabs)
       ~extract:(fun m -> m.config.active_tab)
       ~equal:Nav.equal_settings_tab);
  Alcotest.(check int) "100% of 3 Queue_context drawer tabs reachable via Ctrl+T"
    3
    (reach_subtabs
       ~start_key:[ char_key ~ctrl:true "t" ]
       ~count:3
       ~extract:(fun m ->
         match m.nav.overlay with
         | Some (Nav.Queue_context tab) -> tab
         | _ -> Nav.Drawer_queue)
       ~equal:Nav.equal_queue_context_tab);
  Alcotest.(check bool) "Incidents overlay reachable via I" true
    (Option.equal Nav.equal_overlay
       (step_keys base [ char_key ~shift:true "I" ]).nav.overlay
       (Some Nav.Incidents));
  Alcotest.(check bool) "Help overlay reachable via ?" true
    (Option.equal Nav.equal_overlay
       (step_keys base [ char_key "?" ]).nav.overlay
       (Some Nav.Help));
  Alcotest.(check bool) "Palette overlay reachable via Ctrl+K" true
    (Option.equal Nav.equal_overlay
       (step_keys base [ char_key ~ctrl:true "k" ]).nav.overlay
       (Some Nav.Palette));

  (* 2. Left Navigation Sidebar 100% reachability sweep: 'b' + Down*n + Enter for EVERY menu item! *)
  let menu_items = Nav.all_menu_items in
  let n_menu = List.length menu_items in
  Alcotest.(check int) "Left Navigation Sidebar has all 34 unified targets" 34
    n_menu;
  let has_menu_target pred =
    List.exists (fun (it : Nav.menu_item) -> pred it.target) menu_items
  in
  Alcotest.(check bool) "Sidebar includes Menu_account" true
    (has_menu_target (function Nav.Menu_account -> true | _ -> false));
  Alcotest.(check bool) "Sidebar includes Work_harness" true
    (has_menu_target (function Nav.Menu_work Nav.Work_harness -> true | _ -> false));
  Alcotest.(check bool) "Sidebar includes Infra_code" true
    (has_menu_target (function Nav.Menu_infra Nav.Infra_code -> true | _ -> false));
  Alcotest.(check bool) "Sidebar includes Keeper_trace" true
    (has_menu_target (function Nav.Menu_keeper_tab Nav.Keeper_trace -> true | _ -> false));
  Alcotest.(check bool) "Sidebar includes Keeper_identity" true
    (has_menu_target (function Nav.Menu_keeper_tab Nav.Keeper_identity -> true | _ -> false));
  let m_rail_focused, _ = step base (char_key "b") in
  Alcotest.(check bool) "'b' focuses auto-docked Left Sidebar" true
    (Sidebar_layout.sidebar_visible m_rail_focused && Sidebar_layout.sidebar_has_focus m_rail_focused);
  let m_rail_esc, _ = step m_rail_focused (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc unfocuses Left Sidebar back to main pane" false
    (Sidebar_layout.sidebar_has_focus m_rail_esc);
  List.iteri
    (fun idx (item : Nav.menu_item) ->
      record_case ();
      let m_start =
        {
          base with
          nav =
            {
              base.nav with
              sidebar_open = Some true;
              sidebar_focused = true;
              sidebar_cursor = 0;
              sidebar_scroll = 0;
            };
        }
      in
      let downs = List.init idx (fun _ -> mk_key Keymap.Input.Down) in
      let m_at = step_keys m_start downs in
      let m_jumped, _ = step m_at (mk_key Keymap.Input.Enter) in
      Alcotest.(check bool)
        (Printf.sprintf "Sidebar item #%d Enter unfocuses sidebar" idx)
        false (Sidebar_layout.sidebar_has_focus m_jumped);
      match item.target with
      | Nav.Menu_pulse ->
          Alcotest.(check bool) "Sidebar jumps to Pulse" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Pulse)
      | Nav.Menu_work tab ->
          Alcotest.(check bool) "Sidebar jumps to Work tab" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Work
             && Nav.equal_work_tab m_jumped.work.active_tab tab)
      | Nav.Menu_knowledge tab ->
          Alcotest.(check bool) "Sidebar jumps to Knowledge tab" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Knowledge
             && Nav.equal_knowledge_tab m_jumped.knowledge.active_tab tab)
      | Nav.Menu_keepers ->
          Alcotest.(check bool) "Sidebar jumps to Keepers" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Keepers)
      | Nav.Menu_keeper_tab tab ->
          Alcotest.(check bool) "Sidebar jumps to Keepers split/dive tab" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Keepers
             && Nav.equal_keeper_tab m_jumped.fleet.keeper_dive_tab tab)
      | Nav.Menu_runtime tab ->
          Alcotest.(check bool) "Sidebar jumps to Runtime tab" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Runtime
             && Nav.equal_runtime_tab m_jumped.runtime.active_tab tab)
      | Nav.Menu_infra tab ->
          Alcotest.(check bool) "Sidebar jumps to Infra tab" true
            (Nav.equal_workspace m_jumped.nav.workspace Nav.Infra
             && Nav.equal_infra_tab m_jumped.infra.active_tab tab)
      | Nav.Menu_settings ->
          Alcotest.(check bool) "Sidebar opens Settings" true
            (match m_jumped.nav.overlay with
             | Some (Nav.Settings _) -> true
             | _ -> false)
      | Nav.Menu_account ->
          Alcotest.(check bool) "Sidebar opens Account" true
            (Option.equal Nav.equal_overlay m_jumped.nav.overlay
               (Some Nav.Account))
      | Nav.Menu_incidents ->
          Alcotest.(check bool) "Sidebar opens Incidents" true
            (Option.equal Nav.equal_overlay m_jumped.nav.overlay
               (Some Nav.Incidents))
      | Nav.Menu_queue_context ->
          Alcotest.(check bool) "Sidebar opens Queue/Context drawer" true
            (match m_jumped.nav.overlay with
             | Some (Nav.Queue_context _) -> true
             | _ -> false)
      | Nav.Menu_help ->
          Alcotest.(check bool) "Sidebar opens Help" true
            (Option.equal Nav.equal_overlay m_jumped.nav.overlay (Some Nav.Help)))
    menu_items;

  (* 3. Compact drawer toggle: at cols=100 (<132), 'b' opens & focuses drawer, Esc closes *)
  let m_cmp = populated_model ~cols:100 ~rows:30 ~lang:Say.Lang_en () in
  Alcotest.(check bool) "Compact (<132) starts with sidebar hidden" false
    (Sidebar_layout.sidebar_visible m_cmp);
  let m_cmp_open, _ = step m_cmp (char_key "b") in
  Alcotest.(check bool) "Compact 'b' opens & focuses floating drawer" true
    (Sidebar_layout.sidebar_drawer_open m_cmp_open && Sidebar_layout.sidebar_has_focus m_cmp_open);
  let m_cmp_closed, _ = step m_cmp_open (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Compact Esc closes floating drawer" false
    (Sidebar_layout.sidebar_visible m_cmp_closed || Sidebar_layout.sidebar_has_focus m_cmp_closed);

  (* 4. Zero Space collisions on Board / Memory / Pipeline *)
  let m_board =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge =
        Knowledge_store.set_tab Nav.Knowledge_board base.knowledge
        |> Knowledge_board_store.apply_board_hearths ~observed_at:t0
             [ { name = "ops"; count = 3 }; { name = "goals"; count = 2 } ];
    }
  in
  let sig0 = m_board.knowledge.board_signal_only in
  let m_b_sp, _ = step m_board (char_key " ") in
  Alcotest.(check bool) "Board Space does NOT mutate signal_only" sig0
    m_b_sp.knowledge.board_signal_only;
  let m_b_s, _ = step m_board (char_key "s") in
  Alcotest.(check bool) "Board [s] toggles signal_only" (not sig0)
    m_b_s.knowledge.board_signal_only;
  let m_b_sort, _ = step m_board (char_key ~shift:true "S") in
  Alcotest.(check bool) "Board [S] cycles sort_by" true
    (not
       (Wire_board.equal_board_sort m_b_sort.knowledge.board_sort_by
          m_board.knowledge.board_sort_by));
  let m_b_h, _ = step m_board (char_key "h") in
  Alcotest.(check (option string)) "Board [h] cycles hearth from live hearths"
    (Some "ops") m_b_h.knowledge.board_hearth;

  let m_mem =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
    }
  in
  let m_mem_w, _ = step m_mem (char_key "w") in
  Alcotest.(check bool) "Memory [w] cycles window (24h -> 7d)" true
    (not
       (Knowledge_state.equal_memory_diff_window
          m_mem.knowledge.memory_diff_window m_mem_w.knowledge.memory_diff_window));
  let m_mem_m, _ = step m_mem (char_key "m") in
  Alcotest.(check bool) "Memory [m] toggles World vs Keeper scope" true
    (Option.is_some m_mem_m.knowledge.memory_diff_keeper);
  let m_mem_down = { m_mem with knowledge = { m_mem.knowledge with selected_index = 1 } } in
  let m_mem_k, _ = step m_mem_down (char_key "k") in
  Alcotest.(check bool) "Memory [k] moves UP instead of toggling scope" true
    (Option.is_none m_mem_k.knowledge.memory_diff_keeper
     && m_mem_k.knowledge.selected_index <= m_mem_down.knowledge.selected_index);
  Alcotest.(check int) "Keymap.collisions () = [] after Toggle_memory_scope -> m" 0
    (List.length (Keymap.collisions ()));
  Alcotest.(check string) "Get_keeper_tool_result forwards optional source_id"
    "/api/v1/keepers/alpha/tool-result?execution_id=exec-1&offset=10&max_bytes=4096&source_id=src-9"
    (Cmd.get_request_path
       (Cmd.Get_keeper_tool_result
          {
            keeper = "alpha";
            execution_id = "exec-1";
            offset = Some 10;
            max_bytes = Some 4096;
            source_id = Some "src-9";
          }));
  let pre_lines =
    Masc_tui_ui.Html_doc.render_lines
      ~theme:(Theme.of_preset base.theme_preset)
      ~width:60 ~lang:Say.Lang_en
      "<pre>    indented   code</pre><table><tr><th>A\x1b[31mB</th></tr></table>"
  in
  let pre_all =
    String.concat "\n"
      (List.map (fun (l : Masc_tui_ui.Html_doc.rendered_line) -> l.text) pre_lines)
  in
  let has_sub ~needle hay =
    let nl = String.length needle and hl = String.length hay in
    let rec loop i =
      if i + nl > hl then false
      else if String.equal (String.sub hay i nl) needle then true
      else loop (i + 1)
    in
    nl = 0 || loop 0
  in
  Alcotest.(check bool) "Html_doc table sanitizes ESC control sequences" false
    (has_sub ~needle:"\x1b" pre_all);

  let m_pipe =
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work = Work_store.set_tab Nav.Work_pipeline base.work;
    }
  in
  let v0 = m_pipe.work.verification_view in
  let m_pipe_v, _ = step m_pipe (char_key "v") in
  Alcotest.(check bool) "Work Pipeline [v] toggles verification_view" true
    (m_pipe_v.work.verification_view <> v0);

  (* 5. #402 Post-Review Parity Regressions *)
  (* 5a. Compact drawer Tab closes floating drawer (<132 cols) *)
  let m_cmp_tab, _ = step m_cmp_open (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "Compact Tab closes floating drawer" false
    (Sidebar_layout.sidebar_visible m_cmp_tab || Sidebar_layout.sidebar_has_focus m_cmp_tab);

  (* 5b. armed_vote cleared on switch_workspace and Board [Enter] zoom *)
  let m_armed, _ = step m_board (char_key "+") in
  Alcotest.(check bool) "first '+' arms board vote" true
    (Option.is_some m_armed.knowledge.armed_vote);
  let m_sw, _ = step m_armed (char_key "1") in
  Alcotest.(check bool) "switch_workspace clears armed_vote" true
    (Option.is_none m_sw.knowledge.armed_vote);
  let m_dive_clr, _ = step m_armed (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Board [Enter] zoom clears armed_vote" true
    (Option.is_none m_dive_clr.knowledge.armed_vote);

  (* 5c. Artifact checks keyed by (id, revision) *)
  let k_chks =
    Knowledge_documents_store.apply_artifact_checks ~observed_at:t0
      {
        checks =
          [
            {
              id = "artifact-00112233445566778899aabbccddeeff";
              revision = 2;
              body_sha256 = "aaaa";
              checked = true;
              change_id = "check-00112233445566778899aabbccddeeff";
              changed_by = "op";
              changed_at = "2026-11-23T05:00:00Z";
            };
          ];
        unreadable = [];
      }
      base.knowledge
  in
  let has_check revision =
    match
      Knowledge_documents_store.artifact_check_for
        ~id:"artifact-00112233445566778899aabbccddeeff" ~revision k_chks
    with
    | Knowledge_documents_store.Check_known check -> Option.is_some check
    | Knowledge_documents_store.Check_unreadable _
    | Knowledge_documents_store.Check_not_read ->
        Alcotest.fail "the listing was read in full"
  in
  Alcotest.(check bool) "artifact check matches revision 2" true (has_check 2);
  Alcotest.(check bool) "artifact check does NOT match revision 1" false
    (has_check 1);

  (* 5d. 404 absence caching prevents re-fetch loops on Keeper Context *)
  let kc0 =
    Keeper_context_store.empty
    |> Keeper_context_store.mark_provider_input_absent ~keeper:"alpha"
         ~turn_ref:"trace#1"
    |> Keeper_context_store.mark_cache_outcome_absent ~keeper:"alpha"
         ~turn_ref:"trace#1"
    |> Keeper_context_store.mark_turn_transcript_absent ~keeper:"alpha"
         ~turn_ref:"trace#1"
  in
  let ks_a = Keeper_context_store.get_keeper ~keeper:"alpha" kc0 in
  Alcotest.(check bool) "404 marks provider_input absent for turn_ref" true
    (Option.equal String.equal ks_a.absent_provider_input_ref (Some "trace#1"));
  Alcotest.(check bool) "404 marks cache_outcome absent for turn_ref" true
    (Option.equal String.equal ks_a.absent_cache_outcome_ref (Some "trace#1"));
  Alcotest.(check bool) "404 marks turn_transcript absent for turn_ref" true
    (Option.equal String.equal ks_a.absent_transcript_ref (Some "trace#1"));

  (* 5e. Unbind_connector asks on the first U and sends the selected binding's
     channel_id and Keeper on the second *)
  let m_conn =
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime; pane_index = 0 };
      runtime = Runtime_state.set_tab Nav.Runtime_connectors base.runtime;
    }
  in
  let m_conn_asked, unbind_ask_cmds = step m_conn (char_key ~shift:true "U") in
  Alcotest.(check bool) "first U on a connector sends no unbind" false
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_connector_unbind _; _ } -> true
         | _ -> false)
       unbind_ask_cmds);
  let _, unbind_cmds = step m_conn_asked (char_key ~shift:true "U") in
  Alcotest.(check bool) "Unbind_connector sends real configured_bindings channel_id"
    true
    (List.exists
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_connector_unbind
                   {
                     connector = "telegram-eng";
                     target = Wire_connectors.Channel_target "C01ENG";
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       unbind_cmds);

  (* 5e-2. The second U sends only while the window is open, and only for the
     binding the first U asked about: the request and the stored arm say so. *)
  let u_at ns m =
    Update.step ~now:(Clock.Mono.of_ns ns) m
      (Msg.Key_event (char_key ~shift:true "U"))
  in
  let sends_any_unbind cmds =
    has_cmd
      (function
        | Cmd.Http_post { req = Cmd.Post_connector_unbind _; _ } -> true
        | _ -> false)
      cmds
  in
  let sends_unbind_naming expected cmds =
    has_cmd
      (function
        | Cmd.Http_post
            {
              req =
                Cmd.Post_connector_unbind
                  {
                    connector = "telegram-eng";
                    target = Wire_connectors.Channel_target "C01ENG";
                    keeper_name = sent;
                  };
              _;
            } ->
            String.equal sent expected
        | _ -> false)
      cmds
  in
  let rebound_to keeper_name (m : Model.t) =
    let rows =
      List.map
        (fun (row : Wire_connectors.connector_row) ->
          if String.equal row.Wire_connectors.connector_id "telegram-eng" then
            {
              row with
              Wire_connectors.configured_bindings =
                Some
                  (Wire_connectors.Bindings_read
                     [
                       {
                         Wire_connectors.target = Wire_connectors.Channel_target "C01ENG";
                         keeper_name;
                         stance = None;
                       };
                     ]);
            }
          else row)
        (Runtime_connectors_store.filtered_connectors m.Model.runtime)
    in
    {
      m with
      Model.runtime =
        Runtime_connectors_store.apply_connectors ~observed_at:t0 rows m.Model.runtime;
    }
  in
  Alcotest.(check bool) "first U stores the arm" true
    (Option.is_some m_conn_asked.Model.unbind_armed);
  (* [step] pressed the first U at t0, 1 s on this clock. *)
  let m_in_window, in_window_cmds = u_at 3_400_000_000L m_conn_asked in
  Alcotest.(check bool) "second U 2.4 s later unbinds the Keeper the row names"
    true
    (sends_unbind_naming "alpha" in_window_cmds);
  Alcotest.(check bool) "the sent unbind clears the arm" true
    (Option.is_none m_in_window.Model.unbind_armed);
  let m_late, late_cmds = u_at 3_500_000_000L m_conn_asked in
  Alcotest.(check bool) "second U 2.5 s later sends no unbind" false
    (sends_any_unbind late_cmds);
  Alcotest.(check bool) "second U 2.5 s later arms again" true
    (Option.is_some m_late.Model.unbind_armed);
  let m_rebound = rebound_to "beta" m_conn_asked in
  let m_rebound_asked, rebound_ask_cmds =
    step m_rebound (char_key ~shift:true "U")
  in
  Alcotest.(check bool)
    "second U sends no unbind when the channel went to another Keeper" false
    (sends_any_unbind rebound_ask_cmds);
  Alcotest.(check bool) "that second U arms for the new Keeper" true
    (Option.is_some m_rebound_asked.Model.unbind_armed);
  let _, rebound_cmds = step m_rebound_asked (char_key ~shift:true "U") in
  Alcotest.(check bool) "third U unbinds the new Keeper" true
    (sends_unbind_naming "beta" rebound_cmds);

  (* 5e-3. Tab to the binding list, move down, and U cuts that row. Moving to
     another connector starts its list at the first row again. *)
  let key_step m k = fst (step m (mk_key k)) in
  let m_second_row =
    key_step (key_step m_conn Keymap.Input.Tab) Keymap.Input.Down
  in
  Alcotest.(check int) "Down on the binding pane selects the second binding" 1
    m_second_row.Model.runtime.connector_binding_selected_index;
  let m_second_asked, _ = step m_second_row (char_key ~shift:true "U") in
  let _, second_cmds = step m_second_asked (char_key ~shift:true "U") in
  Alcotest.(check bool) "U unbinds the selected binding" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_connector_unbind
                   {
                     connector = "telegram-eng";
                     target = Wire_connectors.Channel_target "C02OPS";
                     keeper_name = "gamma";
                   };
               _;
             } ->
             true
         | _ -> false)
       second_cmds);
  let m_back_on_list =
    fst (step m_second_row (mk_key ~shift:true Keymap.Input.Tab))
  in
  let m_other_connector = key_step m_back_on_list Keymap.Input.Down in
  Alcotest.(check int) "the connector moved" 1
    m_other_connector.Model.runtime.connector_selected_index;
  Alcotest.(check int) "its binding list starts at the first row" 0
    m_other_connector.Model.runtime.connector_binding_selected_index;
  (* A server row is cut by its server id; the channel unbind body would name
     a channel that does not exist. *)
  let m_server_row =
    key_step (key_step m_other_connector Keymap.Input.Tab) Keymap.Input.Down
  in
  let m_server_asked, _ = step m_server_row (char_key ~shift:true "U") in
  let _, server_cmds = step m_server_asked (char_key ~shift:true "U") in
  Alcotest.(check bool) "U on a server row unbinds that server" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_connector_unbind
                   {
                     connector = "discord-ops";
                     target = Wire_connectors.Server_target "5544";
                     keeper_name = "alpha";
                   };
               _;
             } ->
             true
         | _ -> false)
       server_cmds);
  let m_unreadable = key_step m_other_connector Keymap.Input.Down in
  let m_unreadable_asked, unreadable_cmds =
    step m_unreadable (char_key ~shift:true "U")
  in
  Alcotest.(check bool) "an unreadable binding store sends no unbind" false
    (sends_any_unbind unreadable_cmds);
  Alcotest.(check bool) "an unreadable binding store arms nothing" true
    (Option.is_none m_unreadable_asked.Model.unbind_armed);

  (* 5f. Harness_overrule dive callsites refuse empty modal when no 64-hex verdict is linked,
     and reject 63-hex & task IDs while accepting exact 64-hex *)
  let m_vdive_check =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          inspector = Some (Nav.Verification_inspector "req-1");
        };
    }
  in
  let m_tdive_check, _ = Nav_jump.jump_to_task ~zoomed:true base "task-9" in
  List.iter
    (fun (label, m_src, k_ev) ->
      let m_o, _ = step m_src k_ev in
      Alcotest.(check bool) label true
        (Option.is_none m_o.nav.overlay && Option.is_some m_o.toast))
    [
      ("Verification_inspector [h] warns instead of opening empty modal", m_vdive_check, char_key "h");
      ("Verification_inspector [X] warns instead of opening empty modal", m_vdive_check, char_key ~shift:true "X");
      ("Zoomed Work > Tasks [h] warns instead of opening empty modal", m_tdive_check, char_key "h");
      ("Zoomed Work > Tasks [X] warns instead of opening empty modal", m_tdive_check, char_key ~shift:true "X");
    ];
  let open_overrule hash_val =
    let m_ho, _ =
      Nav_forms.open_inline_modal base (Nav.Harness_overrule hash_val)
    in
    {
      m_ho with
      inline_modal =
        Option.map
          (Modal_form.modal_update_active_field (fun _ -> "override"))
          m_ho.inline_modal;
    }
  in
  let hash63 = String.make 63 'a' in
  let hash64 =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  List.iter
    (fun (label, bad_val) ->
      let m_err, bad_cmds = step (open_overrule bad_val) (mk_key Keymap.Input.Enter) in
      Alcotest.(check int) (label ^ " emits 0 cmds") 0 (List.length bad_cmds);
      Alcotest.(check bool) (label ^ " shows 64-hex modal error") true
        (match m_err.inline_modal with
        | Some (md : Model.inline_modal_state) ->
            Option.equal String.equal md.error
              (Some "notes_hash must be 64 lowercase hex characters")
        | None -> false))
    [ ("non-hex task ID", "task-123"); ("63-char hex", hash63) ];
  let _, ok_cmds = step (open_overrule hash64) (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Harness_overrule accepts valid 64-char lowercase hex"
    true
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_harness_overrule { notes_hash; _ }; _ }
           when String.equal notes_hash hash64 ->
             true
         | _ -> false)
       ok_cmds);

  (* 5g. Keeper_tool_calls JSON detail scrolls via Tab+Down in Dive & PgDn in Split *)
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
            ts_unix = 1795252000.0;
            tool = "masc_board_post";
            execution_id = Some "exec-big";
            tool_use_id = None;
            turn_kind = Some "direct";
            duration_ms = Some 12.0;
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
  let kc_big =
    Keeper_context_store.apply_tool_calls ~observed_at:t0 ~keeper:"alpha"
      tc_page base.keeper_context
    |> Keeper_context_store.set_trace_section ~keeper:"alpha"
         Keeper_context_store.Trace_tool_calls
  in
  let m_k_dive =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
      keeper_context = kc_big;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
          pane_index = 0;
        };
    }
  in
  let m_k_tab, _ = step m_k_dive (mk_key Keymap.Input.Tab) in
  Alcotest.(check int) "Dive Keeper_tool_calls Tab focuses JSON detail pane (1)"
    1 m_k_tab.nav.pane_index;
  let m_k_dn, _ = step m_k_tab (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "Dive Keeper_tool_calls Down on pane 1 scrolls JSON detail"
    true
    ((Keeper_context_store.get_keeper ~keeper:"alpha" m_k_dn.keeper_context)
       .call_detail_scroll_offset
    > 0);

  (* 5h. Keymap SSOT registers residual hotkeys (A/N/g/Ctrl+E/Ctrl+X) with zero collisions *)
  Alcotest.(check int) "Keymap.collisions () = 0 after SSOT additions" 0
    (List.length (Keymap.collisions ()));
  let all_help_keys =
    Keymap.help_entries ~scope_chain:Keymap.all_scopes ~lang:Say.Lang_en
    |> List.concat_map (fun (g : Keymap.help_group) ->
           List.concat_map (fun (e : Keymap.help_entry) -> e.keys) g.entries)
  in
  List.iter
    (fun k ->
      Alcotest.(check bool)
        (Printf.sprintf "Keymap SSOT exposes %s in Help" k)
        true
        (List.exists (String.equal k) all_help_keys))
    [ "A"; "N"; "g"; "Ctrl+E"; "Ctrl+X"; "K"; "L"; "l" ];

  (* 5i. Sidebar focus isolation (P1): l focuses body, g jumps to sidebar top on
     Memory, and mutating screen-body hotkeys are strict no-ops while sidebar has focus *)
  let m_sb_mem =
    let m_mem0 =
      {
        base with
        nav =
          {
            base.nav with
            workspace = Nav.Knowledge;
            sidebar_open = Some true;
            sidebar_focused = true;
            sidebar_cursor = Nav.menu_item_index (Nav.Menu_knowledge Nav.Knowledge_memory);
          };
        knowledge = Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
      }
    in
    m_mem0
  in
  let mode0 = m_sb_mem.knowledge.memory_flow_mode in
  let m_sb_g, g_cmds = step m_sb_mem (char_key "g") in
  Alcotest.(check bool) "Sidebar focused: 'g' on Knowledge_memory stays in sidebar & jumps to top (0)"
    true
    (Sidebar_layout.sidebar_has_focus m_sb_g && m_sb_g.nav.sidebar_cursor = 0
     && m_sb_g.knowledge.memory_flow_mode = mode0);
  ignore g_cmds;
  let m_sb_rt =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Runtime;
          sidebar_open = Some true;
          sidebar_focused = true;
          sidebar_cursor = Nav.menu_item_index (Nav.Menu_runtime Nav.Runtime_connectors);
        };
      runtime = Runtime_state.set_tab Nav.Runtime_connectors base.runtime;
    }
  in
  let m_sb_l, l_cmds = step m_sb_rt (char_key "l") in
  Alcotest.(check bool) "Sidebar focused: vim 'l' focuses body instead of triggering Account_login"
    true
    ((not (Sidebar_layout.sidebar_has_focus m_sb_l))
     && Option.is_none m_sb_l.nav.overlay
     && Nav.equal_workspace m_sb_l.nav.workspace Nav.Runtime);
  ignore l_cmds;
  let sidebar_guarded_surfaces =
    [
      ( "Runtime_connectors"
      , m_sb_rt
      , [ char_key ~shift:true "U"; char_key "n"; char_key ~shift:true "K"; char_key "f" ] );
      ( "Knowledge_board"
      , {
          m_board with
          nav =
            {
              m_board.nav with
              sidebar_open = Some true;
              sidebar_focused = true;
              sidebar_cursor = Nav.menu_item_index (Nav.Menu_knowledge Nav.Knowledge_board);
            };
        }
      , [ char_key "+"; char_key "-"; char_key "h"; char_key "c"; char_key ~shift:true "S"; char_key " " ] );
      ( "Knowledge_artifacts"
      , {
          base with
          nav =
            {
              base.nav with
              workspace = Nav.Knowledge;
              sidebar_open = Some true;
              sidebar_focused = true;
              sidebar_cursor = Nav.menu_item_index (Nav.Menu_knowledge Nav.Knowledge_artifacts);
            };
          knowledge = Knowledge_store.set_tab Nav.Knowledge_artifacts base.knowledge;
        }
      , [ char_key ~shift:true "P"; char_key "c"; char_key "e"; char_key "v"; char_key ~shift:true "H" ] );
      ( "Work_pipeline"
      , {
          m_pipe with
          nav =
            {
              m_pipe.nav with
              sidebar_open = Some true;
              sidebar_focused = true;
              sidebar_cursor = Nav.menu_item_index (Nav.Menu_work Nav.Work_pipeline);
            };
        }
      , [ char_key "a"; char_key "x"; char_key "c"; char_key "v"; char_key "h" ] );
    ]
  in
  List.iter
    (fun (surf, m_s, keys) ->
      List.iter
        (fun kev ->
          let m_after, cmds = step m_s kev in
          Alcotest.(check int)
            (Printf.sprintf "Sidebar focus guard %s emits 0 cmds" surf)
            0 (List.length (Cmd.flatten cmds));
          Alcotest.(check bool)
            (Printf.sprintf "Sidebar focus guard %s keeps sidebar focus & no overlay" surf)
            true
            (Sidebar_layout.sidebar_has_focus m_after && Option.is_none m_after.nav.overlay))
        keys)
    sidebar_guarded_surfaces;

  (* 5j. Compact-viewport Menu_keeper_tab activation zooms Keepers Focus Mode (P2) *)
  let m_cmp_kp = populated_model ~cols:90 ~rows:28 ~lang:Say.Lang_en () in
  let m_cmp_preview, _ =
    Nav_open.navigate_menu_target ~keep_sidebar_focus:true m_cmp_kp
      (Nav.Menu_keeper_tab Nav.Keeper_trace)
  in
  Alcotest.(check bool) "Compact live preview does NOT zoom prematurely"
    true ((not m_cmp_preview.nav.zoomed) && Option.is_none (Model.active_inspector m_cmp_preview));
  let m_cmp_act, _ =
    Nav_open.navigate_menu_target ~keep_sidebar_focus:false m_cmp_kp
      (Nav.Menu_keeper_tab Nav.Keeper_trace)
  in
  Alcotest.(check bool) "Compact Menu_keeper_tab activation enters Keepers Focus Mode Keeper_trace"
    true
    (Nav.equal_workspace m_cmp_act.nav.workspace Nav.Keepers
     && m_cmp_act.nav.zoomed
     && Option.is_none (Model.active_inspector m_cmp_act)
     && Nav.equal_keeper_tab m_cmp_act.fleet.keeper_dive_tab Nav.Keeper_trace)

let suites =
  [ ( "reachability"
    , [ Alcotest.test_case
            "100% Menu Reachability Matrix (Keyboard + Left Menu Rail + Zero Space Collisions)"
            `Quick test_wave2_100pct_menu_reachability_matrix
      ] )
  ]
