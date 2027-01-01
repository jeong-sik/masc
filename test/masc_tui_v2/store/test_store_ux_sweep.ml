open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_ux_sweep_12_fixes () =
  let t0 = Clock.Mono.of_ns 10_000_000_000L in
  let step_at ~now m k = Update.step ~now m (Msg.Key_event k) in
  let step m k = step_at ~now:t0 m k in
  let mk_key ?(ctrl = false) ?(alt = false) ?(shift = false) k =
    { Keymap.Input.key = k; mods = { ctrl; alt; shift } }
  in
  let char_k ?(ctrl = false) ?(alt = false) ?(shift = false) c =
    mk_key ~ctrl ~alt ~shift (Keymap.Input.Char c)
  in
  let has_cmd pred cmds =
    List.exists pred cmds
  in
  let ws_id : Wire_common.workspace_identity =
    {
      instance_id = Some "inst-1";
      base_path = "/tmp/ws";
      masc_root = "/tmp/ws/.masc";
      workspace_sha256 =
        Some "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    }
  in
  let base_with_ws =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:150 ~rows:42 () in
    {
      m0 with
      server_identity =
        {
          m0.server_identity with
          workspace = Some ws_id;
          observer_instance_id = Some "inst-1";
        };
    }
  in

  (* === 1. Pulse Human Attention selection truthfulness (Y/N/J/Enter) === *)
  let ta0 : Wire_approvals.held_tool_approval =
    {
      approval_id = "ta-0";
      tool_call_id = "tc-0";
      keeper = "alpha";
      tool = "bash";
      args_preview = "ls";
      question = "Allow ls?";
      because = None;
      asked_at = 100.0;
      timeout_sec = Some 60.0;
      viewer_can_answer = true;
    }
  in
  let ask1 : Wire_approvals.ask_row =
    {
      ask_id = "ask-1";
      keeper = "beta";
      context = Some "ctx";
      asked_at = 200.0;
      questions =
        [
          {
            question_id = "q1";
            header = "Choice";
            prompt = "Choose approach";
            choices =
              [
                { choice_id = "c1"; label = "Option A"; description = None };
                { choice_id = "c2"; label = "Option B"; description = None };
              ];
            mode = Wire_approvals.Ask_single;
            allow_free_text = true;
            free_text_hint = None;
          };
        ];
      resolution = Wire_approvals.Ask_open;
      viewer_can_answer = true;
    }
  in
  let goal2 : Wire_goals.goal =
    {
      id = "goal-2";
      node_id = "node-goal-2";
      title = "Ship feature";
      measure = "Tests pass";
      procedure = "Run dune";
      priority = 1;
      phase = Wire_goals.Awaiting_confirmation;
      due_date = None;
      created_at = Some "2026-01-01T00:00:00Z";
      updated_at = Some "2026-01-02T00:00:00Z";
      criterion_verdict = Wire_goals.Criterion_valid;
      criterion_revision = Some "rev-1";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      last_review_note = None;
      last_review_at = None;
      proof = Wire_goals.Proof_idle;
    }
  in
  let m_pulse =
    let work =
      base_with_ws.work
      |> Work_store.apply_tool_approvals ~observed_at:t0 [ ta0 ]
      |> Work_store.apply_asks ~observed_at:t0 [ ask1 ]
      |> Work_store.apply_planning ~observed_at:t0
           (Tui_planning_fixture.snapshot ~goals:[ goal2 ] ~tasks:[])
    in
    Model.rebuild_attention { base_with_ws with work }
  in
  (* A member owns the Keeper of ta-0. The row says so, and Y answers it. A row
     that is another person's to answer sends nothing, for an Admin too. *)
  let approvals_sent ~auth_session ~viewer_can_answer =
    let work =
      Work_store.apply_tool_approvals ~observed_at:t0
        [ { ta0 with viewer_can_answer } ]
        base_with_ws.work
    in
    let m = Model.rebuild_attention { base_with_ws with auth_session; work } in
    let _, cmds = Update.execute_action ~now:t0 m Keymap.Fast_approve_top in
    has_cmd
      (function
        | Cmd.Http_post { req = Cmd.Post_tool_approval _; _ } -> true
        | _ -> false)
      (Rbac_policy.filter_cmds auth_session cmds)
  in
  Alcotest.(check bool) "the Keeper's owner approves" true
    (approvals_sent ~auth_session:Rbac.worker_session ~viewer_can_answer:true);
  Alcotest.(check bool) "an Admin cannot approve for another person's Keeper" false
    (approvals_sent ~auth_session:Rbac.admin_session ~viewer_can_answer:false);
  (* Move cursor to row 1 (ask-1) *)
  let m_p1, _ = step m_pulse (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "Item 1: strip shows exact selected row 1 (ask-1)" true
    (match Fast_approval_strip.fast_approval_strip_item m_p1 with
     | Some { payload = Attention.Payload_ask a; _ } -> String.equal a.ask_id "ask-1"
     | _ -> false);
  let m_p1_y, cmds_p1_y = step m_p1 (char_k ~shift:true "Y") in
  Alcotest.(check bool) "Item 1: Y on selected ask-1 opens Ask_answer (never approves ta-0)"
    true
    (Option.equal Nav.equal_overlay m_p1_y.nav.overlay (Some Nav.Ask_answer)
     && (match m_p1_y.ask_modal with
         | Some am -> String.equal am.ask.ask_id "ask-1"
         | None -> false)
     && not
          (has_cmd
             (function
               | Cmd.Http_post { req = Cmd.Post_tool_approval _; _ } -> true
               | _ -> false)
             cmds_p1_y));
  let _, cmds_p1_n = step m_p1 (char_k ~shift:true "N") in
  Alcotest.(check bool) "Item 1: N on selected ask-1 skips ask-1" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_ask_answer { ask_id = "ask-1"; _ }; _ } -> true
         | _ -> false)
       cmds_p1_n);
  let m_p1_enter, _ = step m_p1 (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Item 1: Enter on selected ask-1 opens Ask_answer" true
    (Option.equal Nav.equal_overlay m_p1_enter.nav.overlay (Some Nav.Ask_answer));
  let m_p1_j, _ = step m_p1 (char_k ~shift:true "J") in
  Alcotest.(check bool) "Item 1: J on selected ask-1 opens Ask_answer for ask-1" true
    (Option.equal Nav.equal_overlay m_p1_j.nav.overlay (Some Nav.Ask_answer)
     && match m_p1_j.ask_modal with
        | Some am -> String.equal am.ask.ask_id "ask-1"
        | None -> false);
  (* Move cursor to row 2 (goal-2) *)
  let m_p2, _ = step m_p1 (mk_key Keymap.Input.Down) in
  let m_p2_y, _ = step m_p2 (char_k ~shift:true "Y") in
  let m_p2_enter, _ = step m_p2 (mk_key Keymap.Input.Enter) in
  let m_p2_j, _ = step m_p2 (char_k ~shift:true "J") in
  List.iter
    (fun (lbl, (m_res : Model.t)) ->
      Alcotest.(check bool) lbl true
        (Option.is_none (Model.active_inspector m_res)
         && Nav.equal_workspace m_res.nav.workspace Nav.Work
         && Nav.equal_work_tab m_res.work.active_tab Nav.Work_pipeline
         && m_res.nav.zoomed
         &&
         match Work_store.selected_goal m_res.work with
         | Some g -> String.equal g.id "goal-2"
         | None -> false))
    [
      ("Item 1: Y on selected goal-2 jumps to zoomed Goal", m_p2_y);
      ("Item 1: Enter on selected goal-2 jumps to zoomed Goal", m_p2_enter);
      ("Item 1: J on selected goal-2 jumps to zoomed Goal", m_p2_j);
    ];
  (* Mark selected row 2 in-flight: Y must NOT silently jump to row 0 (ta-0)! *)
  let m_p2_inflight =
    {
      m_p2 with
      attention = Attention.mark_in_flight ~id:"goal:goal-2" m_p2.attention;
    }
  in
  Alcotest.(check bool) "Item 1: in-flight selected row does not jump strip to row 0"
    true
    (Option.is_none (Fast_approval_strip.fast_approval_strip_item m_p2_inflight));
  let _, cmds_inflight_y = step m_p2_inflight (char_k ~shift:true "Y") in
  Alcotest.(check int) "Item 1: Y on in-flight row 2 never approves row 0" 0
    (List.length cmds_inflight_y);

  (* === 2. Chat Composer PgUp/PgDn scrolling with draft & cursor preserved === *)
  let chat_msgs =
    List.init 60 (fun i ->
        {
          Wire_chat_history.id = Printf.sprintf "m-%d" i;
          role = (if i mod 2 = 0 then Wire_chat_history.Role_user else Wire_chat_history.Role_assistant);
          content = Printf.sprintf "Message line %d with enough text to wrap and scroll cleanly" i;
          ts_unix = 1000.0 +. Float.of_int i;
          turn_ref = None;
          model_used = None;
          tool_call_id = None;
          tool_call_name = None;
          execution_id = None;
          provenance = None;
          failure_kind = None;
          thinking = None;
          retained_images = [];
          tool_meta = None;
          trace_tools = [];
        })
  in
  let keeper_alpha : Wire_keepers_roster.keeper_summary =
    {
      name = "alpha";
      group = Some "core";
      company = "core";
      health = Wire_keepers_roster.Keeper_healthy;
      paused = false;
      keepalive_running = true;
      activation_mode = Wire_keepers_roster.Activation_autonomous;
      runtime = Wire_keepers_roster.Runs_on "glm";
      model_id = Some "glm";
      current_task_id = None;
      context = Observed.unreported;
      total_turns = Observed.known ~observed_at:t0 5;
      last_turn_at_unix = None;
      active_turn = None;
    }
  in
  let fleet_chat =
    Fleet_state.empty
    |> Fleet_roster.apply_roster ~observed_at:t0
         { keepers = [ keeper_alpha ]; unreadable = []; declared = [] }
    |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha"
         { messages = chat_msgs; next_cursor = None; has_more = false }
  in
  let drafts_focused =
    Drafts.empty
    |> Drafts.set_active_keeper "alpha"
    |> Drafts.set_focus true
    |> Drafts.insert_text "hello draft"
    |> Drafts.edit (Move Left)
    |> Drafts.edit (Move Left)
  in
  let expected_cursor = (Drafts.current_draft drafts_focused).cursor in
  let m_dive_chat =
    {
      base_with_ws with
      nav =
        {
          base_with_ws.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet = fleet_chat;
      drafts = drafts_focused;
    }
  in
  let m_dc_up, _ = step m_dive_chat (mk_key Keymap.Input.Page_up) in
  Alcotest.(check bool) "Item 2: Keepers Focus Mode Chat PgUp scrolls while composer focused"
    true
    (m_dc_up.fleet.chat_scroll_offset > 0
     && Drafts.is_focused m_dc_up.drafts
     && String.equal (Drafts.current_draft m_dc_up.drafts).text "hello draft"
     && Int.equal (Drafts.current_draft m_dc_up.drafts).cursor expected_cursor);
  let m_dc_dn, _ = step m_dc_up (mk_key Keymap.Input.Page_down) in
  Alcotest.(check bool) "Item 2: Keepers Focus Mode Chat PgDn scrolls back down" true
    (m_dc_dn.fleet.chat_scroll_offset < m_dc_up.fleet.chat_scroll_offset
     && Drafts.is_focused m_dc_dn.drafts);
  let m_split_chat =
    {
      base_with_ws with
      nav = { base_with_ws.nav with workspace = Nav.Keepers; pane_index = 0 };
      fleet = fleet_chat;
      drafts = drafts_focused;
    }
  in
  let m_sc_up, _ = step m_split_chat (mk_key Keymap.Input.Page_up) in
  Alcotest.(check bool)
    "Item 2: Keepers embedded split Chat PgUp scrolls even from pane 0 with draft intact"
    true
    (m_sc_up.fleet.chat_scroll_offset > 0
     && Drafts.is_focused m_sc_up.drafts
     && String.equal (Drafts.current_draft m_sc_up.drafts).text "hello draft"
     && Int.equal (Drafts.current_draft m_sc_up.drafts).cursor expected_cursor);

  (* === 3. Ctrl+Q 2-press armed confirmation guard === *)
  let ctrl_q = char_k ~ctrl:true "q" in
  let m_q1, cmds_q1 = step_at ~now:t0 base_with_ws ctrl_q in
  Alcotest.(check bool) "Item 3: 1st Ctrl+Q arms quit and emits 0 Quit cmds" true
    (Option.is_some m_q1.quit_armed_at
     && Option.is_some m_q1.toast
     && not (has_cmd (function Cmd.Quit _ -> true | _ -> false) cmds_q1));
  let m_q2, cmds_q2 = step_at ~now:(Clock.Mono.after_s t0 1.0) m_q1 ctrl_q in
  Alcotest.(check bool) "Item 3: 2nd Ctrl+Q within 2.5s quits cleanly" true
    (Option.is_none m_q2.quit_armed_at
     && has_cmd (function Cmd.Quit Exit_reason.Quit_key -> true | _ -> false) cmds_q2);
  let m_q_tick, _ =
    Update.step ~now:(Clock.Mono.after_s t0 3.0) m_q1
      (Msg.Tick { wall_unix = 1000.0 })
  in
  Alcotest.(check bool) "Item 3: Tick past 2.5s disarms quit_armed_at" true
    (Option.is_none m_q_tick.quit_armed_at);
  let m_q_rearm, cmds_q_rearm =
    step_at ~now:(Clock.Mono.after_s t0 3.1) m_q_tick ctrl_q
  in
  Alcotest.(check bool) "Item 3: Ctrl+Q after expiry re-arms instead of quitting" true
    (Option.is_some m_q_rearm.quit_armed_at
     && not (has_cmd (function Cmd.Quit _ -> true | _ -> false) cmds_q_rearm));
  let m_p_arm, _ = step_at ~now:t0 m_pulse ctrl_q in
  let m_q_cancel, _ =
    step_at ~now:(Clock.Mono.after_s t0 0.4) m_p_arm (char_k "j")
  in
  Alcotest.(check bool)
    "Item 3: non-Esc key 'j' disarms quit_armed_at, clears arm toast AND executes normal Move Down"
    true
    (Option.is_none m_q_cancel.quit_armed_at
     && Option.is_none m_q_cancel.toast
     && Int.equal m_q_cancel.attention.triage_index 1);
  let m_comp_arm, _ = step_at ~now:t0 m_dive_chat ctrl_q in
  let m_comp_typed, _ =
    step_at ~now:(Clock.Mono.after_s t0 0.4) m_comp_arm (char_k "x")
  in
  Alcotest.(check bool)
    "Item 3: typing 'x' in focused composer while quit-armed disarms AND inserts 'x'"
    true
    (Option.is_none m_comp_typed.quit_armed_at
     && Option.is_none m_comp_typed.toast
     && String.equal (Drafts.current_draft m_comp_typed.drafts).text
          "hello draxft");

  (* === 4. Esc dive pop restores exact return_pane & return_zoomed === *)
  let m_from_p2 =
    { base_with_ws with nav = { base_with_ws.nav with workspace = Nav.Pulse; pane_index = 2 } }
  in
  let m_dived_p2, _ =
    Nav_open.open_inspector m_from_p2 (Nav.Tool_inspector "masc_status")
  in
  let m_popped_p2, _ = step m_dived_p2 (mk_key Keymap.Input.Escape) in
  Alcotest.(check int) "Item 4: Esc restores exact Pulse pane_index=2" 2
    m_popped_p2.nav.pane_index;
  Alcotest.(check bool) "Item 4: inspector_return cleared on close" true
    (Option.is_none m_popped_p2.nav.inspector_return);
  let m_zoom_know =
    {
      base_with_ws with
      nav =
        {
          base_with_ws.nav with
          workspace = Nav.Knowledge;
          pane_index = 1;
          zoomed = true;
        };
    }
  in
  let m_z_dived, _ =
    Nav_open.open_inspector m_zoom_know (Nav.Tool_inspector "masc_status")
  in
  let m_z_popped, _ = step m_z_dived (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Item 4: Esc restores exact zoomed=true state" true
    m_z_popped.nav.zoomed;
  let m_sw, _ = Nav_jump.switch_workspace m_z_dived Nav.Pulse in
  Alcotest.(check bool) "Item 4: switch_workspace clears inspector and inspector_return" true
    (Option.is_none m_sw.nav.inspector && Option.is_none m_sw.nav.inspector_return);

  (* === 6 & 7. Work > Goals phase filter/sort & Goal_dive 2-section Enter drill === *)
  let mk_goal id phase priority updated_at =
    { goal2 with id; title = "Goal " ^ id; phase; priority; updated_at = Some updated_at }
  in
  let g_exec = mk_goal "g-exec" Wire_goals.Executing 2 "2026-01-01T00:00:00Z" in
  let g_ver = mk_goal "g-ver" Wire_goals.Verifying 1 "2026-01-03T00:00:00Z" in
  let g_paused =
    mk_goal "g-paused" (Wire_goals.Paused Wire_goals.Resume_executing) 3
      "2026-01-02T00:00:00Z"
  in
  let g_done = mk_goal "g-done" Wire_goals.Completed 4 "2026-01-04T00:00:00Z" in
  let mk_task id gid status desc =
    {
      Wire_tasks.id;
      title = "Task " ^ id;
      description = Some desc;
      status;
      priority = 1;
      goal_link = Wire_tasks.Linked gid;
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let long_desc =
    String.concat "\n"
      (List.init 65 (fun i -> Printf.sprintf "Description paragraph line %d with details." i))
  in
  let tk1 =
    mk_task "tk-1" "g-exec"
      (Wire_tasks.AwaitingVerification
         {
           assignee = "alpha";
           started_at = "2026-01-01T00:00:00Z";
           submitted_at = "2026-01-01T01:00:00Z";
           verification_id = "ver-1";
         })
      long_desc
  in
  let tk2 =
    mk_task "tk-2" "g-exec"
      (Wire_tasks.Done
         {
           assignee = "alpha";
           completed_at = "2026-01-01T02:00:00Z";
           notes = None;
         })
      "Short"
  in
  let mk_verif req_id task_id obs =
    {
      Wire_verification.request_id = req_id;
      task_id;
      task_title = "Task " ^ task_id;
      submitted_by = "alpha";
      created_at_unix = Some 1000.0;
      completion_contract = [ "check-1" ];
      required_artifacts = Ok [ "art-1" ];
      submitted_evidence = Wire_verification.Submitted [ "ev-1" ];
      evidence_projection_error = None;
      review_observation = obs;
    }
  in
  let v1 = mk_verif "ver-1" "tk-1" None in
  let v2 =
    mk_verif "ver-2" "tk-2"
      (Some
         {
           Wire_verification.state = Wire_verification.Review_approved;
           actor = "verifier";
           detail = "looks good";
         })
  in
  let m_work =
    let work =
      base_with_ws.work
      |> Work_store.set_tab Nav.Work_pipeline
      |> Work_store.apply_planning ~observed_at:t0
           (Tui_planning_fixture.snapshot ~goals:[ g_exec; g_ver; g_paused; g_done ] ~tasks:[ tk1; tk2 ])
      |> Work_store.apply_verifications ~observed_at:t0 [ v1; v2 ]
    in
    { base_with_ws with nav = { base_with_ws.nav with workspace = Nav.Work }; work }
  in
  (* Item 6: Space cycles phase filter (0 POSTs) and Esc resets to All *)
  let m_f1, cmds_f1 = step m_work (char_k " ") in
  Alcotest.(check bool) "Item 6: Space filters to Active (Executing only, 0 POSTs)" true
    (Work_store.equal_goal_phase_filter m_f1.work.goal_phase_filter
       Work_store.Goal_filter_active
     && List.length (Work_store.filtered_goals m_f1.work) = 1
     && List.length cmds_f1 = 0);
  let m_f2, _ = step m_f1 (char_k " ") in
  Alcotest.(check bool) "Item 6: 2nd Space filters to Verifying" true
    (Work_store.equal_goal_phase_filter m_f2.work.goal_phase_filter
       Work_store.Goal_filter_verifying
     && List.length (Work_store.filtered_goals m_f2.work) = 1);
  let m_f_esc, _ = step m_f2 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Item 6: Esc resets non-All goal filter back to All" true
    (Work_store.equal_goal_phase_filter m_f_esc.work.goal_phase_filter
       Work_store.Goal_filter_all
     && List.length (Work_store.filtered_goals m_f_esc.work) = 4);
  (* Item 6: S cycles sort Default -> Phase -> Progress -> Recent -> Default *)
  let m_s1, _ = step m_work (char_k ~shift:true "S") in
  let m_s2, _ = step m_s1 (char_k ~shift:true "S") in
  let m_s3, _ = step m_s2 (char_k ~shift:true "S") in
  Alcotest.(check bool) "Item 6: S cycles Goal sort Default -> Phase -> Progress -> Recent" true
    (Work_store.equal_goal_sort_mode m_work.work.goal_sort_mode
       Work_store.Goal_sort_default
     && Work_store.equal_goal_sort_mode m_s1.work.goal_sort_mode
          Work_store.Goal_sort_phase
     && (match Work_store.filtered_goals m_s1.work with
        | first :: _ -> String.equal first.id "g-ver"
        | [] -> false)
     && Work_store.equal_goal_sort_mode m_s2.work.goal_sort_mode
          Work_store.Goal_sort_progress
     && Work_store.equal_goal_sort_mode m_s3.work.goal_sort_mode
          Work_store.Goal_sort_recent
     && match Work_store.filtered_goals m_s3.work with
        | first :: _ -> String.equal first.id "g-done"
        | [] -> false);

  (* Item 7: Zoomed Work > Goals 2 sections (Linked Tasks & Verifier Runs) + Enter drill *)
  let m_gd, _ = Nav_jump.jump_to_goal ~zoomed:true m_work "g-exec" in
  Alcotest.(check int) "Item 7: Zoomed Goal has 2 focusable panes" 2
    (Pane_layout.focusable_pane_count m_gd);
  let m_gd_down, _ = step m_gd (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Item 7: Zoomed Goal pane 0 Down moves task cursor to 1" 1
    m_gd_down.work.goal_dive_task_index;
  let m_gd_td, _ = step m_gd_down (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Item 7: Zoomed Goal pane 0 Enter jumps to Work > Tasks zoomed on tk-2" true
    (Option.is_none (Model.active_inspector m_gd_td)
     && Nav.equal_workspace m_gd_td.nav.workspace Nav.Work
     && Nav.equal_work_tab m_gd_td.work.active_tab Nav.Work_tasks
     && m_gd_td.nav.zoomed
     &&
     match Work_store.selected_task m_gd_td.work with
     | Some tk -> String.equal tk.id "tk-2"
     | None -> false);
  let m_gd_tab, _ = step m_gd (mk_key Keymap.Input.Tab) in
  Alcotest.(check int) "Item 7: Zoomed Goal Tab focuses pane 1 (Verifier Runs)" 1
    m_gd_tab.nav.pane_index;
  let m_gd_vdown, _ = step m_gd_tab (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "Item 7: Zoomed Goal pane 1 Down selects 2nd verifier run" 1
    m_gd_vdown.work.goal_dive_verif_index;
  let m_gd_vd, _ = step m_gd_vdown (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Item 7: Zoomed Goal pane 1 Enter opens Verification_inspector ver-2"
    true
    (match Model.active_inspector m_gd_vd with
     | Some (Nav.Verification_inspector "ver-2") -> true
     | _ -> false);
  let m_gd_back, _ = step m_gd_vd (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Item 4+7: Esc from Verification_inspector restores zoomed Goal pane 1"
    true (m_gd_back.nav.zoomed && m_gd_back.nav.pane_index = 1);

  (* === 8. Harness_overrule auto-seed + missing-hash block + Schedule_form prefill === *)
  let hash64 =
    "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
  in
  let m_gd_nohh_h, _ = step m_gd (char_k "h") in
  Alcotest.(check bool) "Item 8: Zoomed Goal [h] without harness verdict warns, no empty modal"
    true
    (Option.is_none m_gd_nohh_h.nav.overlay && Option.is_some m_gd_nohh_h.toast);
  let hh_linked : Wire_verification.harness_health =
    {
      generated_at = 1795254000.0;
      scope_note = "last 7d";
      last_signal_at = Some 1795253900.0;
      calibration =
        {
          total_verdicts = 1;
          approve_count = 1;
          reject_count = 0;
          labeled_count = 1;
          false_positive_count = 0;
          false_negative_count = 0;
          agreement_rate = Some 1.0;
          distinct_runtime_count = 1;
          verdicts_with_generator_runtime = 1;
          distinct_runtime_rate = Some 1.0;
          unreadable_record_count = 0;
        };
      recent_verdicts =
        [
          {
            timestamp = 1700000000.0;
            task_id = "tk-1";
            task_title = "Task tk-1";
            agent_name = "alpha";
            decision = Wire_verification.Harness_approve;
            reason = "";
            evaluator_runtime = "glm";
            notes_hash = hash64;
            review_request_id = Some v1.request_id;
          };
        ];
      unreadable_verdicts_count = 0;
    }
  in
  let m_gd_hh =
    { m_gd with work = Work_store.apply_harness_health ~observed_at:t0 hh_linked m_gd.work }
  in
  let m_gd_hh_h, _ = step m_gd_hh (char_k "h") in
  Alcotest.(check bool)
    "Item 8: Goal_dive [h] binds the linked hash and starts on reason"
    true
    (Option.equal Nav.equal_overlay m_gd_hh_h.nav.overlay
       (Some (Nav.Inline_action (Nav.Harness_overrule hash64)))
     && match m_gd_hh_h.inline_modal with
        | Some md -> md.active_field = 1
        | None -> false);
  let m_sched_tab =
    {
      m_work with
      auth_session = Rbac.admin_session;
      work = Work_store.set_tab Nav.Work_schedules m_work.work;
      drafts = Drafts.set_active_keeper "alpha" m_work.drafts;
    }
  in
  let m_sched_modal, _ = step m_sched_tab (char_k "n") in
  Alcotest.(check bool) "Item 8: Schedule_form pre-fills active keeper and jumps to field 2"
    true
    (match m_sched_modal.inline_modal with
     | Some md ->
         String.equal (Modal_form.modal_field_value ~key:"keeper" md) "alpha"
         && md.active_field = 2
     | None -> false);

  (* === 9. Eliminate 'a'/'x' HTTP 400 + Goal_drop note modal + error extraction === *)
  (* 9a. Already-approved verification 'a' and 'x' emit 0 HTTP POSTs *)
  let m_vd_done, _ =
    Nav_open.open_inspector m_work (Nav.Verification_inspector "ver-2")
  in
  let m_vd_done_a, cmds_vda = step m_vd_done (char_k "a") in
  let m_vd_done_x, cmds_vdx = step m_vd_done (char_k "x") in
  Alcotest.(check bool) "Item 9: 'a' on approved verification blocked locally (0 POSTs)"
    true
    (Option.is_some m_vd_done_a.toast && List.length cmds_vda = 0);
  Alcotest.(check bool) "Item 9: 'x' on approved verification blocked locally (no modal)"
    true
    (Option.is_none m_vd_done_x.nav.overlay && List.length cmds_vdx = 0);
  (* 9b. Goal 'c' on Paused / Completed emits 0 POSTs *)
  let m_gd_paused, _ =
    Nav_jump.jump_to_goal ~zoomed:true m_work "g-paused"
  in
  let m_gp_c, cmds_gpc = step m_gd_paused (char_k "c") in
  Alcotest.(check bool) "Item 9: 'c' on Paused goal blocked locally (0 POSTs)" true
    (Option.is_some m_gp_c.toast && List.length cmds_gpc = 0);
  (* 9c. Goal 'x' on Paused opens Goal_drop modal and submits non-empty note *)
  let m_gp_x, cmds_gpx = step m_gd_paused (char_k "x") in
  Alcotest.(check bool) "Item 9: 'x' on Paused goal opens Goal_drop modal (0 immediate POSTs)"
    true
    (Option.equal Nav.equal_overlay m_gp_x.nav.overlay
       (Some (Nav.Inline_action (Nav.Goal_drop "g-paused")))
     && List.length cmds_gpx = 0);
  let m_gp_empty_err, cmds_gp_empty = step m_gp_x (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Item 9: Goal_drop refuses blank note" true
    (List.length cmds_gp_empty = 0
     && match m_gp_empty_err.inline_modal with
        | Some md -> Option.is_some md.error
        | None -> false);
  let m_gp_typed =
    String.fold_left
      (fun acc ch -> fst (step acc (char_k (String.make 1 ch))))
      m_gp_x "obsolete"
  in
  let m_gp_sub, cmds_gp_ok = step m_gp_typed (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Item 9: Goal_drop submit sends Drop with non-empty note" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_goal_transition
                   { request = { goal_id = "g-paused"; action = Wire_goals.Drop;
                                 note = Some "obsolete"; _ };
                     modal_submission_id = Some _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_gp_ok);
  Alcotest.(check bool) "Item 9 (Finding #10): Goal_drop marks submitting while in flight" true
    (match m_gp_sub.inline_modal with
     | Some md -> md.submitting && String.equal (Modal_form.modal_field_value ~key:"note" md) "obsolete"
     | None -> false);
  let id =
    match m_gp_sub.inline_modal with
    | Some modal -> modal.submission_id
    | None -> Alcotest.fail "missing drop form"
  in
  let answer ?(submission = id) result =
    Update.step ~now:t0 m_gp_sub (Msg.Http_reply {
      epoch = m_gp_sub.epoch;
      reply = Msg.Reply_goal_transition {
        goal_id = "g-paused"; modal_submission_id = Some submission; result } })
  in
  let m_gp_err, refused_commands =
    answer (Error (Msg.Http_error { status = 400; body = {|{"error":"conflict"}|}; api_error = None }))
  in
  Alcotest.(check bool) "a refusal reads the changed goal without resubmitting" true
    (has_cmd (function Cmd.Http_get { req = Cmd.Get_planning; _ } -> true | _ -> false) refused_commands
     && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) refused_commands));
  Alcotest.(check bool)
    "Item 9 (Finding #10): Goal_drop Error preserves typed note and surfaces error"
    true
    (match m_gp_err.inline_modal with
     | Some md ->
         (not md.submitting)
         && Option.is_some md.error
         && String.equal (Modal_form.modal_field_value ~key:"note" md) "obsolete"
     | None -> false);
  let dropped = Ok { Wire_goal_transition.change = Phase_changed Dropped; delivery = Delivered } in
  let late, _ = answer ~submission:(id + 1) dropped in
  Alcotest.(check bool) "a different click cannot close this drop form" true
    (match late.inline_modal with Some modal -> modal.submitting | None -> false);
  List.iter (fun result ->
      let unresolved, cmds = answer result in
      Alcotest.(check bool) "lost reply and previously dropped keep the new reason for the operator" true
        (match unresolved.inline_modal, unresolved.toast with
         | Some modal, Some toast ->
             not modal.submitting && Option.is_some modal.error && toast.level = Model.Toast_warning
             && String.equal (Modal_form.modal_field_value ~key:"note" modal) "obsolete"
             && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) cmds)
         | _ -> false))
    [ Error (Msg.Decode_error "missing receipt");
      Ok { Wire_goal_transition.change = Already_in_phase Dropped; delivery = Delivered } ];
  let deferred, _ = answer (Ok { Wire_goal_transition.change = Phase_changed Dropped; delivery = Deferred }) in
  Alcotest.(check bool) "a committed change closes the form but warns when delivery is deferred" true
    (Option.is_none deferred.inline_modal
     && match deferred.toast with Some toast -> toast.level = Model.Toast_warning | None -> false);
  let m_gp_closed, _ = answer dropped in
  Alcotest.(check bool) "Item 9 (Finding #10): Goal_drop Ok closes modal cleanly" true
    (Option.is_none m_gp_closed.inline_modal && Option.is_none m_gp_closed.nav.overlay);
  (* 9d. HTTP 400 JSON error extraction (plain + nested tool_result JSON + UTF-8 Korean) *)
  let sum_plain =
    Say.resolve Say.Lang_en
      (Msg.http_error_summary
         (Msg.Http_error
            {
              status = 400;
              body = {|{"ok":false,"error":"task is not awaiting verification"}|};
              api_error = None;
            }))
  in
  Alcotest.(check string) "Item 9: extracts {\"error\":\"...\"} from HTTP 400"
    "HTTP 400: task is not awaiting verification" sum_plain;
  let sum_nested =
    Say.resolve Say.Lang_en
      (Msg.http_error_summary
         (Msg.Http_error
            {
              status = 400;
              body =
                {|{"ok":false,"message":"{\"error_code\":\"validation_error\",\"message\":\"drop needs a note\"}"}|};
              api_error = None;
            }))
  in
  Alcotest.(check string) "Item 9: unwraps nested tool_result JSON error message"
    "HTTP 400: drop needs a note" sum_nested;
  let long_ko_err =
    String.concat " "
      (List.init 15 (fun _ -> "검증요청상태오류확인필요"))
  in
  let sum_ko =
    Say.resolve Say.Lang_ko
      (Msg.http_error_summary
         (Msg.Http_error
            {
              status = 400;
              body = Printf.sprintf {|{"ok":false,"error":"%s"}|} long_ko_err;
              api_error = None;
            }))
  in
  Alcotest.(check bool)
    "Item 9 (Finding #11): long Korean error truncates cleanly with valid UTF-8"
    true
    (String.is_valid_utf_8 sum_ko
     && Masc_tui_term.Grapheme.display_width sum_ko <= 160
     && Text_util.contains_ci ~needle:"검증요청상태오류" sum_ko);
  (* 9e. Finding #6: Review_failed + AwaitingVerification allows human recovery *)
  let tk_fail =
    mk_task "tk-fail" "g-exec"
      (Wire_tasks.AwaitingVerification
         {
           assignee = "alpha";
           started_at = "2026-01-01T00:00:00Z";
           submitted_at = "2026-01-01T01:00:00Z";
           verification_id = "ver-fail";
         })
      "Needs human recovery"
  in
  let v_fail =
    mk_verif "ver-fail" "tk-fail"
      (Some
         {
           Wire_verification.state = Wire_verification.Review_failed;
           actor = "verifier";
           detail = "harness crashed";
         })
  in
  let m_vfail =
    let work =
      m_work.work
      |> Work_store.toggle_verification_view
      |> Work_store.apply_planning ~observed_at:t0
           (Tui_planning_fixture.snapshot ~goals:[ g_exec ] ~tasks:[ tk_fail ])
      |> Work_store.apply_verifications ~coverage:awaiting_coverage ~observed_at:t0 [ v_fail ]
    in
    let m0 = { m_work with work } in
    fst (Nav_open.open_inspector m0 (Nav.Verification_inspector "ver-fail"))
  in
  Alcotest.(check bool)
    "Item 9 (Finding #6): Review_failed + AwaitingVerification passes precondition"
    true
    (Result.is_ok (Work_decisions.check_verification_verdict_precondition m_vfail v_fail));
  let _, cmds_vfail_a = step m_vfail (char_k "a") in
  Alcotest.(check bool)
    "Item 9 (Finding #6): 'a' approves Review_failed task still in AwaitingVerification"
    true
    (has_cmd
       (function
         | Cmd.Http_post
             { req = Cmd.Post_verification_verdict { verification_id = "ver-fail"; _ }; _ } ->
             true
         | _ -> false)
       cmds_vfail_a);
  let recovered_work =
    Work_store.apply_verifications ~observed_at:t0
      ~coverage:{ Wire_verification.backlog_issue = Some (Wire_verification.Backlog_recovered "last durable backlog");
                  awaiting_unresolved_total = Some 3; unreadable_total = Some 1;
                  truncated = false }
      [ v_fail ] m_vfail.work
  in
  let recovered = { m_vfail with work = recovered_work } in
  let _, approve_recovered = Work_decisions.approve_verification_request ~now:t0 recovered v_fail in
  Alcotest.(check bool) "recovered rows remain available to read" true
    (Work_store.verifications_list recovered.work = [v_fail]);
  Alcotest.(check int) "recovered rows do not send an approval" 0 (List.length approve_recovered);
  let history_work =
    Work_store.toggle_verification_view m_vfail.work
    |> Work_store.apply_verifications ~observed_at:t0 [v_fail]
  in
  let _, approve_history =
    Work_decisions.approve_verification_request ~now:t0 { m_vfail with work = history_work } v_fail
  in
  Alcotest.(check int) "history rows do not authorize a verdict" 0 (List.length approve_history);
  let opened, _ = Work_decisions.reject_verification_request ~now:t0 m_vfail v_fail in
  let typed =
    match opened.inline_modal with
    | Some modal -> Modal_form.modal_update_active_field (fun _ -> "Missing fixture") modal
    | None -> Alcotest.fail "expected rejection form with current data"
  in
  let ready = { opened with inline_modal = Some typed } in
  let _, reject_current = Update_nav_submit.submit_inline_modal ~now:t0 ready in
  Alcotest.(check int) "a current rejection still sends the POST" 1 (List.length reject_current);
  let waiting = { ready with work = Work_store.invalidate_verifications ready.work } in
  let _, reject_stale = Update_nav_submit.submit_inline_modal ~now:t0 waiting in
  Alcotest.(check int) "an open rejection form rechecks shelf life" 0 (List.length reject_stale);
  (* 9f. Finding #8: Goal_dive [h] prioritizes selected task's hash over first task *)
  let hash_tk1 =
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  in
  let hash_tk2 =
    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  in
  let mk_hv ?review_request_id tid h : Wire_verification.harness_verdict_row =
    {
      timestamp = 1000.0;
      task_id = tid;
      task_title = "Title " ^ tid;
      agent_name = "alpha";
      decision = Wire_verification.Harness_reject;
      reason = "";
      evaluator_runtime = "claude";
      notes_hash = h;
      review_request_id;
    }
  in
  let hh_two : Wire_verification.harness_health =
    {
      generated_at = 1000.0;
      scope_note = "test";
      last_signal_at = None;
      calibration =
        {
          total_verdicts = 2;
          approve_count = 0;
          reject_count = 2;
          labeled_count = 0;
          false_positive_count = 0;
          false_negative_count = 0;
          agreement_rate = Some 1.0;
          distinct_runtime_count = 1;
          verdicts_with_generator_runtime = 2;
          distinct_runtime_rate = Some 1.0;
          unreadable_record_count = 0;
        };
      recent_verdicts =
        [ mk_hv ~review_request_id:v1.request_id tk1.id hash_tk1
        ; mk_hv ~review_request_id:v2.request_id tk2.id hash_tk2 ];
      unreadable_verdicts_count = 0;
    }
  in
  let m_gd_two =
    let m0 =
      {
        m_work with
        work = Work_store.apply_harness_health ~observed_at:t0 hh_two m_work.work;
      }
    in
    let m1, _ = Nav_jump.jump_to_goal ~zoomed:true m0 "g-exec" in
    fst (step m1 (mk_key Keymap.Input.Down))
  in
  let m_gd_two_h, _ = step m_gd_two (char_k "h") in
  Alcotest.(check string)
    "Item 8 (Finding #8): Zoomed Goal [h] on selected tk-2 seeds tk-2's hash (not tk-1)"
    hash_tk2
    (match m_gd_two_h.nav.overlay with
     | Some (Nav.Inline_action (Nav.Harness_overrule hash)) -> hash
     | _ -> "");
  Alcotest.(check (option string))
    "P3: open_harness_overrule_for_context focuses 'reason' field dynamically"
    (Some "reason")
    (match m_gd_two_h.inline_modal with
     | Some md ->
         Option.map
           (fun (f : Model.modal_form_field) -> f.key)
           (List.nth_opt md.fields md.active_field)
     | None -> None);
  let correct model health =
    let work = Work_store.apply_harness_health ~observed_at:t0 health model.Model.work in
    let updated, _ = step { model with work } (char_k "h") in
    updated.nav.overlay
  in
  let first = mk_hv ~review_request_id:v1.request_id tk1.id hash_tk1 in
  let second = mk_hv ~review_request_id:v2.request_id tk2.id hash_tk2 in
  let previous = mk_hv ~review_request_id:"earlier" tk1.id hash64 in
  Alcotest.(check bool) "no other task is substituted when the selected task has no judgment"
    true (Option.is_none (correct m_gd_two hh_linked));
  Alcotest.(check bool) "an earlier review cannot stand for the pending submission"
    true (Option.is_none (correct m_gd { hh_two with recent_verdicts = [ previous; second ] }));
  Alcotest.(check bool) "the active submission wins even if an older one appears first"
    true (Option.equal Nav.equal_overlay
      (Some (Nav.Inline_action (Nav.Harness_overrule hash_tk1)))
      (correct m_gd { hh_two with recent_verdicts = [ previous; first ] }));
  Alcotest.(check bool) "a finished task with different submissions requires choosing the verdict"
    true (Option.is_none (correct m_gd_two
      { hh_two with recent_verdicts = [ second; mk_hv tk2.id hash64 ] }));
  Alcotest.(check bool) "a repeat judgment for the same submission has one label target"
    true (Option.equal Nav.equal_overlay
      (Some (Nav.Inline_action (Nav.Harness_overrule hash_tk2)))
      (correct m_gd_two { hh_two with recent_verdicts = [ second; second ] }));
  Alcotest.(check bool) "one visible submission in a truncated history may not be unique"
    true (Option.is_none (correct m_gd_two { hh_two with recent_verdicts = [ second ] }));
  Alcotest.(check bool) "an unreadable judgment prevents guessing a task's sole submission"
    true (Option.is_none (correct m_gd_two { hh_two with unreadable_verdicts_count = 1 }));
  let stale =
    { m_gd_two.work with harness_health = Observed.invalidate m_gd_two.work.harness_health }
  in
  let stale_h, _ = step { m_gd_two with work = stale } (char_k "h") in
  Alcotest.(check bool) "a stale list cannot pick a submission on behalf of the operator"
    true (Option.is_none stale_h.nav.overlay);
  (* 9g. Finding #7: Zoomed Goal Raw JSON scrolls json_scroll_offset on wide & <88 cols *)
  let m_gd_json =
    let m1, _ = Nav_jump.jump_to_goal ~zoomed:true m_work "g-exec" in
    {
      m1 with
      viewport = { Model.cols = 140; rows = 16 };
      infra = { m1.infra with show_raw_json = true };
    }
  in
  Alcotest.(check int) "Item 7 (Finding #7): Zoomed Goal wide + Raw JSON has 3 panes" 3
    (Pane_layout.focusable_pane_count m_gd_json);
  let m_gd_j2 = { m_gd_json with nav = { m_gd_json.nav with pane_index = 2 } } in
  let m_gd_j2_dn, _ = step m_gd_j2 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool)
    "Item 7 (Finding #7): Zoomed Goal pane 2 Down scrolls json_scroll_offset without moving task cursor"
    true
    (m_gd_j2_dn.nav.json_scroll_offset > 0
     && m_gd_j2_dn.work.goal_dive_task_index = 0);
  let m_gd_narrow_json =
    {
      m_gd_json with
      viewport = { Model.cols = 80; rows = 13 };
      breakpoint = Model.Compact;
      nav = { m_gd_json.nav with pane_index = 0 };
    }
  in
  let m_gd_nj_dn, _ = step m_gd_narrow_json (mk_key Keymap.Input.Down) in
  Alcotest.(check bool)
    "Item 7 (Finding #7): Zoomed Goal <88 cols Raw JSON scrolls JSON and leaves task cursor at 0"
    true
    (Pane_layout.focusable_pane_count m_gd_narrow_json = 1
     && m_gd_nj_dn.nav.json_scroll_offset > 0
     && m_gd_nj_dn.work.goal_dive_task_index = 0);

  (* === 10. Zoomed Task independent Description & Verification scroll + Enter === *)
  let m_td1, _ = Nav_jump.jump_to_task ~zoomed:true m_work "tk-1" in
  Alcotest.(check int) "Item 10: Zoomed Task with linked verification has 2 panes" 2
    (Pane_layout.focusable_pane_count m_td1);
  let desc_max = Work_scroll_limits.task_dive_description_max_scroll m_td1 tk1 in
  Alcotest.(check bool) "Item 10: long Description yields positive desc_max" true
    (desc_max > 0);
  let m_td1_dn, _ = step m_td1 (mk_key Keymap.Input.Page_down) in
  Alcotest.(check bool) "Item 10: PgDn on pane 0 scrolls task_dive_desc_scroll independently"
    true
    (m_td1_dn.work.task_dive_desc_scroll > 0
     && m_td1_dn.work.task_dive_verif_scroll = 0);
  let m_td1_p1, _ = step m_td1_dn (mk_key Keymap.Input.Tab) in
  Alcotest.(check int) "Item 10: Tab focuses Zoomed Task pane 1 (Verification)" 1
    m_td1_p1.nav.pane_index;
  let m_td1_enter, _ = step m_td1_p1 (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Item 10: Enter on Zoomed Task pane 1 opens Verification_inspector"
    true
    (match Model.active_inspector m_td1_enter with
     | Some (Nav.Verification_inspector "ver-1") -> true
     | _ -> false);

  (* === 11. Knowledge > Board pane 1 unified comment PgDn scroll & thread fetch === *)
  let mk_post id title body =
    {
      Wire_board.id;
      node_id = "node-" ^ id;
      title;
      body;
      author = "alpha";
      hearth = Some "general";
      visibility = None;
      post_kind = Some Wire_board.Human_post;
      score = 5;
      comment_count = 20;
      author_karma = Observed.unreported;
      created_at_unix = 1000.0;
      updated_at_unix = None;
      pinned = false;
      typed_media = [];
      attachments = [];
      line = None;
      extras = None;
    }
  in
  let post1 = mk_post "post-1" "Short Post" "Short two-line body.\nLine 2." in
  let post2 = mk_post "post-2" "Second Post" "Another post body." in
  let many_comments =
    List.init 20 (fun i ->
        {
          Wire_board.id = Printf.sprintf "c-%d" i;
          parent_id = None;
          author_karma = Observed.unreported;
          audience_label = None;
          author = "beta";
          body = Printf.sprintf "Comment #%d discussing details." i;
          score = 1;
          created_at_unix = 1100.0 +. Float.of_int i;
          attachments = [];
        })
  in
  let m_board =
    let k0 =
      Knowledge_state.empty |> Knowledge_store.set_tab Nav.Knowledge_board
    in
    let knowledge =
      {
        k0 with
        board =
          Observed.known ~observed_at:t0
            {
              Wire_board.posts = [ post1; post2 ];
              has_more = false;
              unreadable_sources = [];
            };
        active_thread = Observed.known ~observed_at:t0 (post1, many_comments);
      }
    in
    {
      base_with_ws with
      nav = { base_with_ws.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge;
    }
  in
  let m_board_p1, _ = step m_board (mk_key Keymap.Input.Right) in
  Alcotest.(check int) "Item 11: Right focuses Knowledge > Board detail pane 1" 1
    m_board_p1.nav.pane_index;
  let m_board_pgdn, _ = step m_board_p1 (mk_key Keymap.Input.Page_down) in
  Alcotest.(check bool)
    "Item 11: PgDn on Knowledge > Board pane 1 scrolls comments even with short post body"
    true
    (m_board_pgdn.knowledge.detail_scroll_offset > 0);
  let _, cmds_sel_next = step m_board (mk_key Keymap.Input.Down) in
  Alcotest.(check bool)
    "Item 11: Moving Knowledge > Board pane 0 selection fetches Get_board_thread for post-2"
    true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_board_thread { post_id = "post-2"; _ }; _ } -> true
         | _ -> false)
       cmds_sel_next);

  (* === Verifier Findings #1, #2, #4, #5, #9 extra regression coverage === *)
  (* Finding #1: Composer focused PgUp/PgDn never leaks into non-chat views *)
  let m_comp_nonchat =
    let m0 =
      {
        m_board with
        drafts =
          m_board.drafts
          |> Drafts.set_active_keeper "alpha"
          |> Drafts.set_focus true
          |> Drafts.insert_text "keep me";
      }
    in
    m0
  in
  let m_comp_nc_dn, cmds_nc_dn = step m_comp_nonchat (mk_key Keymap.Input.Page_down) in
  Alcotest.(check bool)
    "Finding #1: Composer PgDn on Knowledge > Board never moves selection or fires fetches"
    true
    (m_comp_nc_dn.knowledge.selected_index = 0
     && List.length cmds_nc_dn = 0
     && Drafts.is_focused m_comp_nc_dn.drafts
     && String.equal (Drafts.current_draft m_comp_nc_dn.drafts).text "keep me");
  let m_comp_compact_k =
    {
      m_split_chat with
      viewport = { Model.cols = 90; rows = 28 };
      breakpoint = Model.Compact;
      nav = { m_split_chat.nav with workspace = Nav.Keepers; inspector = None; zoomed = false };
      fleet = { m_split_chat.fleet with keeper_dive_tab = Nav.Keeper_chat; chat_scroll_offset = 0 };
      drafts = m_split_chat.drafts |> Drafts.set_focus true;
    }
  in
  let m_comp_ck_up, cmds_ck_up = step m_comp_compact_k (mk_key Keymap.Input.Page_up) in
  Alcotest.(check bool)
    "Finding #1: Compact unzoomed Keepers > Chat (1 pane) PgUp never scrolls hidden chat"
    true
    (m_comp_ck_up.fleet.chat_scroll_offset = 0 && List.length cmds_ck_up = 0);

  (* Finding #2: Reply_board_feed auto-fetches selected post; non-retryable 404 prevents refetch *)
  let m_board_cold =
    {
      base_with_ws with
      nav = { base_with_ws.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge = Knowledge_state.empty |> Knowledge_store.set_tab Nav.Knowledge_board;
    }
  in
  let m_board_loaded, cmds_cold =
    Update.step ~now:t0 m_board_cold
      (Msg.Http_reply
         {
           epoch = m_board_cold.epoch;
           reply =
             Msg.Reply_board_feed
               {
                 filter = Knowledge_board_store.board_filter m_board_cold.knowledge;
                 result =
                   Ok
                    {
                      Wire_board.posts = [ post1; post2 ];
                      has_more = false;
                      unreadable_sources = [];
                    };
               };
         })
  in
  Alcotest.(check bool)
    "Finding #2: Reply_board_feed (Ok _) emits Get_board_thread for initial post-1"
    true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_board_thread { post_id = "post-1"; _ }; _ } -> true
         | _ -> false)
       cmds_cold);
  let m_board_404, _ =
    Update.step ~now:t0 m_board_loaded
      (Msg.Http_reply
         {
           epoch = m_board_loaded.epoch;
           reply =
             Msg.Reply_board_thread
               {
                 post_id = "post-1";
                 result =
                   Error
                     (Msg.Http_error
                        { status = 404; body = {|{"error":"not found"}|}; api_error = None });
               };
         })
  in
  let fetches_after_404 = View_fetches.fetches_for_current_view m_board_404 in
  let _, cmds_boundary_up = step m_board_404 (mk_key Keymap.Input.Up) in
  let is_thread_get = function
    | Cmd.Http_get { req = Cmd.Get_board_thread { post_id = "post-1"; _ }; _ } -> true
    | _ -> false
  in
  Alcotest.(check bool)
    "Finding #2: non-retryable 404 sets active_thread_target and blocks refetch loops"
    true
    (Knowledge_state.targets_post ~post_id:"post-1" m_board_404.knowledge
     && (not (has_cmd is_thread_get fetches_after_404))
     && not (has_cmd is_thread_get cmds_boundary_up));

  (* Finding #4: Esc consumes quit arm & clears arm toast without popping active dive *)
  let m_dive_arm0, _ =
    Nav_open.open_inspector m_work (Nav.Verification_inspector "ver-1")
  in
  let m_dive_arm1, _ = step_at ~now:t0 m_dive_arm0 (char_k ~ctrl:true "q") in
  let m_dive_esc, _ = step_at ~now:t0 m_dive_arm1 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool)
    "Finding #4: Esc disarms Ctrl+Q and clears arm toast without closing Verification_inspector"
    true
    (Option.is_none m_dive_esc.quit_armed_at
     && Option.is_none m_dive_esc.toast
     && match Model.active_inspector m_dive_esc with
        | Some (Nav.Verification_inspector "ver-1") -> true
        | _ -> false);

  (* Finding #5: advance_past_in_flight ~query honors Work_inbox filter & Ask skip advances *)
  let m_skip_next, _ = step m_p1 (char_k ~shift:true "N") in
  Alcotest.(check bool)
    "Finding #5: Ask skip (N) advances triage_index past in-flight Ask so strip stays live"
    true
    (Option.is_some (Fast_approval_strip.fast_approval_strip_item m_skip_next));

  (* Finding #9: Zoomed Task pane 1 PgDn + description=None single-pane Verification *)
  let many_reqs = List.init 30 (fun i -> Printf.sprintf "required-artifact-%02d" i) in
  let v1_big = { v1 with required_artifacts = Ok many_reqs } in
  let tk_nodesc : Wire_tasks.task =
    {
      tk1 with
      id = "tk-nodesc";
      description = None;
      status =
        Wire_tasks.AwaitingVerification
          {
            assignee = "alpha";
            started_at = "2026-01-01T00:00:00Z";
            submitted_at = "2026-01-01T01:00:00Z";
            verification_id = "ver-nodesc";
          };
    }
  in
  let v_nodesc = { v1_big with request_id = "ver-nodesc"; task_id = "tk-nodesc" } in
  let m_td_big =
    let work =
      m_work.work
      |> Work_store.apply_planning ~observed_at:t0
           (Tui_planning_fixture.snapshot ~goals:[ g_exec ] ~tasks:[ tk1; tk_nodesc ])
      |> Work_store.apply_verifications ~observed_at:t0 [ v1_big; v_nodesc ]
    in
    { m_work with work }
  in
  let m_td_v2, _ = Nav_jump.jump_to_task ~zoomed:true m_td_big "tk-1" in
  let m_td_v2_p1, _ = step m_td_v2 (mk_key Keymap.Input.Tab) in
  let m_td_v2_pgdn, _ = step m_td_v2_p1 (mk_key Keymap.Input.Page_down) in
  Alcotest.(check bool)
    "Finding #9: Zoomed Task pane 1 PgDn increments task_dive_verif_scroll"
    true
    (m_td_v2_pgdn.work.task_dive_verif_scroll > 0);
  let m_td_nd, _ = Nav_jump.jump_to_task ~zoomed:true m_td_big "tk-nodesc" in
  let m_td_nd_dn, _ = step m_td_nd (mk_key Keymap.Input.Page_down) in
  let m_td_nd_enter, _ = step m_td_nd (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "Finding #9: Zoomed Task description=None + v_opt=Some has 1 pane, scrolls verif & Enter dives"
    true
    (Pane_layout.focusable_pane_count m_td_nd = 1
     && m_td_nd_dn.work.task_dive_verif_scroll > 0
     && match Model.active_inspector m_td_nd_enter with
        | Some (Nav.Verification_inspector "ver-nodesc") -> true
        | _ -> false);

  (* Round-2 Verifier Fixes (#496 / #497 / #498):
     1. Space Raw JSON clamp at 80x24 from pane_index = 1 in zoomed Goal & 2-pane zoomed Task
     2. Filtered Work > Inbox Gate_reject advance_past_in_flight
     3. Expired quit_armed_at (>2.5s) does NOT swallow Esc *)
  let m_gd_80 =
    let m1, _ = Nav_jump.jump_to_goal ~zoomed:true m_work "g-exec" in
    {
      m1 with
      viewport = { Model.cols = 80; rows = 24 };
      breakpoint = Model.Compact;
      nav = { m1.nav with sidebar_open = Some false };
    }
  in
  let m_gd_80_p1, _ = step m_gd_80 (mk_key Keymap.Input.Tab) in
  let m_gd_80_sp, _ = step m_gd_80_p1 (char_k " ") in
  let m_gd_80_dn, _ = step m_gd_80_sp (mk_key Keymap.Input.Down) in
  let m_gd_80_ent, _ = step m_gd_80_sp (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "Round-2 #497 P1: Zoomed Goal 80x24 Tab -> Space clamps pane_index=0, leaves hidden verif untouched & Enter stays on Goal"
    true
    (m_gd_80_p1.nav.pane_index = 1
     && m_gd_80_sp.infra.show_raw_json
     && m_gd_80_sp.nav.pane_index = 0
     && m_gd_80_dn.work.goal_dive_verif_index = 0
     && Option.is_none (Model.active_inspector m_gd_80_ent)
     && m_gd_80_ent.nav.zoomed);
  let m_td_80 =
    let m1, _ = Nav_jump.jump_to_task ~zoomed:true m_td_big "tk-1" in
    {
      m1 with
      viewport = { Model.cols = 80; rows = 24 };
      breakpoint = Model.Compact;
      nav = { m1.nav with sidebar_open = Some false };
    }
  in
  let m_td_80_p1, _ = step m_td_80 (mk_key Keymap.Input.Tab) in
  let m_td_80_sp, _ = step m_td_80_p1 (char_k " ") in
  let m_td_80_dn, _ = step m_td_80_sp (mk_key Keymap.Input.Down) in
  let m_td_80_ent, _ = step m_td_80_sp (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "Round-2 #497 P1: 2-pane zoomed Task 80x24 Tab -> Space clamps pane_index=0 & Enter does not dive hidden Verification"
    true
    (m_td_80_p1.nav.pane_index = 1
     && m_td_80_sp.infra.show_raw_json
     && m_td_80_sp.nav.pane_index = 0
     && m_td_80_dn.work.task_dive_verif_scroll = 0
     && Option.is_none (Model.active_inspector m_td_80_ent)
     && m_td_80_ent.nav.zoomed);

  (* Round-2 #496 P2: Filtered Work > Inbox Gate_reject submit advances within filtered list *)
  let g_beta1 : Wire_gate.gate_pending =
    {
      id = "gate-b1";
      keeper = "beta";
      tool_name = "shell";
      input_json = "beta cmd 1";
      decision_route = Some Dashboard_gate;
      waiting_s = Some 10.0;
      phase = "pending";
    }
  in
  let g_beta2 : Wire_gate.gate_pending =
    { g_beta1 with id = "gate-b2"; input_json = "beta cmd 2" }
  in
  let m_inbox_filt =
    let attn =
      Attention.rebuild ~asks:[] ~tool_approvals:[ ta0 ]
        ~gate_pending:[ g_beta1; g_beta2 ] ~goals:[] Attention.empty
    in
    {
      base_with_ws with
      nav = { base_with_ws.nav with workspace = Nav.Work; pane_index = 0 };
      work =
        base_with_ws.work
        |> Work_store.set_tab Nav.Work_inbox
        |> Work_store.set_filter "beta";
      attention = attn;
    }
  in
  let m_gr_modal, _ = step m_inbox_filt (char_k ~shift:true "N") in
  let m_gr_typed = fst (step m_gr_modal (char_k "r")) in
  let m_gr_sub, _ = step m_gr_typed (mk_key Keymap.Input.Enter) in
  Alcotest.(check (option string))
    "Round-2 #496 P2: Filtered Work > Inbox Gate_reject advances triage to gate:gate-b2"
    (Some "gate:gate-b2")
    (Option.map
       (fun (e : Attention.entry) -> e.id)
       (Fast_approval_strip.fast_approval_strip_item m_gr_sub));

  (* Round-2 #496 hardening: expired quit_armed_at (>2.5s) clears arm AND lets Esc pop dive *)
  let t_expired = Clock.Mono.of_ns 15_000_000_000L in
  let m_dive_exp_esc, _ = step_at ~now:t_expired m_dive_arm1 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool)
    "Round-2 #496: expired quit_armed_at (>2.5s) does NOT swallow Esc (closes Verification_inspector)"
    true
    (Option.is_none m_dive_exp_esc.quit_armed_at
     && Option.is_none (Model.active_inspector m_dive_exp_esc));

  (* === Round-3 GitHub CR Fixes (P2 #1, P2 #2, P2 #3) === *)
  (* CR P2 #1: Board post B with stale active_thread A never shows/scrolls A or votes on A's comment *)
  let long_post_a =
    mk_post "post-a" "Post A"
      (String.concat "\n"
         (List.init 60 (fun i -> Printf.sprintf "Post A body line %d" i)))
  in
  let short_post_b = mk_post "post-b" "Post B" "Post B short body" in
  let m_thread_a =
    let k0 = Knowledge_state.empty |> Knowledge_store.set_tab Nav.Knowledge_board in
    let knowledge =
      {
        k0 with
        board =
          Observed.known ~observed_at:t0
            {
              Wire_board.posts = [ long_post_a; short_post_b ];
              has_more = false;
              unreadable_sources = [];
            };
        active_thread = Observed.known ~observed_at:t0 (long_post_a, many_comments);
        active_thread_target = Some (Knowledge_state.Listed_post "post-a");
        thread_selected_comment = Some "c-0";
      }
    in
    {
      base_with_ws with
      nav = { base_with_ws.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge;
    }
  in
  let expanded_comment =
    String.concat "\n\n" (List.init 50 (fun i -> Printf.sprintf "Paragraph %d" i))
  in
  let comments =
    List.map
      (fun (comment : Wire_board.board_comment) ->
        { comment with body = expanded_comment })
      many_comments
  in
  let reader =
    {
      m_thread_a with
      knowledge =
        Knowledge_board_store.apply_thread ~observed_at:t0 (long_post_a, comments)
          m_thread_a.knowledge;
    }
  in
  let post, _ =
    Nav_jump.jump_to_knowledge_thread ~zoomed:true reader "post-a"
  in
  let post, _ = step post (mk_key Keymap.Input.Page_down) in
  let comment, switch_cmds = step post (char_k "v") in
  let comment, _ = step comment (mk_key Keymap.Input.Page_down) in
  Alcotest.(check bool) "thread reader scrolls its full comment without sending"
    true
    (List.is_empty switch_cmds
     && comment.knowledge.thread_comment_scroll > 0
     && Int.equal post.knowledge.detail_scroll_offset
          comment.knowledge.detail_scroll_offset);
  let post_again, _ = step comment (char_k "v") in
  let comment_again, _ = step post_again (char_k "v") in
  Alcotest.(check int) "[v] restores the selected comment scroll"
    comment.knowledge.thread_comment_scroll
    comment_again.knowledge.thread_comment_scroll;
  let next_comment, _ = step comment_again (char_k ">") in
  let reply, _ = step next_comment (char_k "c") in
  Alcotest.(check bool) "reply targets the visible comment and starts it at the top"
    true
    (Int.equal next_comment.knowledge.thread_comment_scroll 0
     && Option.equal Nav.equal_overlay reply.nav.overlay
          (Some (Nav.Inline_action
             (Nav.Board_comment { post_id = "post-a"; parent_id = Some "c-1" }))));
  let reading, _ = step next_comment (mk_key Keymap.Input.Page_down) in
  let apply_thread_reply m result =
    Update.step ~now:t0 m
      (Msg.Http_reply
         { epoch = m.Model.epoch;
           reply = Msg.Reply_board_thread { post_id = "post-a"; result } })
    |> fst
  in
  let failed =
    apply_thread_reply reading
      (Error (Msg.Http_error { status = 503; body = "temporary"; api_error = None }))
  in
  let failed, _ = step failed (mk_key Keymap.Input.Page_down) in
  let added : Wire_board.board_comment =
    { (List.hd comments) with id = "c-earlier"; created_at_unix = 1050.0 }
  in
  let recovered = apply_thread_reply failed (Ok (long_post_a, added :: comments)) in
  Alcotest.(check bool) "the same comment and position survive a retryable refresh failure"
    true
    (Option.equal String.equal recovered.knowledge.thread_selected_comment (Some "c-1")
     && Int.equal reading.knowledge.thread_comment_scroll
          recovered.knowledge.thread_comment_scroll);
  (* Jumping to post-b marks active_thread Loading for post-b & clears comment selection *)
  let m_jump_b, cmds_jump_b =
    Nav_jump.jump_to_knowledge_thread ~zoomed:true m_thread_a "post-b"
  in
  Alcotest.(check bool)
    "CR P2 #1: jump_to_knowledge_thread B marks active_thread Loading for B & clears comment selection"
    true
    (Observed.is_loading m_jump_b.knowledge.active_thread
     && Knowledge_state.targets_post ~post_id:"post-b" m_jump_b.knowledge
     && Option.is_none m_jump_b.knowledge.thread_selected_comment
     && has_cmd
          (function
            | Cmd.Http_get { req = Cmd.Get_board_thread { post_id = "post-b"; _ }; _ } -> true
            | _ -> false)
          cmds_jump_b);
  (* Even if active_thread still holds stale Post A + selected comment c-0 while viewing post-b:
     - selected_thread_comment ~post_id:"post-b" is None
     - PgDn yields detail_scroll_offset = 0 (never uses Post A's long body/comments)
     - Board_vote NEVER constructs Post_board_comment_vote { post_id = "post-b"; comment_id = "c-0" }
     - Board_comment NEVER sets parent_id = Some "c-0" from Post A *)
  let m_jump_b_stale =
    {
      m_jump_b with
      knowledge =
        {
          m_jump_b.knowledge with
          active_thread = Observed.known ~observed_at:t0 (long_post_a, many_comments);
          active_thread_target = Some (Knowledge_state.Listed_post "post-a");
          thread_selected_comment = Some "c-0";
        };
    }
  in
  Alcotest.(check bool)
    "CR P2 #1: selected_thread_comment ~post_id:B returns None when active_thread holds A"
    true
    (Option.is_none
       (Knowledge_board_store.selected_thread_comment ~post_id:"post-b"
          { m_jump_b_stale.knowledge with thread_view = Knowledge_state.Thread_comments }));
  let m_jump_b_pgdn, _ = step m_jump_b_stale (mk_key Keymap.Input.Page_down) in
  Alcotest.(check int)
    "CR P2 #1: zoomed Board post-b PgDn does not scroll stale Post A's body/comments"
    0 m_jump_b_pgdn.knowledge.detail_scroll_offset;
  let m_vote_arm, _ = step m_jump_b_stale (char_k "+") in
  let _, cmds_vote_confirm = step m_vote_arm (char_k "+") in
  Alcotest.(check bool)
    "CR P2 #1: Board_vote on post-b never votes on Post A's comment under post-b"
    true
    (not
       (has_cmd
          (function
            | Cmd.Http_post { req = Cmd.Post_board_comment_vote _; _ } -> true
            | _ -> false)
          cmds_vote_confirm)
     && has_cmd
          (function
            | Cmd.Http_post
                { req = Cmd.Post_board_vote { post_id = "post-b"; direction = `Up }; _ } ->
                true
            | _ -> false)
          cmds_vote_confirm);
  let m_comment_b, _ = step m_jump_b_stale (char_k "c") in
  Alcotest.(check bool)
    "CR P2 #1: Board_comment on post-b never attaches Post A's comment as parent_id"
    true
    (match m_comment_b.nav.overlay with
     | Some (Nav.Inline_action (Nav.Board_comment { post_id = "post-b"; parent_id = None })) ->
         true
     | _ -> false);
  (* mark_thread_loading preserves matching loaded Value and settled non-retryable 404 unless force=true *)
  let k_keep_loaded =
    Knowledge_board_store.mark_thread_loading ~post_id:"post-a"
      ~read:(Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0)
      m_thread_a.knowledge
  in
  let k_keep_404 =
    Knowledge_board_store.mark_thread_loading ~post_id:"post-1"
      ~read:(Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0)
      m_board_404.knowledge
  in
  let k_force_404 =
    Knowledge_board_store.mark_thread_loading ~force:true ~post_id:"post-1"
      ~read:(Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0)
      m_board_404.knowledge
  in
  Alcotest.(check bool)
    "CR P2 #1: mark_thread_loading keeps loaded same-post Value & settled 404 unless force=true"
    true
    (Observed.is_value k_keep_loaded.active_thread
     && (not (Observed.is_loading k_keep_404.active_thread))
     && Observed.is_loading k_force_404.active_thread);
  (* Switching Board selection from post-1 to post-2 marks active_thread Loading for post-2 *)
  let m_board_sel2, _ = step m_board (mk_key Keymap.Input.Down) in
  Alcotest.(check bool)
    "CR P2 #1: Board pane 0 Down to post-2 marks active_thread Loading for post-2"
    true
    (Observed.is_loading m_board_sel2.knowledge.active_thread
     && Knowledge_state.targets_post ~post_id:"post-2" m_board_sel2.knowledge);

  (* CR P2 #3: Attention ID-anchored selection across Work > Inbox filter clear & workspace switch *)
  let m_inbox_3 =
    let attn =
      Attention.rebuild ~asks:[] ~tool_approvals:[ ta0 ]
        ~gate_pending:[ g_beta1; g_beta2 ] ~goals:[] Attention.empty
    in
    {
      base_with_ws with
      nav = { base_with_ws.nav with workspace = Nav.Work; pane_index = 0 };
      work = base_with_ws.work |> Work_store.set_tab Nav.Work_inbox;
      attention = attn;
    }
  in
  (* Scenario A: filter "beta" -> Down selects gate-b2 -> clear filter "" -> gate-b2 stays selected & Y approves gate-b2 *)
  let m_f_beta, _ = Nav_filter.set_active_filter_query "beta" m_inbox_3 in
  let m_f_b2, _ = step m_f_beta (mk_key Keymap.Input.Down) in
  Alcotest.(check (option string))
    "CR P2 #3: Down on filtered Inbox selects gate:gate-b2"
    (Some "gate:gate-b2")
    (Option.map (fun (e : Attention.entry) -> e.id)
       (Attention.current_filtered_item ~query:m_f_b2.work.filter_query
          m_f_b2.attention));
  (* Opening an overlay (Help) over filtered Inbox never falls back to unfiltered Alpha (ta0) *)
  let m_f_b2_help, _ = Nav_open.open_overlay m_f_b2 Nav.Help in
  Alcotest.(check (option string))
    "CR P2 #3: overlay over filtered Inbox keeps strip on gate:gate-b2 (never Alpha)"
    (Some "gate:gate-b2")
    (Option.map (fun (e : Attention.entry) -> e.id)
       (Fast_approval_strip.fast_approval_strip_item m_f_b2_help));
  let m_f_cleared, _ = Nav_filter.set_active_filter_query "" m_f_b2 in
  Alcotest.(check (option int))
    "CR P2 #3: clearing filter syncs selected_index_in_filtered to 2 (gate:gate-b2)"
    (Some 2)
    (Attention.selected_index_in_filtered ~query:"" m_f_cleared.attention);
  Alcotest.(check (option string))
    "CR P2 #3: clearing filter keeps gate:gate-b2 selected (not Alpha or Beta1)"
    (Some "gate:gate-b2")
    (Option.map (fun (e : Attention.entry) -> e.id)
       (Attention.current_filtered_item ~query:"" m_f_cleared.attention));
  let _, cmds_approve_b2 = step m_f_cleared (char_k ~shift:true "Y") in
  Alcotest.(check bool)
    "CR P2 #3: Y after filter clear approves gate-b2 (never Alpha ta-0 or gate-b1)"
    true
    (has_cmd
       (function
         | Cmd.Http_post
             { req = Cmd.Post_gate_resolution { id = "gate-b2"; approved = true; _ }; _ } ->
             true
         | _ -> false)
       cmds_approve_b2
     && not
          (has_cmd
             (function
               | Cmd.Http_post { req = Cmd.Post_tool_approval _; _ } -> true
               | _ -> false)
             cmds_approve_b2));
  let check_disarmed reason (m : Model.t) =
    Alcotest.(check (option int)) (reason ^ ": no highlighted row") None
      (Attention.selected_index_in_filtered ~query:m.work.filter_query
         m.attention);
    Alcotest.(check bool) (reason ^ ": inspector and action strip are closed")
      true
      (m.nav.pane_index = 0 && Pane_layout.focusable_pane_count m = 1
       && Option.is_none (Fast_approval_strip.fast_approval_strip_item m));
    let _, cmds = step m (char_k ~shift:true "Y") in
    Alcotest.(check bool) (reason ^ ": Y sends no approval") false
      (has_cmd
         (function
           | Cmd.Http_post
               { req = (Cmd.Post_tool_approval _ | Cmd.Post_gate_resolution _); _ } ->
               true
           | _ -> false)
         cmds)
  in
  let m_f_detail =
    { m_f_cleared with nav = { m_f_cleared.nav with pane_index = 1 } }
  in
  let m_f_edit, _ = step m_f_detail (char_k "/") in
  let m_f_typed, _ = Update.step ~now:t0 m_f_edit (Msg.Paste_text "alpha") in
  let m_f_hidden, _ = step m_f_typed (mk_key Keymap.Input.Enter) in
  Alcotest.(check string) "filter edit exposes the Alpha row" "alpha"
    m_f_hidden.work.filter_query;
  check_disarmed "filter hides the selected Beta row" m_f_hidden;
  let m_f_restored, _ = Nav_filter.set_active_filter_query "" m_f_hidden in
  Alcotest.(check (option string)) "clearing the filter restores Beta2"
    (Some "gate:gate-b2")
    (Option.map (fun (e : Attention.entry) -> e.id)
       (Fast_approval_strip.fast_approval_strip_item m_f_restored));
  let gate_snapshot pending : Wire_gate.gate_snapshot =
    { generated_at = None; pending; pending_error = None; retry_meta = [];
      rules = []; rules_error = None; recent_resolved = [];
      recent_resolved_error = None; recent_resolved_partial = false; hitl = None }
  in
  let m_inventory =
    let work =
      m_f_detail.work
      |> Work_store.apply_tool_approvals ~observed_at:t0 [ ta0 ]
      |> Work_store.apply_gate_snapshot ~observed_at:t0
           (gate_snapshot [ g_beta1; g_beta2 ])
    in
    Model.rebuild_attention { m_f_detail with work }
  in
  let m_f_gone, _ =
    Update.step ~now:t0 m_inventory
      (Msg.Http_reply
         { epoch = m_inventory.epoch;
           reply = Msg.Reply_gate_snapshot (Ok (gate_snapshot [ g_beta1 ])) })
  in
  check_disarmed "server removes the selected Beta row" m_f_gone;
  let m_f_moved, _ = step m_f_gone (mk_key Keymap.Input.Down) in
  let _, cmds_approve_alpha = step m_f_moved (char_k ~shift:true "Y") in
  Alcotest.(check bool) "moving to Alpha enables approval of that row" true
    (has_cmd
       (function
         | Cmd.Http_post
             { req = Cmd.Post_tool_approval { approval_id = "ta-0"; _ }; _ } ->
             true
         | _ -> false)
       cmds_approve_alpha);
  (* Scenario B: acting on Beta1 (Gate_reject auto-advances to Beta2), then clearing filter & switching to Pulse keeps Beta2 *)
  let m_gr_cleared, _ = Nav_filter.set_active_filter_query "" m_gr_sub in
  let m_gr_pulse, _ = Nav_jump.switch_workspace m_gr_sub Nav.Pulse in
  Alcotest.(check (option string))
    "CR P2 #3: clearing filter after Gate_reject auto-advance stays on gate:gate-b2"
    (Some "gate:gate-b2")
    (Option.map (fun (e : Attention.entry) -> e.id)
       (Fast_approval_strip.fast_approval_strip_item m_gr_cleared));
  Alcotest.(check (option string))
    "CR P2 #3: switching to Pulse after filtered auto-advance keeps gate:gate-b2 selected"
    (Some "gate:gate-b2")
    (Option.map (fun (e : Attention.entry) -> e.id)
       (Attention.current_filtered_item ~query:"" m_gr_pulse.attention))

let suites =
  [ ( "ux_sweep"
    , [ Alcotest.test_case
            "UX Sweep 12 Fixes: Attention sync, Composer PgUp/PgDn, Ctrl+Q 2-press, Dive return, Goals filter/sort, Goal_dive/Task_dive, Overrule auto-seed, 400 guards, Board comments scroll"
            `Quick test_ux_sweep_12_fixes
      ] )
  ]
