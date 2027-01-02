open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture

(* ---------- Multi-step keyboard journeys ---------- *)

let test_journeys_slash_palette_filter () =
  let base = populated_model () in
  let selected m =
    match Composer_popup.resolve m with
    | Composer_popup.Composer_popup_slash { selected = Some selected; _ } -> selected
    | _ -> Alcotest.fail "expected a slash popup"
  in
  (* J1: Composer '/' popup wrap, PgDn, Home/End, Enter executes cleanly *)
  let m1 = { base with drafts = Drafts.set_focus true base.drafts } in
  let m1, _ = step m1 (char_key "/") in
  let m1_dn, _ = step m1 (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "J1 popup Down -> 1" 1 (selected m1_dn);
  let last_slash_idx = List.length Slash.all - 1 in
  let m1_up, _ = step m1 (mk_key Keymap.Input.Up) in
  Alcotest.(check int) "J1 popup Up wraps to the last registered command"
    last_slash_idx (selected m1_up);
  let m1_pg, _ = step m1 (mk_key Keymap.Input.Page_down) in
  Alcotest.(check int) "J1 popup PgDn -> 8" 8 (selected m1_pg);
  let m1_end, _ = step m1 (mk_key Keymap.Input.End) in
  Alcotest.(check int) "J1 popup End selects the last registered command"
    last_slash_idx (selected m1_end);
  let m1_home, _ = step m1_end (mk_key Keymap.Input.Home) in
  Alcotest.(check int) "J1 popup Home -> 0" 0 (selected m1_home);
  let m1_exec, _ = step m1_home (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "J1 Enter on highlighted '/' command executes without error toast" true
    (match m1_exec.toast with
     | Some { level = Model.Toast_error; _ } -> false
     | _ -> true);

  (* J2: Required-arg '/bt' -> Enter inserts '/btw '; '/th' -> Tab -> arg popup -> Enter switches theme *)
  let m_empty = { base with drafts = Drafts.set_focus true base.drafts } in
  let m_bt, _ = type_str m_empty "/bt" in
  let m_bt_enter, _ = step m_bt (mk_key Keymap.Input.Enter) in
  Alcotest.(check string) "J2 /bt + Enter inserts '/btw '" "/btw "
    (Drafts.current_draft m_bt_enter.drafts).text;
  let m_th, _ = type_str m_empty "/th" in
  let m_th_tab, _ = step m_th (mk_key Keymap.Input.Tab) in
  Alcotest.(check string) "J2 /th + Tab inserts '/theme '" "/theme "
    (Drafts.current_draft m_th_tab.drafts).text;
  let m_th_dn, _ = step m_th_tab (mk_key Keymap.Input.Down) in
  let m_th_run, cmds_th = step m_th_dn (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "J2 /theme arg popup switches preset to Arcade_hi" true
    (Theme.equal_preset m_th_run.theme_preset Theme.Arcade_hi);
  Alcotest.(check bool) "J2 /theme persists preferences" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_tui_preference _; _ } -> true
         | _ -> false)
       cmds_th);

  (* J3: /keeper arg completion & @ mention completion *)
  let m_kp, _ = type_str m_empty "/keeper b" in
  let m_kp_tab, _ = step m_kp (mk_key Keymap.Input.Tab) in
  Alcotest.(check string) "J3 /keeper b + Tab completes beta" "/keeper beta"
    (Drafts.current_draft m_kp_tab.drafts).text;
  let m_at, _ = type_str m_empty "@al" in
  let m_at_tab, _ = step m_at (mk_key Keymap.Input.Tab) in
  Alcotest.(check string) "J3 @al + Tab completes '@alpha '" "@alpha "
    (Drafts.current_draft m_at_tab.drafts).text;

  (* J4: Bare '/' single Esc clears & blurs; typed '/hel' 1st Esc dismisses popup (keeps focus), 2nd Esc blurs *)
  let m_esc_bare, _ = step m1 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "J4 bare '/' single Esc blurs composer cleanly" false
    (Drafts.is_focused m_esc_bare.drafts);
  Alcotest.(check string) "J4 bare '/' single Esc clears lone '/'" ""
    (Drafts.current_draft m_esc_bare.drafts).text;
  let m_typed, _ = type_str m_empty "/hel" in
  let m_esc1, _ = step m_typed (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "J4 typed '/hel' 1st Esc dismisses popup" true
    m_esc1.drafts.popup_dismissed;
  Alcotest.(check bool) "J4 typed '/hel' 1st Esc keeps composer focused" true
    (Drafts.is_focused m_esc1.drafts);
  let m_esc2, _ = step m_esc1 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "J4 typed '/hel' 2nd Esc blurs composer" false
    (Drafts.is_focused m_esc2.drafts);

  (* J5: /clear also clears workspace filter when draft empty *)
  let m_wfilt =
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work = Work_store.set_filter "matrix" base.work;
      drafts = Drafts.set_focus true base.drafts;
    }
  in
  let m_cl, _ = type_str m_wfilt "/clear" in
  let m_cl_run, _ = step m_cl (mk_key Keymap.Input.Enter) in
  Alcotest.(check string) "J5 /clear also clears workspace filter" ""
    m_cl_run.work.filter_query;

  (* J6: Unified Ctrl+K Palette executes across sections *)
  let m_pal, _ = step base (char_key ~ctrl:true "k") in
  let m_pal_q, _ = type_str m_pal "/restart" in
  let _, cmds_rst = step m_pal_q (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "J6 Ctrl+K /restart emits Restart_tui" true
    (has_cmd (function Cmd.Restart_tui -> true | _ -> false) cmds_rst);
  let m_pal_kp, _ = type_str m_pal "beta" in
  let m_pal_kp_go, _ = step m_pal_kp (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "J6 Ctrl+K keeper entry jumps to Keepers beta" true
    (Nav.equal_workspace m_pal_kp_go.nav.workspace Nav.Keepers
     && Option.is_none (Model.active_inspector m_pal_kp_go)
     && Option.equal String.equal (Model.selected_keeper_name m_pal_kp_go)
          (Some "beta")
     && Nav.equal_keeper_tab m_pal_kp_go.fleet.keeper_dive_tab Nav.Keeper_chat);
  let m_pal_goal, _ = type_str m_pal "Harden TUI Matrix" in
  let m_pal_goal_go, _ = step m_pal_goal (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "J6 Ctrl+K goal entry jumps to Work > Goals zoomed on goal-1" true
    (Option.is_none (Model.active_inspector m_pal_goal_go)
     && Nav.equal_workspace m_pal_goal_go.nav.workspace Nav.Work
     && Nav.equal_work_tab m_pal_goal_go.work.active_tab Nav.Work_pipeline
     && m_pal_goal_go.nav.zoomed
     &&
     match Work_store.selected_goal m_pal_goal_go.work with
     | Some g -> String.equal g.id "goal-1"
     | None -> false);

  (* J7: Bare '/' filter bar live Up/Down, Tab commit, Esc clear+blur *)
  let m_w = { base with nav = { base.nav with workspace = Nav.Work } } in
  let m_f, _ = step m_w (char_key "/") in
  Alcotest.(check bool) "J7 '/' focuses filter" true m_f.nav.filter_focused;
  let m_f_dn, _ = step m_f (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "J7 filter Down moves selection live" 1
    m_f_dn.work.selected_index;
  let m_f_q, _ = type_str m_f_dn "Paused" in
  let m_f_tab, _ = step m_f_q (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "J7 Tab commits filter and blurs" false
    m_f_tab.nav.filter_focused;
  Alcotest.(check string) "J7 Tab keeps filter query" "Paused"
    m_f_tab.work.filter_query;
  let m_f_re, _ = step m_f_tab (char_key "/") in
  let m_f_esc, _ = step m_f_re (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "J7 Esc blurs filter" false m_f_esc.nav.filter_focused;
  Alcotest.(check string) "J7 Esc clears filter query" ""
    m_f_esc.work.filter_query;

  (* J8: Incidents filter paste & Esc unwind *)
  let m_inc, _ = step base (char_key "I") in
  let m_inc_f, _ = step m_inc (char_key "/") in
  let m_inc_p, _ = Update.step ~now:t0 m_inc_f (Msg.Paste_text "backoff") in
  Alcotest.(check string) "J8 Incidents filter paste sets query" "backoff"
    m_inc_p.incidents.filter_query;
  let m_inc_e1, _ = step m_inc_p (mk_key Keymap.Input.Escape) in
  Alcotest.(check string) "J8 Incidents 1st Esc clears query" ""
    m_inc_e1.incidents.filter_query;
  Alcotest.(check bool) "J8 Incidents 1st Esc keeps drawer open" true
    (m_inc_e1.nav.overlay = Some Nav.Incidents);
  let m_inc_e2, _ = step m_inc_e1 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "J8 Incidents 2nd Esc closes drawer" true
    (Option.is_none m_inc_e2.nav.overlay);

  (* J9: Runtime & Infra filter wiring *)
  let rt_c = Runtime_store.set_filter "discord" base.runtime in
  Alcotest.(check int) "J9 Runtime Connectors filter narrows connectors to 1" 1
    (List.length (Runtime_connectors_store.filtered_connectors rt_c));
  let inf_s = Infra_store.set_filter "beta" base.infra in
  Alcotest.(check int) "J9 Infra Sandboxes filter narrows to beta" 1
    (List.length ((Infra_store.sandbox_view ~fleet:base.fleet inf_s).entries));
  List.iter (fun query ->
    let filtered = Infra_store.set_filter query base.infra in
    Alcotest.(check bool) "bound SSH rows match their complete backend"
      true (List.exists (fun row -> String.equal (Infra_store.sandbox_row_keeper row) "beta")
              (Infra_store.sandbox_view ~fleet:base.fleet filtered).entries))
    ["ssh"; "remote_ssh"];
  let inf_r = Infra_store.set_filter "docs" base.infra in
  Alcotest.(check int) "J9 Infra Repos filter narrows to masc-docs" 1
    (List.length (Infra_store.filtered_repositories inf_r))

(* A command that needs more than its name, chosen in the palette, waits in the
   composer for the rest. It never takes the place of a message. *)
let test_palette_starts_commands_that_need_more () =
  let choose ~draft id =
    let base = populated_model () in
    let writing = { base with drafts = Drafts.set_current_text draft base.drafts } in
    let opened, _ = step writing (char_key ~ctrl:true "k") in
    let is_choice (entry : Palette_search.palette_entry) =
      match entry.action with
      | Palette_search.Pal_slash_spec spec -> Slash.equal_command_id spec.id id
      | _ -> false
    in
    match List.find_index is_choice (Palette_search.palette_entries opened) with
    | None -> Alcotest.fail "the palette does not list the command"
    | Some selected ->
        let chosen, cmds =
          step { opened with palette = { opened.palette with selected } }
            (mk_key Keymap.Input.Enter)
        in
        Alcotest.(check bool) "nothing is sent" false
          (has_cmd (function Cmd.Http_post _ -> true | _ -> false) cmds);
        Alcotest.(check bool) "the composer is focused" true
          (Drafts.is_focused chosen.drafts);
        (Drafts.current_draft chosen.drafts).text
  in
  List.iter
    (fun (id, name) ->
      Alcotest.(check string) (name ^ " in an empty composer") (name ^ " ")
        (choose ~draft:"" id);
      Alcotest.(check string) (name ^ " after another command's name") (name ^ " ")
        (choose ~draft:"/gate " id);
      Alcotest.(check string) (name ^ " beside a message") "half a message"
        (choose ~draft:"half a message" id);
      Alcotest.(check string) (name ^ " beside a path") "/etc/hosts"
        (choose ~draft:"/etc/hosts" id))
    [ (Slash.Cmd_attach, "/attach"); (Slash.Cmd_page, "/page"); (Slash.Cmd_ctl, "/ctl") ]

let test_removed_pipeline_goal_requires_selection () =
  let initial = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let base_path = Filename.get_temp_dir_name () in
  let workspace : Wire_common.workspace_identity =
    { instance_id = Some "fixture"; base_path;
      masc_root = Filename.concat base_path ".masc"; workspace_sha256 = None }
  in
  let model =
    { initial with
      nav = { initial.nav with workspace = Nav.Work };
      server_identity = { initial.server_identity with workspace = Some workspace } }
  in
  let receive (m : Model.t) goals =
    let reply = Msg.Reply_planning_goals goals in
    fst (Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let selected (m : Model.t) =
    Option.map (fun (g : Wire_goals.goal) -> g.id) (Work_store.selected_goal m.work)
  in
  let posts m =
    let _, cmds = step m (char_key "a") in
    cmds
    |> List.filter_map (function Cmd.Http_post { req; _ } -> Some req | _ -> None)
  in
  let a = mk_goal ~id:"a" ~title:"First Goal" ~phase:Wire_goals.Executing in
  let b = mk_goal ~id:"b" ~title:"Remaining Goal" ~phase:Wire_goals.Executing in
  let original = receive model [a; b] in
  Alcotest.(check (option string)) "first Goal selected" (Some a.id) (selected original);
  let removed = receive original [b] in
  Alcotest.(check (option string)) "replacement is unselected" None (selected removed);
  Alcotest.(check int) "a sends no POST for a replacement" 0 (List.length (posts removed));
  let clamped = Nav_clamp.clamp_for_pane removed in
  Alcotest.(check int) "a pane clamp keeps the cleared selection index" (-1)
    clamped.work.selected_index;
  Alcotest.(check (option string)) "a pane clamp leaves the Goal unselected"
    None (selected clamped);
  let still_cleared = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~pane_index:0 ~delta:0 removed.work in
  Alcotest.(check int) "a zero move keeps the cleared selection index" (-1)
    still_cleared.selected_index;
  Alcotest.(check int) "a after a pane clamp sends no POST" 0 (List.length (posts clamped));
  let refiltered =
    removed.work
    |> Work_store.set_filter "Remaining"
    |> Work_store.set_goal_phase_filter Work_store.Goal_filter_active
    |> Work_store.set_goal_sort_mode Work_store.Goal_sort_recent
  in
  Alcotest.(check (option string)) "list options leave the Goal unselected"
    None (selected { removed with work = refiltered });
  let empty, _ = step (receive original []) (mk_key Keymap.Input.Down) in
  Alcotest.(check (option string)) "moving in an empty list never selects a future Goal"
    None (selected (receive empty [b]));
  let reselected, _ = step removed (mk_key Keymap.Input.Down) in
  Alcotest.(check (option string)) "Down selects the remaining Goal" (Some b.id) (selected reselected);
  match posts reselected with
  | [Cmd.Post_goal_transition { request = { goal_id; action = Wire_goals.Request_complete; _ }; _ }] ->
      Alcotest.(check string) "a targets the explicitly selected Goal" b.id goal_id
  | _ -> Alcotest.fail "expected one Goal completion request"

let test_journeys_tab_multipane_dives_safety () =
  let base = populated_model () in
  let base_no_attn = populated_model ~with_attention:false () in

  (* J10: Pulse 4-pane vs 3-pane (skipping empty Attention) + Enter dives per pane *)
  Alcotest.(check int) "J10 Pulse w/ attention has 4 panes" 4
    (Pane_layout.focusable_pane_count base);
  Alcotest.(check int) "J10 Pulse empty attention has 3 panes" 3
    (Pane_layout.focusable_pane_count base_no_attn);
  let p_pane2, _ =
    step_keys base [ mk_key Keymap.Input.Tab; mk_key Keymap.Input.Tab ]
  in
  let p_goal_dive, _ = step p_pane2 (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "J10 Pulse pane 2 (Goals) Enter jumps to top-ranked Goal zoomed (goal-2)" true
    (Option.is_none (Model.active_inspector p_goal_dive)
     && Nav.equal_workspace p_goal_dive.nav.workspace Nav.Work
     && Nav.equal_work_tab p_goal_dive.work.active_tab Nav.Work_pipeline
     && p_goal_dive.nav.zoomed
     &&
     match Work_store.selected_goal p_goal_dive.work with
     | Some g -> String.equal g.id "goal-2"
     | None -> false);
  let p_pane2_dn, _ = step p_pane2 (mk_key Keymap.Input.Down) in
  let p_goal1_dive, _ = step p_pane2_dn (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "J10 Pulse pane 2 Down + Enter jumps to 2nd Goal zoomed (goal-1)" true
    (Option.is_none (Model.active_inspector p_goal1_dive)
     && Nav.equal_workspace p_goal1_dive.nav.workspace Nav.Work
     && Nav.equal_work_tab p_goal1_dive.work.active_tab Nav.Work_pipeline
     && p_goal1_dive.nav.zoomed
     &&
     match Work_store.selected_goal p_goal1_dive.work with
     | Some g -> String.equal g.id "goal-1"
     | None -> false);
  let p_pane3, _ = step p_pane2 (mk_key Keymap.Input.Tab) in
  let p_thread_jump, _ = step p_pane3 (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "J10 Pulse pane 3 (World) Enter jumps to Knowledge > Board on post-1" true
    (Option.is_none (Model.active_inspector p_thread_jump)
     && Nav.equal_workspace p_thread_jump.nav.workspace Nav.Knowledge
     && Nav.equal_knowledge_tab p_thread_jump.knowledge.active_tab
          Nav.Knowledge_board
     && p_thread_jump.nav.workspace_return_stack <> []
     &&
     match Knowledge_board_store.selected_post p_thread_jump.knowledge with
     | Some p -> String.equal p.id "post-1"
     | None -> false);

  (* J11: Work_pipeline 3 panes & empty verifs never corrupts Goals *)
  let m_wp =
    let long_proc =
      List.init 40 (fun i -> Printf.sprintf "- Step %d: verify contract detail" i)
      |> String.concat "\n"
    in
    let goals =
      List.map
        (fun (g : Wire_goals.goal) ->
          if String.equal g.id "goal-3" then { g with procedure = long_proc }
          else g)
        (Work_store.goals base.work)
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work =
        base.work
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals ~tasks:(Work_store.tasks base.work))
        |> Work_store.set_tab Nav.Work_pipeline
        |> Work_store.apply_verifications ~observed_at:t0 [];
    }
  in
  let m_wp_g2, _ =
    step_keys m_wp [ mk_key Keymap.Input.Down; mk_key Keymap.Input.Down ]
  in
  Alcotest.(check int) "J11 Goals at index 2" 2 m_wp_g2.work.selected_index;
  let m_wp_p1, _ = step m_wp_g2 (mk_key Keymap.Input.Tab) in
  let m_wp_p2, _ = step m_wp_p1 (mk_key Keymap.Input.Tab) in
  let m_wp_scroll, _ = step m_wp_p2 (mk_key Keymap.Input.Down) in
  Alcotest.(check int)
    "J11 Goals preserved at 2 after Tab to empty verifs + pane 2" 2
    m_wp_scroll.work.selected_index;
  Alcotest.(check bool) "J11 pane 2 Down scrolls detail_scroll_offset" true
    (m_wp_scroll.work.detail_scroll_offset > 0);

  (* J12: Work_tasks & Work_schedules are dedicated 1st-class tabs reachable via ']' *)
  let m_ts =
    (* The schedule list reads [schedule_page]. While that page is unread, a
       tab change starts its read and the rows are empty. *)
    let schedule_page : Wire_schedules.schedule_page =
      { rows = Work_store.schedules_list base.work; next_cursor = None;
        total = None; active = None; due = None; delivered = None;
        dispatch_failed = None }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work =
        { (Work_store.set_tab Nav.Work_tasks base.work) with
          schedule_page = obs schedule_page };
    }
  in
  let m_ts_next, _ = step m_ts (char_key "]") in
  Alcotest.(check bool) "J12 Work_tasks ']' advances to Work_schedules" true
    (Nav.equal_work_tab m_ts_next.work.active_tab Nav.Work_schedules);
  let m_ts_dn, _ = step m_ts_next (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "J12 Work_schedules Down moves schedule selection" 1
    m_ts_dn.work.selected_index;

  (* J13: Work_inbox Down -> Y resolves selected item 1, NEVER item 0! *)
  let m_inb =
    let long_ctx =
      List.init 40 (fun i -> Printf.sprintf "- Detail line %02d for inbox scroll" i)
      |> String.concat "\n"
    in
    let asks =
      List.map
        (fun (a : Wire_approvals.ask_row) -> { a with context = Some long_ctx })
        (Work_store.asks_list base.work)
    in
    let tool_approvals =
      List.map
        (fun (ta : Wire_approvals.held_tool_approval) ->
          { ta with question = long_ctx })
        (Work_store.tool_approvals_list base.work)
    in
    let long_gate_json =
      "{"
      ^ (List.init 35 (fun i -> Printf.sprintf {|"k%02d":"val-%02d"|} i i)
         |> String.concat ",")
      ^ "}"
    in
    let gates =
      List.map
        (fun (g : Wire_gate.gate_pending) ->
          { g with input_json = long_gate_json })
        (Work_store.gate_pending_list base.work)
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work =
        base.work
        |> Work_store.apply_asks ~observed_at:t0 asks
        |> Work_store.apply_tool_approvals ~observed_at:t0 tool_approvals
        |> Work_store.apply_gate_snapshot ~observed_at:t0 (gate_snapshot gates)
        |> Work_store.set_tab Nav.Work_inbox;
    }
    |> Model.rebuild_attention
  in
  let item0_id =
    match Attention.current_filtered_item ~query:"" m_inb.attention with
    | Some e -> e.id
    | None -> ""
  in
  let m_inb_1, _ = step m_inb (mk_key Keymap.Input.Down) in
  let expected_item1_id =
    match Attention.current_filtered_item ~query:"" m_inb_1.attention with
    | Some e -> e.id
    | None -> ""
  in
  Alcotest.(check bool) "J13 item 1 differs from item 0" true
    (not (String.equal item0_id expected_item1_id));
  let m_inb_y, cmds_y = step m_inb_1 (char_key "Y") in
  let item1_is_ask = String.starts_with ~prefix:"ask:" expected_item1_id in
  if item1_is_ask then begin
    Alcotest.(check bool)
      "J13 Work_inbox item 1 (Ask) Y opens Ask_answer modal (never blind choice 1)"
      true
      (Option.equal Nav.equal_overlay m_inb_y.nav.overlay (Some Nav.Ask_answer)
       &&
       match m_inb_y.ask_modal with
       | Some am -> String.equal (Attention.ask_id ~keeper:am.ask.keeper ~ask_id:am.ask.ask_id) expected_item1_id
       | None -> false);
    Alcotest.(check bool)
      "J13 Work_inbox item 1 (Ask) Y emits 0 Post_ask_answer before confirmation"
      false
      (has_cmd
         (function
           | Cmd.Http_post { req = Cmd.Post_ask_answer _; _ } -> true
           | _ -> false)
         cmds_y)
  end
  else
    Alcotest.(check bool)
      "J13 Work_inbox item 1 Y resolves selected item (NOT item 0)" true
      (has_cmd
         (function
           | Cmd.Http_post { req = Cmd.Post_tool_approval { keeper; tool_call_id; approval_id; _ }; _ } ->
               String.equal (Attention.tool_id ~keeper ~tool_call_id ~approval_id) expected_item1_id
           | Cmd.Http_post { req = Cmd.Post_gate_resolution { id; _ }; _ } ->
               String.equal ("gate:" ^ id) expected_item1_id
           | _ -> false)
         cmds_y);
  let m_inb_p1, _ = step m_inb_1 (mk_key Keymap.Input.Tab) in
  let m_inb_sc, _ = step m_inb_p1 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "J13 Work_inbox pane 1 scrolls detail_scroll_offset" true
    (m_inb_sc.work.detail_scroll_offset > 0);
  let m_inb_dive, _ = step m_inb_1 (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "J13 Work_inbox Enter opens Ask modal (on Ask) or dives selected triage item"
    true
    (if item1_is_ask then
       Option.equal Nav.equal_overlay m_inb_dive.nav.overlay
         (Some Nav.Ask_answer)
     else
       Option.is_some (Model.active_inspector m_inb_dive)
       || (Nav.equal_workspace m_inb_dive.nav.workspace Nav.Keepers
           && m_inb_dive.nav.workspace_return_stack <> [])
       || Model.is_zoomed_active m_inb_dive);

  (* J14: Keepers Wide split pane 1 scrolls preview & ']' cycles embedded tab *)
  let m_kp0 = { base with nav = { base.nav with workspace = Nav.Keepers } } in
  (* Move selection from company 'ops' (gamma, empty chat) to 'platform' (alpha, 32 msgs) *)
  let m_kp, _ = step m_kp0 (mk_key Keymap.Input.Down) in
  let m_kp_p1, _ = step m_kp (mk_key Keymap.Input.Tab) in
  let m_kp_sc, _ = step m_kp_p1 (mk_key Keymap.Input.Up) in
  Alcotest.(check bool) "J14 Keepers split pane 1 Up scrolls chat_scroll_offset"
    true
    (m_kp_sc.fleet.chat_scroll_offset > 0);
  let m_kp_tab, _ = step m_kp_p1 (char_key "]") in
  Alcotest.(check bool)
    "J14 Keepers split pane 1 ']' advances embedded dive tab (Chat -> Trace)" true
    (Nav.equal_keeper_tab m_kp_tab.fleet.keeper_dive_tab Nav.Keeper_trace);

  (* J16: Wiki detail scroll reset + auto-fetch + Wiki [e] empty guard *)
  let m_kw =
    let long_wiki =
      {
        (mk_wiki_detail ~slug:"arch-overview" ~title:"Architecture Overview") with
        body_markdown =
          "# Architecture Overview\n\n"
          ^ (List.init 50 (fun i ->
                 Printf.sprintf "- Section line %02d documenting architecture" i)
             |> String.concat "\n");
      }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge =
        base.knowledge
        |> Knowledge_documents_store.set_wiki_page ~slug:long_wiki.slug
             (Observed.known ~observed_at:t0 long_wiki)
        |> Knowledge_store.set_tab Nav.Knowledge_wiki;
    }
  in
  let m_kw_p1, _ = step m_kw (mk_key Keymap.Input.Tab) in
  let m_kw_sc, _ = step m_kw_p1 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "J16 Wiki pane 1 Down scrolls detail_scroll_offset" true
    (m_kw_sc.knowledge.detail_scroll_offset > 0);
  let m_kw_sb, _ = step m_kw_sc (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "J16 Wiki pane 1 Tab enters docked sidebar" true
    m_kw_sb.nav.sidebar_focused;
  let m_kw_p0, _ = step m_kw_sb (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "J16 Wiki sidebar Tab returns to pane 0" true
    ((not m_kw_p0.nav.sidebar_focused) && m_kw_p0.nav.pane_index = 0);
  let m_kw_dn, cmds_wiki = step m_kw_p0 (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "J16 Wiki left move resets detail_scroll_offset to 0" 0
    m_kw_dn.knowledge.detail_scroll_offset;
  Alcotest.(check bool) "J16 Wiki selection move fetches Get_wiki_page" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "runbook" }; _ } -> true
         | _ -> false)
       cmds_wiki);
  let m_kw_e_early, cmds_e_early = step m_kw_dn (char_key "e") in
  Alcotest.(check bool)
    "J16 Wiki [e] refuses empty modal before Get_wiki_page arrives" true
    (Option.is_none m_kw_e_early.inline_modal);
  Alcotest.(check bool) "J16 Wiki [e] early triggers Get_wiki_page fetch" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "runbook" }; _ } -> true
         | _ -> false)
       cmds_e_early);
  let m_kw_loaded =
    {
      m_kw_dn with
      knowledge =
        Knowledge_documents_store.set_wiki_page ~slug:"runbook"
          (Observed.known ~observed_at:t0
             (mk_wiki_detail ~slug:"runbook" ~title:"Operations Runbook"))
          m_kw_dn.knowledge;
    }
  in
  let m_kw_e_ok, _ = step m_kw_loaded (char_key "e") in
  Alcotest.(check bool) "J16 Wiki [e] opens populated edit modal after page loaded"
    true
    (match m_kw_e_ok.inline_modal with
     | Some modal ->
         List.exists
           (fun f ->
             String.equal f.Model.key "wiki_body" && String.length f.value > 10)
           modal.fields
     | None -> false);

  (* J17: Infra Repos & Changes 3 panes *)
  let m_ir =
    let long_body =
      List.init 45 (fun i -> Printf.sprintf "let added_line_%02d = %d" i i)
      |> String.concat "\n"
    in
    let long_activity : Wire_infra.repository_activity =
      {
        window_hours = 24.0;
        changes =
          List.init 3 (fun i : Wire_infra.file_change ->
              {
                path = Printf.sprintf "lib/long_%d.ml" i;
                keeper = "alpha";
                turn_ref = None;
                change = Wire_infra.Change_write { content = long_body };
                line_evidence = None;
                succeeded = true;
              });
        incomplete = 0;
        unattributed = 0;
      }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Infra };
      infra =
        base.infra
        |> Infra_store.apply_repo_activity ~repo_id:"repo-masc" ~observed_at:t0
             long_activity
        |> Infra_store.set_tab Nav.Infra_repos_changes;
    }
  in
  Alcotest.(check int) "J17 Infra Repos w/ changes has 3 panes" 3
    (Pane_layout.focusable_pane_count m_ir);
  let m_ir_p1, _ = step m_ir (mk_key Keymap.Input.Tab) in
  let m_ir_c1, _ = step m_ir_p1 (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "J17 Infra Repos pane 1 moves change_selected_index" 1
    m_ir_c1.infra.change_selected_index;
  Alcotest.(check int) "J17 Infra Repos pane 1 preserves repo selected_index" 0
    m_ir_c1.infra.selected_index;
  let m_ir_p2, _ = step m_ir_c1 (mk_key Keymap.Input.Tab) in
  let m_ir_d1, _ = step m_ir_p2 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "J17 Infra Repos pane 2 scrolls diff_scroll_offset" true
    (m_ir_d1.infra.diff_scroll_offset > 0);
  let ir_cmds = View_fetches.fetches_for_current_view ~force:true m_ir in
  Alcotest.(check bool)
    "J17 Infra Repos fetches the selected repository's activity" true
    (List.exists
       (function
         | Cmd.Http_get
             { req = Cmd.Get_repository_activity { repo_id = "repo-masc" }; _ }
           ->
             true
         | _ -> false)
       ir_cmds);

  (* J18: Keepers Focus Mode [c] switches in-place (inspector=None), Config [e] opens Settings *)
  let m_dk =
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
    }
  in
  let m_dk_c, _ = step m_dk (char_key "c") in
  Alcotest.(check bool) "J18 Keepers Focus Mode [c] keeps inspector = None" true
    (Option.is_none m_dk_c.nav.inspector);
  Alcotest.(check bool)
    "J18 Keepers Focus Mode [c] switches to Keeper_chat + focuses composer" true
    (Nav.equal_workspace m_dk_c.nav.workspace Nav.Keepers
     && m_dk_c.nav.zoomed
     && Nav.equal_keeper_tab m_dk_c.fleet.keeper_dive_tab Nav.Keeper_chat
     && Option.equal String.equal (Model.selected_keeper_name m_dk_c) (Some "alpha")
     && Drafts.is_focused m_dk_c.drafts);
  let m_dk_cfg =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_config;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let m_dk_e, _ = step m_dk_cfg (char_key "e") in
  Alcotest.(check bool)
    "J18 Keeper_config [e] opens Settings scoped to Target_keeper alpha" true
    (m_dk_e.nav.overlay = Some (Nav.Settings Nav.Settings_keepers_companies)
     && Config_store.equal_config_target m_dk_e.config.target
          (Wire_config.Target_keeper "alpha"));

  (* J19: Gate_reject modal submit closes immediately (never hangs) *)
  let m_gr, _ = Nav_forms.open_inline_modal base (Nav.Gate_reject "gate-1") in
  let m_gr_typed, _ = type_str m_gr "unsafe deploy" in
  let m_gr_done, cmds_gr = step m_gr_typed (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "J19 Gate_reject closes immediately (no hang)" true
    (Option.is_none m_gr_done.inline_modal && Option.is_none m_gr_done.nav.overlay);
  Alcotest.(check bool) "J19 Gate_reject emits Post_gate_resolution" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_gate_resolution _; _ } -> true
         | _ -> false)
       cmds_gr);

  (* J20: New keeper creation n -> "nova" -> Enter -> Ctrl+S allows ops=[] *)
  let m_nk = { base with nav = { base.nav with workspace = Nav.Keepers } } in
  let m_nk_n, _ = step m_nk (char_key "n") in
  let m_nk_typed, _ = type_str m_nk_n "nova" in
  let m_nk_conf, _ = step m_nk_typed (mk_key Keymap.Input.Enter) in
  let _, cmds_save = step m_nk_conf (char_key ~ctrl:true "s") in
  Alcotest.(check bool)
    "J20 New keeper Ctrl+S emits Post_config_patch with ops=[] & keeper=nova"
    true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_config_patch
                   { patch = { keeper_name = Some "nova"; ops = []; _ }; _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_save);

  (* J21: /btw -> answer -> Esc clears Drafts.btw -> reusable *)
  let m_btw_ans =
    let m_o, _ = Nav_forms.open_inline_modal base Nav.Btw_query in
    let d1, rid =
      Drafts.start_btw ~now:t0 ~keeper:"alpha" ~prompt:"q1" m_o.drafts
    in
    { m_o with drafts = Drafts.finish_btw ~request_id:rid ~reply:"a1" d1 }
  in
  let m_btw_closed, _ = step m_btw_ans (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "J21 /btw Esc clears Drafts.btw to Btw_idle" true
    (m_btw_closed.drafts.btw = Drafts.Btw_idle);

  (* J22: Composer Shift+Enter = newline, Ctrl+Enter = steer (a plain send on an idle Keeper), Ctrl+A/E/U *)
  let m_c = { base with drafts = Drafts.set_focus true base.drafts } in
  let m_c1, _ = type_str m_c "line1" in
  let m_c2, cmds_se = step m_c1 (mk_key ~shift:true Keymap.Input.Enter) in
  Alcotest.(check string) "J22 Shift+Enter inserts newline" "line1\n"
    (Drafts.current_draft m_c2.drafts).text;
  Alcotest.(check int) "J22 Shift+Enter does NOT submit" 0 (List.length cmds_se);
  let m_c3, _ = type_str m_c2 "line2" in
  let m_c4, _ = step m_c3 (char_key ~ctrl:true "a") in
  Alcotest.(check int) "J22 Ctrl+A jumps to line start" 6
    (Drafts.current_draft m_c4.drafts).cursor;
  let m_c5, _ = step m_c4 (char_key ~ctrl:true "e") in
  Alcotest.(check int) "J22 Ctrl+E jumps to line end" 11
    (Drafts.current_draft m_c5.drafts).cursor;
  let m_c6, _ = step m_c5 (char_key ~ctrl:true "u") in
  Alcotest.(check string) "J22 Ctrl+U kills to line start" "line1\n"
    (Drafts.current_draft m_c6.drafts).text;
  let _, cmds_ce = step m_c3 (mk_key ~ctrl:true Keymap.Input.Enter) in
  Alcotest.(check bool) "J22 Ctrl+Enter on an idle Keeper sends without cutting a turn" true
    (has_cmd
       (function
         | Cmd.Http_post_stream
             {
               req =
                 Cmd.Stream_keeper_chat
                   { request = { mode = Wire_chat_submit.Follow_up; _ }; _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_ce);

  (* J23: Help '?' toggle & scroll (on compact 80x24 where Help overflows 1-col) *)
  let m_h0 = populated_model ~cols:80 ~rows:24 () in
  let m_h1, _ = step m_h0 (char_key "?") in
  Alcotest.(check bool) "J23 '?' opens Help" true (m_h1.nav.overlay = Some Nav.Help);
  let m_h2, _ = step m_h1 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "J23 Help Down scrolls help_scroll_offset" true
    (m_h2.nav.help_scroll_offset > 0);
  let m_h3, _ = step m_h2 (char_key "?") in
  Alcotest.(check bool) "J23 2nd '?' closes Help" true
    (Option.is_none m_h3.nav.overlay);

  (* J24: Korean 2-bulsik IME replay on contextual hotkeys *)
  let m_dk_ko =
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
    }
  in
  let m_dk_ko_c, _ = step m_dk_ko (char_key "ㅊ") in
  Alcotest.(check bool) "J24 Korean 'ㅊ' replays 'c' -> switches to Keeper_chat"
    true
    (Nav.equal_workspace m_dk_ko_c.nav.workspace Nav.Keepers
     && m_dk_ko_c.nav.zoomed
     && Nav.equal_keeper_tab m_dk_ko_c.fleet.keeper_dive_tab Nav.Keeper_chat
     && Option.equal String.equal (Model.selected_keeper_name m_dk_ko_c)
          (Some "alpha")
     && Drafts.is_focused m_dk_ko_c.drafts);
  let m_rt_ko =
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_job_runs base.runtime;
    }
  in
  let m_rt_ko_f, _ = step m_rt_ko (char_key "ㄹ") in
  Alcotest.(check bool) "J24 Korean 'ㄹ' replays 'f' -> leaves Runtime modals closed" false
    (Option.is_some m_rt_ko_f.inline_modal);

  (* J25: Inline_action Up/Down/Tab cycle fields while Home/End/Left/Right do NOT hijack active_field + Queue_context '['/']' *)
  let m_sf, _ = Nav_forms.open_inline_modal base Nav.Schedule_form in
  let m_sf_dn, _ = step m_sf (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "J25 Inline_action Down advances to field 1" true
    (match m_sf_dn.inline_modal with
     | Some modal -> modal.active_field = 1
     | None -> false);
  let m_sf_end, _ = step m_sf_dn (mk_key Keymap.Input.End) in
  Alcotest.(check bool) "J25 Inline_action End does NOT hijack active_field" true
    (match m_sf_end.inline_modal with
     | Some modal -> modal.active_field = 1
     | None -> false);
  let m_sf_home, _ = step m_sf_end (mk_key Keymap.Input.Home) in
  Alcotest.(check bool) "J25 Inline_action Home does NOT hijack active_field" true
    (match m_sf_home.inline_modal with
     | Some modal -> modal.active_field = 1
     | None -> false);
  let m_sf_up, _ = step m_sf_home (mk_key Keymap.Input.Up) in
  Alcotest.(check bool) "J25 Inline_action Up returns to field 0" true
    (match m_sf_up.inline_modal with
     | Some modal -> modal.active_field = 0
     | None -> false);
  let m_qc, _ = step base (char_key ~ctrl:true "t") in
  let m_qc2, _ = step m_qc (char_key "]") in
  Alcotest.(check bool) "J25 Queue_context ']' cycles to Context tab" true
    (m_qc2.nav.overlay = Some (Nav.Queue_context Nav.Drawer_context));

  (* J26: Settings edit-mode Tab exits edit cleanly (no trap) *)
  let m_set, _ = step base (char_key ",") in
  let m_set_insp, _ = step m_set (mk_key Keymap.Input.Tab) in
  let m_set_edit, _ = step m_set_insp (mk_key Keymap.Input.Enter) in
  let m_set_tab, _ = step m_set_edit (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "J26 Settings edit-mode Tab exits edit cleanly (no trap)"
    true
    (Option.is_none m_set_tab.config.editing_field_key);

  (* ---------- Adversarial Verifier Regressions (#336 Items 1-13) ---------- *)

  (* R1: Work_pipeline narrow/compact (80x24): linked card absent => 2 panes, never acts on hidden verifs *)
  let m_wp_narrow =
    let m0 = populated_model ~cols:80 ~rows:24 () in
    let long_proc =
      List.init 25 (fun i -> Printf.sprintf "- Narrow step %02d" i)
      |> String.concat "\n"
    in
    let goals =
      List.map
        (fun (g : Wire_goals.goal) -> { g with procedure = long_proc })
        (Work_store.goals m0.work)
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work; pane_index = 0 };
      work =
        m0.work
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals ~tasks:(Work_store.tasks m0.work))
        |> Work_store.set_tab Nav.Work_pipeline;
    }
  in
  Alcotest.(check bool) "R1 Work_pipeline 80x24 has no linked card" false
    (Pane_layout.work_pipeline_has_linked_card m_wp_narrow);
  Alcotest.(check int) "R1 Work_pipeline 80x24 focusable_pane_count = 2" 2
    (Pane_layout.focusable_pane_count m_wp_narrow);
  let m_wp_n1, _ = step m_wp_narrow (mk_key Keymap.Input.Tab) in
  Alcotest.(check int) "R1 Tab moves to pane 1 (Goal Detail)" 1
    m_wp_n1.nav.pane_index;
  let m_wp_n1_dn, _ = step m_wp_n1 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "R1 pane 1 Down scrolls Goal Detail" true
    (m_wp_n1_dn.work.detail_scroll_offset > 0);
  Alcotest.(check int) "R1 pane 1 Down does NOT move hidden verif_selected_index"
    0 m_wp_n1_dn.work.verif_selected_index;
  let m_wp_n1_ent, _ = step m_wp_n1 (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "R1 pane 1 Enter zooms Goal Detail (never Verification_inspector)"
    true
    (Option.is_none (Model.active_inspector m_wp_n1_ent)
     && m_wp_n1_ent.nav.zoomed
     && Nav.equal_workspace m_wp_n1_ent.nav.workspace Nav.Work
     && Nav.equal_work_tab m_wp_n1_ent.work.active_tab Nav.Work_pipeline);
  let _, cmds_wp_n1_a = step m_wp_n1 (char_key "a") in
  Alcotest.(check bool) "R1 pane 1 'a' NEVER posts verification verdict" false
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_verification_verdict _; _ } -> true
         | _ -> false)
       cmds_wp_n1_a);
  let m_wp_n1_x, _ = step m_wp_n1 (char_key "x") in
  Alcotest.(check bool) "R1 pane 1 'x' NEVER opens Verification_reject" false
    (match m_wp_n1_x.nav.overlay with
     | Some (Nav.Inline_action (Nav.Verification_reject _)) -> true
     | _ -> false);
  let _, cmds_wp_n1_y = step m_wp_n1 (char_key "y") in
  Alcotest.(check bool) "R1 pane 1 'y' copies goal title (not hidden verif)"
    true
    (has_cmd
       (function
         | Cmd.Copy_clipboard s -> String.equal s "Harden TUI Matrix"
         | _ -> false)
       cmds_wp_n1_y);

  (* R2: Infra Sandboxes 'ssh' / 'docker' filter parity between store and Screen_infra *)
  let m_sb_ssh =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_sandboxes
        |> Infra_store.set_filter "ssh";
    }
  in
  let sb_ssh_keepers =
    List.map Infra_store.sandbox_row_keeper
      (Infra_store.sandbox_view ~fleet:m_sb_ssh.fleet m_sb_ssh.infra).entries
  in
  Alcotest.(check bool) "R2 store matches ssh sandbox keeper" true
    (List.mem "beta" sb_ssh_keepers);

  (* R3: Exact off-by-2 geometry thresholds (Settings 73/74, Keepers 105/106, Sandboxes 101/102) *)
  Alcotest.(check bool) "R3 Settings 73 cols is single-pane" false
    (Config_store.is_two_pane_width ~cols:73);
  Alcotest.(check bool) "R3 Settings 74 cols is two-pane" true
    (Config_store.is_two_pane_width ~cols:74);
  let m_set_73 =
    let m0 = populated_model ~cols:73 ~rows:30 () in
    { m0 with nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_general_ui) } }
  in
  let m_set_73_tab, _ = step m_set_73 (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "R3 Settings 73 cols Tab does NOT toggle pane" true
    (Config_store.equal_settings_pane m_set_73_tab.config.settings_pane
       m_set_73.config.settings_pane);
  let m_kp_105 =
    let m0 = populated_model ~cols:105 ~rows:30 () in
    { m0 with nav = { m0.nav with workspace = Nav.Keepers } }
  in
  let m_kp_106 =
    let m0 = populated_model ~cols:106 ~rows:30 () in
    { m0 with nav = { m0.nav with workspace = Nav.Keepers } }
  in
  Alcotest.(check int) "R3 Keepers 105 cols (inner 103 < 104) => 1 pane" 1
    (Pane_layout.focusable_pane_count m_kp_105);
  Alcotest.(check int) "R3 Keepers 106 cols (inner 104 >= 104) => 2 panes" 2
    (Pane_layout.focusable_pane_count m_kp_106);
  let m_sb_101 =
    let m0 = populated_model ~cols:101 ~rows:30 () in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_sandboxes m0.infra;
    }
  in
  let m_sb_102 =
    let m0 = populated_model ~cols:102 ~rows:30 () in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_sandboxes m0.infra;
    }
  in
  Alcotest.(check int) "R3 Sandboxes 101 cols (inner 99 < 100) => 1 pane" 1
    (Pane_layout.focusable_pane_count m_sb_101);
  Alcotest.(check int) "R3 Sandboxes 102 cols (inner 100 >= 100) => 2 panes" 2
    (Pane_layout.focusable_pane_count m_sb_102);

  (* R4: Settings Enter cycles tui.theme live, and edit-mode Tab commits tui.* preference cleanly *)
  let m_s_gen =
    let m0, _ = step base (char_key ",") in
    let cfg =
      m0.config
      |> Config_store.set_tab Nav.Settings_general_ui
      |> Config_store.set_pane Config_store.Pane_inspector
    in
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_general_ui) };
      config = cfg;
    }
  in
  let m_s_enter, cmds_s_enter = step m_s_gen (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "R4 Settings Enter cycles tui.theme immediately" true
    (Theme.equal_preset m_s_enter.theme_preset Theme.Arcade_hi
     && not (Config_store.is_editing_field m_s_enter.config));
  Alcotest.(check int) "R4 Settings Enter leaves 0 stale dirty_fields for tui.*"
    0 (Config_store.dirty_count m_s_enter.config);
  Alcotest.(check bool) "R4 Settings Enter emits Post_tui_preference" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_tui_preference _; _ } -> true
         | _ -> false)
       cmds_s_enter);
  let m_s_ed =
    match Config_store.selected_field m_s_gen.config with
    | Some f -> (
        match Config_store.begin_edit_field ~step_enum:false f m_s_gen.config with
        | Ok cfg -> { m_s_gen with config = cfg }
        | Error err -> Alcotest.fail err)
    | None -> Alcotest.fail "missing selected field"
  in
  let m_s_buf =
    {
      m_s_ed with
      config = Config_store.update_edit_buffer "paper_light" m_s_ed.config;
    }
  in
  let m_s_tab, cmds_s_tab = step m_s_buf (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "R4 Settings Tab applies tui.theme preference" true
    (Theme.equal_preset m_s_tab.theme_preset Theme.Paper_light);
  Alcotest.(check int) "R4 Settings Tab leaves 0 stale dirty_fields for tui.*" 0
    (Config_store.dirty_count m_s_tab.config);
  Alcotest.(check bool) "R4 Settings Tab emits Post_tui_preference" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_tui_preference _; _ } -> true
         | _ -> false)
       cmds_s_tab);

  (* R5: Composer popup 5a (Esc+cursor preserves dismissed), 5b (mid-line cursor), 5c (exact match first) *)
  let m_p5a =
    {
      base with
      drafts = base.drafts |> Drafts.set_focus true |> Drafts.set_current_text "/he";
    }
  in
  let m_p5a_esc, _ = step m_p5a (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "R5a Esc dismisses popup" true
    m_p5a_esc.drafts.popup_dismissed;
  let m_p5a_left, _ = step m_p5a_esc (mk_key Keymap.Input.Left) in
  Alcotest.(check bool) "R5a Left arrow keeps popup_dismissed = true" true
    m_p5a_left.drafts.popup_dismissed;
  let m_p5a_home, _ = step m_p5a_left (mk_key Keymap.Input.Home) in
  Alcotest.(check bool) "R5a Home preserves popup_dismissed = true" true
    m_p5a_home.drafts.popup_dismissed;
  let m_p5b_mid =
    {
      base with
      drafts =
        base.drafts
        |> Drafts.set_focus true
        |> Drafts.set_current_text_and_cursor ~text:"foo bar @alp" ~cursor:4;
    }
  in
  Alcotest.(check bool) "R5b cursor before @alp does NOT open mention popup"
    true
    (match Composer_popup.resolve m_p5b_mid with
     | Composer_popup.Composer_popup_none -> true
     | _ -> false);
  let m_p5b_end, _ = step m_p5b_mid (mk_key Keymap.Input.End) in
  Alcotest.(check int) "R5b End moves cursor to end (not hijacked by popup)" 12
    (Drafts.current_draft m_p5b_end.drafts).cursor;
  let m_p5b_ins =
    {
      base with
      drafts =
        base.drafts
        |> Drafts.set_focus true
        |> Drafts.set_current_text_and_cursor ~text:"hi @alp world" ~cursor:7;
    }
  in
  let m_p5b_tab, _ = step m_p5b_ins (mk_key Keymap.Input.Tab) in
  Alcotest.(check string) "R5b Tab replaces only @alp and keeps trailing ' world'"
    "hi @alpha world" (Drafts.current_draft m_p5b_tab.drafts).text;
  let m_p5c =
    let k_dev = mk_keeper ~name:"alpha-dev" ~company:"core" ~health:Wire_keepers_roster.Keeper_healthy in
    let k_exact = mk_keeper ~name:"alpha" ~company:"core" ~health:Wire_keepers_roster.Keeper_healthy in
    let fleet = Fleet_roster.apply_keepers ~observed_at:t0 [ k_dev; k_exact ] base.fleet in
    {
      base with
      fleet;
      drafts =
        base.drafts
        |> Drafts.set_focus true
        |> Drafts.set_current_text "/keeper alpha";
    }
  in
  let m_p5c_ent, _ = step m_p5c (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "R5c '/keeper alpha' executes exact 'alpha' (not 'alpha-dev')"
    true
    (Nav.equal_workspace m_p5c_ent.nav.workspace Nav.Keepers
     && Option.is_none (Model.active_inspector m_p5c_ent)
     && Option.equal String.equal (Model.selected_keeper_name m_p5c_ent)
          (Some "alpha")
     && Nav.equal_keeper_tab m_p5c_ent.fleet.keeper_dive_tab Nav.Keeper_chat);

  (* R6: z Toggle_zoom scoped to zoomable views & reset on sub-tab/dive/pop; works on Artifacts too! *)
  let m_z_pulse, _ = step base (char_key "z") in
  Alcotest.(check bool) "R6 'z' on Pulse is a no-op (zoomed stays false)" false
    m_z_pulse.nav.zoomed;
  let m_z_kw =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_wiki base.knowledge;
    }
  in
  let m_z_kw1, _ = step m_z_kw (char_key "z") in
  Alcotest.(check bool) "R6 'z' on Knowledge > Wiki toggles zoomed = true" true
    m_z_kw1.nav.zoomed;
  let m_z_space, _ = step m_z_kw1 (char_key " ") in
  Alcotest.(check bool) "R6 Space never switches screens out of Wiki" true
    (Nav.equal_knowledge_tab m_z_space.knowledge.active_tab Nav.Knowledge_wiki);
  let m_z_tab, _ = step m_z_kw1 (char_key "]") in
  Alcotest.(check bool) "R6 cycle_sub_tab Wiki->Artifacts resets zoomed = false" false
    m_z_tab.nav.zoomed;
  Alcotest.(check bool) "R6 ']' from Wiki reaches 1st-class Knowledge_artifacts" true
    (Nav.equal_knowledge_tab m_z_tab.knowledge.active_tab Nav.Knowledge_artifacts);
  let m_z_art2, _ = step m_z_tab (char_key "z") in
  Alcotest.(check bool) "R6 'z' on Knowledge_artifacts toggles zoomed = true" true
    m_z_art2.nav.zoomed;
  let m_z_dive, _ = Nav_open.open_inspector m_z_kw1 (Nav.Tool_inspector "masc_status") in
  Alcotest.(check bool) "R6 open_inspector resets zoomed = false" false
    m_z_dive.nav.zoomed;
  let m_z_filtered =
    { m_z_kw1 with knowledge = Knowledge_store.set_filter "arch" m_z_kw1.knowledge }
  in
  let m_z_esc, _ = step m_z_filtered (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "R6 Esc on a zoomed view resets zoomed = false" false
    m_z_esc.nav.zoomed;
  Alcotest.(check string) "R6 Esc unzooms before clearing the filter" "arch"
    m_z_esc.knowledge.filter_query;
  let m_z_esc2, _ = step m_z_esc (mk_key Keymap.Input.Escape) in
  Alcotest.(check string) "R6 second Esc clears the filter" ""
    m_z_esc2.knowledge.filter_query;

  (* R7 & R8: Bounded scroll on End, Micro composer/paste lock, Work_inbox/Tasks_schedules pane counts, Palette Tab clamp *)
  let m_h, _ = step base (char_key "?") in
  let m_h_end, _ = step m_h (mk_key Keymap.Input.End) in
  (* Even in one column each group adds at most a heading and a spacer.
     Use this as a limit on key presses, independent of the End action. *)
  let groups =
    Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang:m_h.lang
  in
  let max_steps = Keymap.help_entry_count groups + (2 * List.length groups) in
  let rec bottom remaining (m : Model.t) =
    if remaining = 0 then Alcotest.fail "Help scrolls past every shortcut";
    let next, _ = step m (mk_key Keymap.Input.Down) in
    if next.nav.help_scroll_offset = m.nav.help_scroll_offset then
      m.nav.help_scroll_offset
    else bottom (remaining - 1) next
  in
  let last = bottom max_steps m_h in
  Alcotest.(check bool) "R8 Help has another page" true (last > 0);
  Alcotest.(check int) "R8 Help End reaches the last page reached with Down"
    last m_h_end.nav.help_scroll_offset;
  let m_h_dn, _ = step m_h_end (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "R8 Help Down at End clamps"
    m_h_end.nav.help_scroll_offset m_h_dn.nav.help_scroll_offset;
  let m_micro = populated_model ~cols:60 ~rows:20 () in
  let m_micro_i, _ = step m_micro (char_key "i") in
  Alcotest.(check bool) "R8 Micro blocks Focus_composer ('i')" false
    (Drafts.is_focused m_micro_i.drafts);
  let m_micro_p, _ = Update.step ~now:t0 m_micro (Msg.Paste_text "hello") in
  Alcotest.(check string) "R8 Micro blocks apply_paste" ""
    (Drafts.current_draft m_micro_p.drafts).text;
  let m_inb_empty =
    let m0 =
      {
        base with
        nav = { base.nav with workspace = Nav.Work; pane_index = 1 };
        work = Work_store.set_tab Nav.Work_inbox base.work;
      }
    in
    fst (Nav_filter.set_active_filter_query "zzz-no-match" m0)
  in
  Alcotest.(check int) "R8 Work_inbox filtered-empty => focusable_pane_count = 1" 1
    (Pane_layout.focusable_pane_count m_inb_empty);
  Alcotest.(check int) "R8 set_active_filter_query clamps pane_index to 0" 0
    m_inb_empty.nav.pane_index;
  let m_pal_hi =
    {
      base with
      nav = { base.nav with overlay = Some Nav.Palette };
      palette = { mode = Model.Palette_commands; query = ""; selected = 999 };
    }
  in
  let m_pal_tab, _ = step m_pal_hi (mk_key Keymap.Input.Tab) in
  Alcotest.(check int) "R8 Palette Tab clamps stale high selected before wrap" 0
    m_pal_tab.palette.selected;
  let m_mem_pin =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; zoomed = true; pane_index = 0 };
      knowledge =
        base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.pin_memory_diff_revs ~keeper:None ~from_rev:1
             ~to_rev:2;
    }
  in
  ignore (render_full ~model:m_mem_pin);

  (* R9: Infra_repos_changes follows the selected repository; a stale reply is dropped *)
  let repo_no_keeper : Wire_infra.repository =
    {
      id = "repo-empty";
      name = "masc-empty";
      url = "https://example.invalid/masc-empty";
      resolved_local_path = "/workspace/masc-empty";
      default_branch = Some "main";
      auto_sync = false;
      status = Wire_infra.Repo_active;
      keepers = [];
      pulls = Pulls_not_read;
    }
  in
  let listed repositories : Wire_infra.repository_list =
    { repositories; reader_problem = None; repositories_error = None }
  in
  let m_ir0 =
    let repos_with_empty =
      Infra_store.filtered_repositories base.infra @ [ repo_no_keeper ]
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_repos_changes
        |> Infra_store.apply_repositories ~observed_at:t0 (listed repos_with_empty);
    }
  in
  let m_ir1, cmds_ir1 = step m_ir0 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "R9 moving to repo-docs asks for repo-docs' activity"
    true
    (has_cmd
       (function
         | Cmd.Http_get
             { req = Cmd.Get_repository_activity { repo_id = "repo-docs" }; _ }
           ->
             true
         | _ -> false)
       cmds_ir1);
  let stale_activity : Wire_infra.repository_activity =
    {
      window_hours = 24.0;
      changes =
        [
          {
            path = "stale/alpha.ml";
            keeper = "alpha";
            turn_ref = None;
            change = Wire_infra.Change_write { content = "stale\n" };
            line_evidence = None;
            succeeded = true;
          };
        ];
      incomplete = 0;
      unattributed = 0;
    }
  in
  let m_ir_stale, _ =
    Update.step ~now:t0 m_ir1
      (Msg.Http_reply
         {
           epoch = m_ir1.epoch;
           reply =
             Msg.Reply_repository_activity
               { repo_id = "repo-masc"; result = Ok stale_activity };
         })
  in
  Alcotest.(check (list string))
    "R9 a reply for repo-masc is dropped while repo-docs is selected" []
    (List.map
       (fun (fc : Wire_infra.file_change) -> fc.path)
       (Infra_store.repo_changes m_ir_stale.infra));
  Alcotest.(check (option string)) "R9 the slot stays on repo-docs"
    (Some "repo-docs")
    (Option.map
       (fun (slot : Infra_store.repo_activity) -> slot.repo_id)
       m_ir_stale.infra.repo_activity);
  let m_ir_empty, cmds_ir_empty = step m_ir1 (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "R9 a repo whose answer is not in has focusable_pane_count = 2" 2
    (Pane_layout.focusable_pane_count m_ir_empty);
  Alcotest.(check bool)
    "R9 a repo with no assigned keepers still asks for its activity" true
    (has_cmd
       (function
         | Cmd.Http_get
             { req = Cmd.Get_repository_activity { repo_id = "repo-empty" }; _ }
           ->
             true
         | _ -> false)
       cmds_ir_empty);
  let opens_or_says url =
    let infra =
      Infra_store.apply_repositories ~observed_at:t0
        (listed [ { repo_no_keeper with url } ])
        m_ir0.infra
    in
    let m, cmds = step { m_ir0 with infra } (char_key "o") in
    ( has_cmd (function Cmd.Open_external_url _ -> true | _ -> false) cmds
    , Option.is_some m.toast )
  in
  Alcotest.(check (pair bool bool)) "R9 'o' opens a repository on the web" (true, false)
    (opens_or_says "https://example.invalid/owner/repo.git");
  Alcotest.(check (pair bool bool)) "R9 'o' says that an SSH remote cannot be opened"
    (false, true)
    (opens_or_says "git@example.invalid:owner/repo.git");

  (* R10: Cross-dive isolation on 'o' (Open_external) & 'y' (Copy_selected) + Wiki slug parity *)
  let m_dive_bleed, _ = Nav_jump.jump_to_goal ~zoomed:true m_ir0 "goal-1" in
  let _, cmds_o = step m_dive_bleed (char_key "o") in
  Alcotest.(check bool) "R10 'o' inside zoomed Goal NEVER opens hidden Infra repo URL"
    false
    (has_cmd
       (function
         | Cmd.Open_external_url url -> Text_util.contains_ci ~needle:"masc" (url :> string)
         | _ -> false)
       cmds_o);
  let _, cmds_y = step m_dive_bleed (char_key "y") in
  Alcotest.(check bool) "R10 'y' inside zoomed Goal copies Goal title (never hidden Infra URL)"
    true
    (has_cmd
       (function
         | Cmd.Copy_clipboard s -> String.equal s "Harden TUI Matrix"
         | _ -> false)
       cmds_y);
  let m_wiki_mismatch =
    let stale_page =
      {
        (mk_wiki_detail ~slug:"stale-other-slug" ~title:"Stale") with
        body_markdown = "See https://stale.example.com/secret";
      }
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge =
        base.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_documents_store.set_wiki_page ~slug:stale_page.slug
             (Observed.known ~observed_at:t0 stale_page);
    }
  in
  let _, cmds_wo = step m_wiki_mismatch (char_key "o") in
  Alcotest.(check bool) "R10 Wiki 'o' refuses URL from mismatched wiki_page slug"
    false
    (has_cmd (function Cmd.Open_external_url _ -> true | _ -> false) cmds_wo);
  let _, cmds_wy = step m_wiki_mismatch (char_key "y") in
  Alcotest.(check bool) "R10 Wiki 'y' falls back to selected slug (never mismatched body)"
    false
    (has_cmd
       (function
         | Cmd.Copy_clipboard s ->
             Text_util.contains_ci ~needle:"stale.example.com" s
         | _ -> false)
       cmds_wy);

  (* R11: Work_inbox Approval Strip parity + Ask N stays active *)
  let m_inb_ask =
    {
      base with
      nav = { base.nav with workspace = Nav.Work };
      work =
        base.work
        |> Work_store.set_tab Nav.Work_inbox
        |> Work_store.set_filter "ask";
    }
  in
  Alcotest.(check bool)
    "R11 Work_inbox Approval Strip hides mismatched tool_approval when Ask is selected"
    true
    (Option.is_none (Fast_approval_strip.fast_approval_strip_item m_inb_ask));
  let _, cmds_inb_ask_n = step m_inb_ask (char_key ~shift:true "N") in
  Alcotest.(check bool) "R11 Work_inbox selected Ask 'N' skips Ask (Post_ask_answer)"
    true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_ask_answer
                   { answers = [ (_, Wire_approvals.Ask_skipped) ]; _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_inb_ask_n);

  (* R12: apply_paste submitting guard + Server_offline clears inline_modal *)
  let m_mod, _ = Nav_forms.open_inline_modal base (Nav.Gate_reject "gate-1") in
  let m_mod_sub =
    {
      m_mod with
      inline_modal =
        Option.map (fun (md : Model.inline_modal_state) -> { md with submitting = true })
          m_mod.inline_modal;
    }
  in
  let m_mod_pasted, _ = Update.step ~now:t0 m_mod_sub (Msg.Paste_text "injected") in
  Alcotest.(check string) "R12 apply_paste blocked while inline_modal submitting"
    ""
    (match m_mod_pasted.inline_modal with
     | Some md -> Modal_form.modal_field_value ~key:"reason" md
     | None -> "missing");
  let m_offline, _ =
    Update.step ~now:t0 m_mod
      (Msg.Server_health_result
         {
           epoch = m_mod.epoch;
           result = Error (Msg.startup_probe_error (Msg.Transport Health.Connect_refused));
         })
  in
  Alcotest.(check bool) "R12 Server_offline clears inline_modal" true
    (Option.is_none m_offline.inline_modal
     && m_offline.nav.overlay = Some (Nav.System_gate Nav.Server_offline));

  (* R13: Auth_gate 'r' emits Get_health, Ok health clears Auth_gate, chrome omits 'Esc return' *)
  let m_auth =
    {
      base with
      lang = Say.Lang_en;
      nav = { base.nav with overlay = Some (Nav.System_gate Nav.Auth_gate) };
    }
  in
  let _, cmds_auth_r = step m_auth (char_key "r") in
  Alcotest.(check bool) "R13 Auth_gate 'r' emits Get_health" true
    (has_cmd
       (function Cmd.Http_get { req = Cmd.Get_health; _ } -> true | _ -> false)
       cmds_auth_r);
  let dummy_health : Wire_common.server_health =
    {
      ok = true;
      live = Some true;
      ready = Some true;
      phase = Some "ready";
      status = "ok";
      version = "0.1.0";
      binary_commit = Some "abc1234";
      uptime_display = Some "10s";
      uptime_sec = Some 10.0;
      scope = Wire_common.Public_health;
      gc = None;
      active_keepers = Some 1;
      auth_methods = Rbac.default_auth_methods;
    }
  in
  let m_auth_probing, cmds_auth_probe =
    Update.step ~now:t0 m_auth
      (Msg.Server_health_result { epoch = m_auth.epoch; result = Ok dummy_health })
  in
  Alcotest.(check bool)
    "R13 Public /health alone keeps Auth_gate open until whoami verifies"
    true
    (Option.equal Nav.equal_overlay m_auth_probing.nav.overlay
       (Some (Nav.System_gate Nav.Auth_gate)));
  Alcotest.(check bool) "R13 /health emits Get_auth_whoami probe"
    true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_auth_whoami; _ } -> true
         | _ -> false)
       cmds_auth_probe);
  let valid_whoami : Wire_common.auth_whoami =
    {
      principal = { kind = Rbac.Human; id = "operator-admin" };
      role = Rbac.Admin;
      binding = { kind = Rbac.Session; id = "ses-admin" };
    }
  in
  let m_auth_ok, _ =
    Update.step ~now:t0 m_auth_probing
      (Msg.Http_reply
         {
           epoch = m_auth_probing.epoch;
           reply = Msg.Reply_auth_whoami (Ok valid_whoami);
         })
  in
  Alcotest.(check bool) "R13 Verified whoami clears Auth_gate" true
    (Option.is_none m_auth_ok.nav.overlay)

let suites =
  [ ( "stateful_journeys"
    , [ Alcotest.test_case "Slash / Palette / Filter journeys" `Quick
            test_journeys_slash_palette_filter
      ; Alcotest.test_case "A palette command that needs more waits in the composer"
            `Quick test_palette_starts_commands_that_need_more
      ; Alcotest.test_case "Selecting an actionable Goal after its predecessor disappears"
            `Quick test_removed_pipeline_goal_requires_selection
      ; Alcotest.test_case
            "Tab / Multi-Pane / Dive / Safety journeys" `Quick
            test_journeys_tab_multipane_dives_safety
      ] )
  ]
