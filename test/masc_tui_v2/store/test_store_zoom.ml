open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_layer1_input_esc_focus_traps () =
  (* #1: Failed Reply_turn_interrupt must not trap Esc in Keepers Focus Mode forever,
     while explicit Ctrl+X remains retryable on the same active operation. *)
  let keeper = "alpha" in
  let m_chat_run =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    let base =
      {
        base with
        fleet =
          base.fleet
          |> Fleet_roster.select_keeper keeper
          |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
        nav =
          {
            base.nav with
            workspace = Nav.Keepers;
            zoomed = true;
          };
        drafts =
          base.drafts |> Drafts.set_active_keeper keeper
          |> Drafts.insert_text "hello" |> Drafts.set_focus false;
      }
    in
    let m_sub, _ = Update.execute_action ~now:t0 base Keymap.Submit_steer in
    let tx_s =
      match Drafts.active_tx_for_keeper ~keeper m_sub.drafts with
      | Some tx -> tx
      | None -> Alcotest.fail "missing submitted tx"
    in
    let m_acc, _ =
      Update.step ~now:t0 m_sub
        (Msg.Chat_stream_chunk
           {
             epoch = m_sub.epoch;
             keeper;
             request_id = tx_s.request_id;
             is_btw = false;
             position = None;
             chunk =
               Wire_chat_stream.Chunk_accepted
                 {
                   operation_id = tx_s.request_id;
                   queued_count = 0;
                   state = Keeper_chat_operation.State_name.Running;
                   interactive_outcome = None;
                   control_token = None;
                 };
           })
    in
    m_acc
  in
  let has_interrupt_post cmds =
    List.exists
      (function
        | Cmd.Http_post { req = Cmd.Post_keeper_turn_interrupt _; _ } -> true
        | _ -> false)
      (Cmd.flatten cmds)
  in
  let m_esc1, cmds_esc1 =
    Update.step ~now:t1 m_chat_run (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "#1: first Esc sends Post_keeper_turn_interrupt" true
    (has_interrupt_post cmds_esc1);
  let target =
    match
      List.find_map
        (function
          | Cmd.Http_post
              { req = Cmd.Post_keeper_turn_interrupt { target; _ }; _ } ->
              Some target
          | _ -> None)
        (Cmd.flatten cmds_esc1)
    with
    | Some t -> t
    | None -> Alcotest.fail "expected interrupt target"
  in
  let m_int_err, _ =
    Update.step ~now:t2 m_esc1
      (Msg.Http_reply
         {
           epoch = m_esc1.epoch;
           reply =
             Msg.Reply_turn_interrupt
               {
                 keeper;
                 target;
                 result = Error (Msg.Transport (Health.Other_io "503"));
               };
         })
  in
  let _, cmds_ctrlx =
    Update.step ~now:t2 m_int_err (Msg.Key_event (char_key ~ctrl:true "x"))
  in
  Alcotest.(check bool)
    "#1: Ctrl+X stays retryable after failed interrupt" true
    (has_interrupt_post cmds_ctrlx);
  let m_esc2, cmds_esc2 =
    Update.step ~now:t2 m_int_err (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool)
    "#1: second Esc exits Keepers Focus Mode instead of looping after failed interrupt"
    true (not m_esc2.nav.zoomed);
  Alcotest.(check bool) "#1: second Esc sends 0 duplicate interrupt POSTs" false
    (has_interrupt_post cmds_esc2);

  (* #3: Universal pane_index clamp on Update.step + Tab recovery from stale pane_index *)
  let m_tasks0 =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 2 };
      work = Work_store.set_tab Nav.Work_tasks base.work;
    }
  in
  let m_tasks_clamped, _ =
    Update.step ~now:t0 m_tasks0 (Msg.Tick { wall_unix = 1_795_254_000.0 })
  in
  Alcotest.(check int)
    "#3: Update.step clamps stale pane_index=2 down to focusable_pane_count - 1 (1)"
    1 m_tasks_clamped.nav.pane_index;
  let m_stale_1pane =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:30 () in
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          sidebar_open = Some false;
          pane_index = 2;
        };
      work =
        Work_store.set_tab Nav.Work_inbox base.work
        |> Work_store.apply_asks ~observed_at:t0 [];
    }
    |> Model.rebuild_attention
  in
  let m_tab_rec, _ =
    Update.step ~now:t0 m_stale_1pane (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check int) "#3: Tab recovers pane_index=0 from stale pane_index" 0
    m_tab_rec.nav.pane_index;

  (* #8: Alt+] sub-tab switch clears filter_focused *)
  let m_flt =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    {
      base with
      nav = { base.nav with workspace = Nav.Work; filter_focused = true };
      work = Work_store.set_tab Nav.Work_inbox base.work;
    }
  in
  let m_flt_next, _ =
    Update.step ~now:t0 m_flt (Msg.Key_event (char_key ~alt:true "]"))
  in
  Alcotest.(check bool) "#8: Alt+] switches Work tab" true
    (not (Nav.equal_work_tab m_flt_next.work.active_tab Nav.Work_inbox));
  Alcotest.(check bool) "#8: Alt+] clears filter_focused" false
    m_flt_next.nav.filter_focused;

  (* #10: Async Voice_transcript appends text without hijacking overlay/filter/Micro focus *)
  let m_ov_voice =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_general_ui);
        };
    }
  in
  let m_ov_after, _ =
    Update.step ~now:t0 m_ov_voice
      (Msg.Voice_event (Msg.Voice_transcript "dictated text"))
  in
  Alcotest.(check string) "#10: voice transcript appended while overlay open"
    "dictated text" (Drafts.current_draft m_ov_after.drafts).text;
  Alcotest.(check bool) "#10: voice transcript does not steal composer focus over overlay"
    false (Drafts.is_focused m_ov_after.drafts);
  Alcotest.(check bool) "#10: Settings overlay stays open" true
    (Option.is_some m_ov_after.nav.overlay);
  let m_micro_voice = Model.initial ~auth_session:Rbac.admin_session ~cols:60 ~rows:20 () in
  let m_micro_after, _ =
    Update.step ~now:t0 m_micro_voice
      (Msg.Voice_event (Msg.Voice_transcript "micro voice"))
  in
  Alcotest.(check bool) "#10: voice transcript does not focus composer on Micro"
    false (Drafts.is_focused m_micro_after.drafts);

  (* #13a: Knowledge > Artifacts detail/zoomed [N] searches previous match instead of Fast_deny_top *)
  let art : Wire_artifacts.artifact_entry =
    {
      id = "art-search-1";
      revision = 1;
      title = "Searchable Doc";
      summary = "";
      author = "alpha";
      created_at_unix = 1_795_254_000.0;
      body = { sha256 = "sha-search-1"; bytes = 64; mime = "text/markdown" };
    }
  in
  let detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = art;
      content = "needle line 1\n\nfiller\n\nneedle line 2";
      revisions = [];
      sharing = Some { shared = false; version = 1 };
    }
  in
  let m_art_n =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    let knowledge =
      Knowledge_state.empty
      |> Knowledge_store.set_tab Nav.Knowledge_artifacts
      |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art ]
      |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 detail
      |> Knowledge_documents_store.set_artifact_search "needle"
    in
    let work =
      base.work
      |> Work_store.apply_tool_approvals ~observed_at:t0
           [ sample_tool_approval ~id:"ap-strip-1" ~keeper:"alpha" () ]
    in
    {
      base with
      work;
      knowledge;
      nav = { base.nav with workspace = Nav.Knowledge; zoomed = true };
    }
    |> Model.rebuild_attention
  in
  let m_art_after_n, cmds_art_n =
    Update.step ~now:t0 m_art_n (Msg.Key_event (char_key "N"))
  in
  Alcotest.(check bool) "#13a: [N] in zoomed Artifacts does not open deny modal"
    true (Option.is_none m_art_after_n.nav.overlay);
  Alcotest.(check int) "#13a: [N] in zoomed Artifacts emits 0 approval POSTs" 0
    (List.length (Cmd.flatten cmds_art_n));
  Alcotest.(check int) "#13a: [N] steps to previous search match (wraps to idx 1)"
    1 m_art_after_n.knowledge.artifact_search_match_idx;
  let has_tool_deny_post cmds =
    List.exists
      (function
        | Cmd.Http_post
            {
              req =
                Cmd.Post_tool_approval
                  {
                    approval_id = "ap-strip-1";
                    decision = Wire_approvals.Tool_deny;
                    _;
                  };
              _;
            } ->
            true
        | _ -> false)
      (Cmd.flatten cmds)
  in
  let _m_art_alt_n, cmds_art_alt_n =
    Update.step ~now:t0 m_art_n (Msg.Key_event (char_key ~alt:true "n"))
  in
  Alcotest.(check bool)
    "#13a: [Alt+N] in Artifacts detail with active search still routes to Fast_deny_top"
    true (has_tool_deny_post cmds_art_alt_n);
  let m_art_empty_search =
    {
      m_art_n with
      knowledge = Knowledge_documents_store.set_artifact_search "" m_art_n.knowledge;
    }
  in
  let _m_art_empty_n, cmds_art_empty_n =
    Update.step ~now:t0 m_art_empty_search (Msg.Key_event (char_key "N"))
  in
  Alcotest.(check bool)
    "#13a: [N] in Artifacts detail with empty search falls through to Fast_deny_top"
    true (has_tool_deny_post cmds_art_empty_n);

  (* #13b & #19b & #19c: Settings edit/dirty Global guards, narrow resize Pane_inspector, Micro Settings / *)
  let schema_str_bool : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-l1";
      sections =
        [
          {
            id = "economy_connectors";
            category = Wire_config.Cat_voice_integrations;
            title = "Voice & Integrations";
            fields =
              [
                {
                  table = "voice";
                  key = "voice_id";
                  full_key = "voice.voice_id";
                  label = "Voice";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_string;
                  value = Wire_config.Val_string "calm";
                  default_value = Some (Wire_config.Val_string "calm");
                  provenance = Wire_config.Prov_default;
                  value_state = Wire_config.Inherited;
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
  let m_set_wide =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    let config =
      Config_store.empty
      |> Config_store.set_focus_mode Config_store.All_incl_defaults
      |> Config_store.set_tab Nav.Settings_voice_integrations
      |> Config_store.apply_schema ~observed_at:t0 schema_str_bool
      |> Config_store.set_pane Config_store.Pane_inspector
    in
    {
      base with
      config;
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_voice_integrations);
        };
    }
  in
  (* Begin editing text field -> Ctrl+K must NOT abandon edit *)
  let m_set_edit, _ =
    Update.step ~now:t0 m_set_wide (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "#13b: Settings Enter begins editing text field" true
    (Config_store.is_editing_field m_set_edit.config);
  let m_set_edit_k, _ =
    Update.step ~now:t0 m_set_edit (Msg.Key_event (char_key ~ctrl:true "k"))
  in
  Alcotest.(check bool)
    "#13b: Ctrl+K while editing Settings field stays in Settings editing" true
    (Config_store.is_editing_field m_set_edit_k.config
    && Option.equal Nav.equal_overlay m_set_edit_k.nav.overlay
         (Some (Nav.Settings Nav.Settings_voice_integrations)));
  (* Commit a field edit. Only two consecutive Esc presses authorize discard. *)
  let m_set_typed, _ =
    Update.step ~now:t0 m_set_edit (Msg.Key_event (char_key "x"))
  in
  let m_set_dirty, _ =
    Update.step ~now:t0 m_set_typed (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "#13b: committed edit stages dirty=1" 1
    (Config_store.dirty_count m_set_dirty.config);
  let press m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
  let open_settings m =
    Option.equal Nav.equal_overlay m.Model.nav.overlay
      (Some (Nav.Settings Nav.Settings_voice_integrations))
  in
  let check_blocked label m ev =
    let next, commands = press m ev in
    Alcotest.(check bool) label true
      (open_settings next && Config_store.dirty_count next.config = 1
       && not next.config.discard_confirm_armed && List.is_empty commands
       && match next.toast with
          | Some { level = Model.Toast_warning; _ } -> true
          | Some _ | None -> false);
    next
  in
  let palette_key = char_key ~ctrl:true "k" in
  let after_palette =
    check_blocked "dirty Ctrl+K retains the edit without arming discard"
      m_set_dirty palette_key
  in
  let after_repeat =
    check_blocked "repeated Ctrl+K leaves discard unarmed" after_palette palette_key
  in
  let after_help =
    check_blocked "Settings ? also protects the edit" after_repeat (char_key "?")
  in
  let after_first_esc, _ = press after_help (key Keymap.Input.Escape) in
  Alcotest.(check bool) "first Esc arms discard and keeps the edit" true
    (open_settings after_first_esc && after_first_esc.config.discard_confirm_armed
     && Config_store.dirty_count after_first_esc.config = 1);
  let after_close, _ = press after_first_esc (key Keymap.Input.Escape) in
  Alcotest.(check bool) "second Esc closes Settings and discards the edit" true
    (Option.is_none after_close.nav.overlay && Config_store.dirty_count after_close.config = 0
     && not after_close.config.discard_confirm_armed);
  let after_retry, _ = press after_close palette_key in
  Alcotest.(check bool) "Ctrl+K opens the palette after explicit discard" true
    (Option.equal Nav.equal_overlay after_retry.nav.overlay (Some Nav.Palette));
  let teleport_key = char_key ~alt:true "j" in
  let no_target, _ = press m_set_dirty teleport_key in
  Alcotest.(check bool) "Alt+J with no target preserves Settings and reports no item" true
    (open_settings no_target && not no_target.config.discard_confirm_armed
     && match no_target.toast with
        | Some { level = Model.Toast_info; _ } -> true
        | Some _ | None -> false);
  let attention =
    Attention.rebuild ~asks:[ sample_ask () ] ~tool_approvals:[]
      ~gate_pending:[] ~goals:[] Attention.empty
  in
  let with_target = { m_set_dirty with attention } in
  let blocked_jump =
    check_blocked "Alt+J protects dirty Settings when it would open an ask"
      with_target teleport_key
  in
  Alcotest.(check bool) "blocked jump leaves the ask unopened" true
    (Option.is_none blocked_jump.ask_modal);
  let clean_jump, _ = press { m_set_wide with attention } teleport_key in
  Alcotest.(check bool) "Alt+J opens that same ask from clean Settings" true
    (Option.equal Nav.equal_overlay clean_jump.nav.overlay (Some Nav.Ask_answer));
  (* Btw_query left via Ctrl+K clears drafts.btw *)
  let m_btw =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    {
      base with
      nav = { base.nav with overlay = Some (Nav.Inline_action Nav.Btw_query) };
      inline_modal = Some (Modal_form.inline_modal_for Nav.Btw_query);
      drafts =
        {
          base.drafts with
          btw =
            Drafts.Btw_answered
              { keeper = "alpha"; prompt = "hi"; reply = "pong" };
        };
    }
  in
  let m_btw_k, _ =
    Update.step ~now:t0 m_btw (Msg.Key_event (char_key ~ctrl:true "k"))
  in
  Alcotest.(check bool) "#13b: leaving Btw_query via Ctrl+K clears drafts.btw"
    true
    (match m_btw_k.drafts.btw with Drafts.Btw_idle -> true | _ -> false);

  (* #19a: Ask_answer [?] opens Help and [Esc] restores Ask_answer with ask_modal intact *)
  let ask = sample_ask ~id:"ask-help-1" ~keeper:"alpha" () in
  let m_ask =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
    {
      base with
      nav = { base.nav with overlay = Some Nav.Ask_answer };
      ask_modal = Some (Ask_modal_draft.ask_modal_for ask);
    }
  in
  let m_ask_help, _ =
    Update.step ~now:t0 m_ask (Msg.Key_event (char_key "?"))
  in
  Alcotest.(check bool) "#19a: [?] in Ask_answer opens Help" true
    (Option.equal Nav.equal_overlay m_ask_help.nav.overlay (Some Nav.Help));
  Alcotest.(check bool) "#19a: Help preserves ask_modal for return" true
    (Option.is_some m_ask_help.ask_modal);
  let m_ask_back, _ =
    Update.step ~now:t0 m_ask_help (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "#19a: Esc from Help returns to Ask_answer" true
    (Option.equal Nav.equal_overlay m_ask_back.nav.overlay (Some Nav.Ask_answer));
  Alcotest.(check bool) "#19a: ask_modal still intact after Help round-trip" true
    (Option.is_some m_ask_back.ask_modal);

  (* #19b: Narrow resize (< 74 cols) normalizes Settings pane to Pane_inspector *)
  let m_set_tree =
    {
      m_set_wide with
      config = Config_store.set_pane Config_store.Pane_tree m_set_wide.config;
    }
  in
  let m_set_narrow, _ =
    Update.step ~now:t0 m_set_tree (Msg.Resize { cols = 68; rows = 28 })
  in
  Alcotest.(check bool)
    "#19b: narrow Resize normalizes Settings pane to Pane_inspector" true
    (match m_set_narrow.config.settings_pane with
    | Config_store.Pane_inspector -> true
    | Config_store.Pane_tree -> false);

  (* #19c: Micro viewport allows [/] inside Settings while keeping bare Micro blocked *)
  let m_micro_set =
    let base = Model.initial ~auth_session:Rbac.admin_session ~cols:60 ~rows:20 () in
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_general_ui);
        };
    }
  in
  let m_micro_set_flt, _ =
    Update.step ~now:t0 m_micro_set (Msg.Key_event (char_key "/"))
  in
  Alcotest.(check bool) "#19c: [/] focuses search in Settings on Micro viewport"
    true m_micro_set_flt.nav.filter_focused;
  let m_micro_bare_flt, _ =
    Update.step ~now:t0 (Model.initial ~auth_session:Rbac.admin_session ~cols:60 ~rows:20 ())
      (Msg.Key_event (char_key "/"))
  in
  Alcotest.(check bool) "#19c: [/] stays blocked on bare Micro viewport" false
    m_micro_bare_flt.nav.filter_focused

let suites =
  [ ( "zoom"
    , [ Alcotest.test_case
            "Universal zoom across Work/Runtime/Infra, detail_visible SSOT & workspace_return_stack"
            `Quick
            (fun () ->
              let step m msg = Update.step ~now:t0 m msg in
              let step_k m k = step m (Msg.Key_event k) in
              (* 1. can_zoom_current_view enabled across Work/Runtime/Infra master-detail tabs *)
              let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 () in
              Alcotest.(check bool) "Pulse stays non-zoomable" false
                (Model.can_zoom_current_view base);
              let m_work_tasks =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work; pane_index = 1 };
                  work = Work_store.set_tab Nav.Work_tasks base.work;
                }
              in
              Alcotest.(check bool) "Work_tasks can zoom" true
                (Model.can_zoom_current_view m_work_tasks);
              let m_wt_z, _ = step_k m_work_tasks (char_key "z") in
              Alcotest.(check bool) "Work_tasks [z] enables zoom" true
                m_wt_z.nav.zoomed;
              Alcotest.(check int) "Work_tasks zoomed focusable_pane_count = 1" 1
                (Pane_layout.focusable_pane_count m_wt_z);
              let m_wt_un, _ = step_k m_wt_z (key Keymap.Input.Escape) in
              Alcotest.(check bool) "Work_tasks Esc unzooms and restores pane 1"
                true
                ((not m_wt_un.nav.zoomed) && Int.equal m_wt_un.nav.pane_index 1);
              let m_work_candle =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work };
                  work = Work_store.set_tab Nav.Work_candle_scorecard base.work;
                }
              in
              Alcotest.(check bool) "Work_candle_scorecard stays non-zoomable"
                false (Model.can_zoom_current_view m_work_candle);
              let m_rt_lanes =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Runtime };
                  runtime =
                    Runtime_state.set_tab Nav.Runtime_job_runs base.runtime;
                }
              in
              Alcotest.(check bool) "Runtime_job_runs stays non-zoomable" false
                (Model.can_zoom_current_view m_rt_lanes);
              let m_rt_eff =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Runtime };
                  runtime =
                    Runtime_state.set_tab Nav.Runtime_efficiency_spend
                      base.runtime;
                }
              in
              Alcotest.(check bool) "Runtime_efficiency_spend stays non-zoomable"
                false (Model.can_zoom_current_view m_rt_eff);
              (* 2. Compact 80x24 Infra_sandboxes: detail_visible flips false -> true on zoom *)
              let compact_sb =
                let c = Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 () in
                {
                  c with
                  nav = { c.nav with workspace = Nav.Infra };
                  infra = Infra_store.set_tab Nav.Infra_sandboxes c.infra;
                }
              in
              Alcotest.(check bool)
                "80x24 Infra_sandboxes unzoomed detail_visible = false" false
                (Pane_layout.detail_visible compact_sb);
              let compact_sb_z, _ = step_k compact_sb (char_key "z") in
              Alcotest.(check bool)
                "80x24 Infra_sandboxes zoomed detail_visible = true" true
                (compact_sb_z.nav.zoomed && Pane_layout.detail_visible compact_sb_z);
              (* 3. workspace_return_stack preserves Ask_answer draft and restores on Esc *)
              let ask = sample_ask ~id:"ask-ws-ret" ~keeper:"alpha" () in
              let m_ask =
                {
                  base with
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Work;
                      pane_index = 1;
                      overlay = Some Nav.Ask_answer;
                    };
                  work = Work_store.set_tab Nav.Work_inbox base.work;
                  ask_modal = Some (Ask_modal_draft.ask_modal_for ask);
                }
              in
              let m_jumped, _ =
                Nav_jump.jump_to_workspace ~zoomed:true m_ask Nav.Infra
              in
              Alcotest.(check bool)
                "jump_to_workspace moves to Infra zoomed and preserves ask_modal"
                true
                (Nav.equal_workspace m_jumped.nav.workspace Nav.Infra
                && m_jumped.nav.zoomed
                && Option.is_none m_jumped.nav.overlay
                && Option.is_some m_jumped.ask_modal
                && Int.equal (List.length m_jumped.nav.workspace_return_stack) 1);
              let m_esc1, _ = step_k m_jumped (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "First Esc unzooms jumped destination while keeping return frame"
                true
                ((not m_esc1.nav.zoomed)
                && Nav.equal_workspace m_esc1.nav.workspace Nav.Infra
                && Int.equal (List.length m_esc1.nav.workspace_return_stack) 1);
              let m_esc2, _ = step_k m_esc1 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Second Esc pops workspace_return_stack back to Ask_answer with draft intact"
                true
                (Nav.equal_workspace m_esc2.nav.workspace Nav.Work
                && Nav.equal_work_tab m_esc2.work.active_tab Nav.Work_inbox
                && Option.equal Nav.equal_overlay m_esc2.nav.overlay
                     (Some Nav.Ask_answer)
                && Option.is_some m_esc2.ask_modal
                && m_esc2.nav.workspace_return_stack = []);
              let m_sw, _ = Nav_jump.switch_workspace m_jumped Nav.Pulse in
              Alcotest.(check bool)
                "Explicit switch_workspace clears workspace_return_stack and ask_modal"
                true
                (m_sw.nav.workspace_return_stack = []
                && Option.is_none m_sw.ask_modal);
              (* 4. P1-1: Help/sidebar/dive while workspace_return_stack holds Ask_answer preserves ask_modal *)
              let m_j_help, _ = Nav_open.open_overlay m_jumped Nav.Help in
              Alcotest.(check bool)
                "Help opened after Ask_answer jump keeps ask_modal intact" true
                (Option.is_some m_j_help.ask_modal);
              let m_j_sb = Nav_sidebar.enter_sidebar_focus m_jumped in
              Alcotest.(check bool)
                "Sidebar focus after Ask_answer jump keeps ask_modal intact"
                true (Option.is_some m_j_sb.ask_modal);
              let m_j_dive, _ =
                Nav_open.open_inspector m_jumped
                  (Nav.Verification_inspector "ver-1")
              in
              let m_j_dive_pop, _ =
                step_k m_j_dive (key Keymap.Input.Escape)
              in
              Alcotest.(check bool)
                "Dive push/pop after Ask_answer jump keeps ask_modal intact"
                true
                (Option.is_some m_j_dive.ask_modal
                && Option.is_some m_j_dive_pop.ask_modal);
              let m_j_pal, _ =
                Palette_search.open_palette m_jumped Model.Palette_commands
              in
              let m_j_pal_esc, _ =
                step_k m_j_pal (key Keymap.Input.Escape)
              in
              Alcotest.(check bool)
                "Palette open/close after Ask_answer jump keeps ask_modal intact"
                true
                (Option.is_some m_j_pal.ask_modal
                && Option.is_some m_j_pal_esc.ask_modal);
              let m_j_from_dive, _ =
                Nav_jump.jump_to_workspace ~zoomed:false m_j_dive Nav.Runtime
              in
              let m_j_from_dive_back, _ =
                step_k m_j_from_dive (key Keymap.Input.Escape)
              in
              Alcotest.(check bool)
                "jump_to_workspace from inside dive preserves ask_modal and restores dive on Esc"
                true
                (Option.is_some m_j_from_dive.ask_modal
                && Option.is_some (Model.active_inspector m_j_from_dive_back)
                && Option.is_some m_j_from_dive_back.ask_modal);
              (* 5. P1-3: Subview flip clears zoom; stale zoom on non-zoomable view normalizes on Esc *)
              let m_rules_z =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work; zoomed = true; pane_index = 0 };
                  work =
                    {
                      (Work_store.set_tab Nav.Work_inbox base.work) with
                      inbox_subview = Work_store.Inbox_rules;
                    };
                }
              in
              let m_hist, _ = step_k m_rules_z (char_key "v") in
              Alcotest.(check bool)
                "Work_inbox [v] subview flip clears zoomed" false
                m_hist.nav.zoomed;
              let m_stale_z =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work; zoomed = true };
                  work = Work_store.set_tab Nav.Work_inbox base.work;
                }
              in
              let m_stale_esc, _ =
                step_k m_stale_z (key Keymap.Input.Escape)
              in
              Alcotest.(check bool)
                "Esc clears stale zoomed on non-zoomable empty Work_inbox" false
                m_stale_esc.nav.zoomed)
      ; Alcotest.test_case
            "Layer 2: remove Lane/Log/Sandbox dives, [Space] Json_tree & Incidents [o] jump"
            `Quick
            (fun () ->
              let step m msg = Update.step ~now:t0 m msg in
              let step_k m k = step m (Msg.Key_event k) in
              let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 () in
              (* 1. Incidents [o] Source_runtime & Source_sandbox jump_to_workspace + Esc restores Incidents *)
              let inc_rt, _ =
                Incidents.push ~occurred_at_unix:1_795_254_000.0
                  ~source:(Health.Source_runtime "lane-b")
                  ~summary:(Say.literal "Lane degraded") ~detail:"429"
                  ~status:Health.Resolved Incidents.empty
              in
              let m_inc_rt =
                {
                  base with
                  nav = { base.nav with overlay = Some Nav.Incidents };
                  incidents = inc_rt;
                }
              in
              let m_j_rt, _ = step_k m_inc_rt (char_key "o") in
              Alcotest.(check bool)
                "Incidents [o] Source_runtime opens Models"
                true
                (Pane_focus.models_in_front m_j_rt
                && Option.is_none (Model.active_inspector m_j_rt)
                && Int.equal (List.length m_j_rt.nav.workspace_return_stack) 1);
              let m_j_rt_back, _ = step_k m_j_rt (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc from jumped Runtime returns to Incidents overlay" true
                (Option.equal Nav.equal_overlay m_j_rt_back.nav.overlay
                   (Some Nav.Incidents)
                && m_j_rt_back.nav.workspace_return_stack = []);
              let inc_sb, _ =
                Incidents.push ~occurred_at_unix:1_795_254_000.0
                  ~source:(Health.Source_sandbox "alpha")
                  ~summary:(Say.literal "Sandbox error") ~detail:"sock missing"
                  ~status:Health.Resolved Incidents.empty
              in
              let m_inc_sb =
                {
                  base with
                  nav = { base.nav with overlay = Some Nav.Incidents };
                  incidents = inc_sb;
                }
              in
              let m_j_sb, _ = step_k m_inc_sb (char_key "o") in
              Alcotest.(check bool)
                "Incidents [o] Source_sandbox jumps to Infra_sandboxes and retains its explicit target when cold"
                true
                (Nav.equal_workspace m_j_sb.nav.workspace Nav.Infra
                && Nav.equal_infra_tab m_j_sb.infra.active_tab
                     Nav.Infra_sandboxes
                && Option.is_none (Model.active_inspector m_j_sb)
                && (match m_j_sb.infra.sandbox_target with
                   | Infra_store.Target_keeper keeper -> String.equal keeper "alpha"
                   | Infra_store.Browse_sandboxes -> false)
                && Int.equal (List.length m_j_sb.nav.workspace_return_stack) 1);
              (* Round trip from another Infra tab: the return frame must
                 record the departure tab, not the Sandboxes tab the jump
                 selects. *)
              let m_inc_sb_logs =
                {
                  m_inc_sb with
                  nav = { m_inc_sb.nav with workspace = Nav.Infra };
                  infra =
                    Infra_store.set_tab Nav.Infra_activity_logs m_inc_sb.infra;
                }
              in
              let m_j_sb_logs, _ = step_k m_inc_sb_logs (char_key "o") in
              Alcotest.(check bool)
                "Incidents [o] Source_sandbox from Activity & Logs opens Sandboxes"
                true
                (Nav.equal_infra_tab m_j_sb_logs.infra.active_tab
                   Nav.Infra_sandboxes
                && Int.equal
                     (List.length m_j_sb_logs.nav.workspace_return_stack) 1);
              let m_j_sb_logs_back, _ =
                step_k m_j_sb_logs (key Keymap.Input.Escape)
              in
              Alcotest.(check bool)
                "Esc after Incidents sandbox jump restores Activity & Logs and Incidents"
                true
                (Nav.equal_workspace m_j_sb_logs_back.nav.workspace Nav.Infra
                && Nav.equal_infra_tab m_j_sb_logs_back.infra.active_tab
                     Nav.Infra_activity_logs
                && Option.equal Nav.equal_overlay m_j_sb_logs_back.nav.overlay
                     (Some Nav.Incidents)
                && m_j_sb_logs_back.nav.workspace_return_stack = []);
              (* 2. A zoomed view that shows raw JSON closes it when it goes *)
              let m_raw_z =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work; zoomed = true };
                  work = Work_store.set_tab Nav.Work_tasks base.work;
                  infra = { base.infra with show_raw_json = true };
                }
              in
              let m_z_unzoom, _ = step_k m_raw_z (char_key "z") in
              Alcotest.(check bool)
                "[z] unzoom clears show_raw_json cleanly" true
                ((not m_z_unzoom.nav.zoomed)
                && not m_z_unzoom.infra.show_raw_json);
              let m_sw_raw, _ = Nav_jump.switch_workspace m_raw_z Nav.Infra in
              Alcotest.(check bool)
                "switch_workspace clears show_raw_json cleanly" false
                m_sw_raw.infra.show_raw_json)
      ; Alcotest.test_case
            "Layer 3: inline Incidents zoom + Memory Window_revs pin replace Incident_dive and Memory_diff_dive"
            `Quick
            (fun () ->
              let step m msg = Update.step ~now:t0 m msg in
              let step_k m k = step m (Msg.Key_event k) in
              let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 () in
              (* 1. Incidents overlay: [Space] toggles show_dismissed on list, toggles raw JSON when zoomed; Esc 3-step unwind *)
              let incs, _ =
                Incidents.push ~occurred_at_unix:1_795_254_000.0
                  ~source:Health.Source_client_http
                  ~summary:(Say.literal "HTTP 502")
                  ~detail:"{\"error\":\"bad_gateway\"}"
                  ~status:Health.Resolved Incidents.empty
              in
              let m_inc =
                {
                  base with
                  nav = { base.nav with overlay = Some Nav.Incidents };
                  incidents = incs;
                }
              in
              let m_sp_list, _ = step_k m_inc (char_key " ") in
              Alcotest.(check bool)
                "Incidents list [Space] toggles show_dismissed, not show_raw_json"
                true
                (m_sp_list.incidents.show_dismissed
                && not m_sp_list.incidents.show_raw_json);
              let m_o_zoom, _ = step_k m_inc (char_key "o") in
              Alcotest.(check bool)
                "Incidents [o] on Source_client_http zooms inline without dive"
                true
                (m_o_zoom.incidents.zoomed
                && Option.is_none (Model.active_inspector m_o_zoom));
              let m_sp_zoom, _ = step_k m_o_zoom (char_key " ") in
              Alcotest.(check bool)
                "Zoomed Incidents [Space] toggles show_raw_json without mutating show_dismissed"
                true
                (m_sp_zoom.incidents.show_raw_json
                && not m_sp_zoom.incidents.show_dismissed);
              let m_e1, _ = step_k m_sp_zoom (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc #1 clears zoomed Incidents raw JSON" true
                ((not m_e1.incidents.show_raw_json) && m_e1.incidents.zoomed);
              let m_e2, _ = step_k m_e1 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc #2 collapses zoomed Incidents back to list" true
                ((not m_e2.incidents.zoomed)
                && Option.equal Nav.equal_overlay m_e2.nav.overlay
                     (Some Nav.Incidents));
              let m_e3, _ = step_k m_e2 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc #3 closes Incidents overlay" true
                (Option.is_none m_e3.nav.overlay);
              (* 2. Knowledge > Memory: [D] pins Window_revs + zooms; Esc unzooms then restores previous window *)
              let mdiff : Wire_memory_diff.memory_diff =
                {
                  scope = Wire_memory_diff.Scope_world;
                  range =
                    {
                      window = Some "7d";
                      from_rev = Some 10;
                      to_rev = Some 22;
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
                            total_claims_now = 0;
                            added = 0;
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
              let k7d =
                Knowledge_state.empty
                |> Knowledge_store.set_tab Nav.Knowledge_memory
                |> Knowledge_memory_store.set_memory_diff_window
                     Knowledge_state.Window_7d
                |> Knowledge_memory_store.set_memory_diff ~keeper:None
                     ~window:Knowledge_state.Window_7d
                     (Observed.known ~observed_at:t0 mdiff)
              in
              let m_mem =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Knowledge; pane_index = 1 };
                  knowledge = k7d;
                }
              in
              let m_pin, cmds_pin = step_k m_mem (char_key "D") in
              Alcotest.(check bool)
                "[D] pins Window_revs {10..22}, zooms in place, and fetches diff"
                true
                (Option.is_none (Model.active_inspector m_pin)
                && m_pin.nav.zoomed
                && Knowledge_state.equal_memory_diff_window
                     m_pin.knowledge.memory_diff_window
                     (Knowledge_state.Window_revs { from_rev = 10; to_rev = 22 })
                && List.exists
                     (function
                       | Cmd.Http_get
                           {
                             req =
                               Cmd.Get_memory_diff
                                 {
                                   window =
                                     Knowledge_state.Window_revs
                                       { from_rev = 10; to_rev = 22 };
                                   _;
                                 };
                             _;
                           } ->
                           true
                       | _ -> false)
                     (Cmd.flatten cmds_pin));
              let m_p_esc1, _ = step_k m_pin (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "First Esc unzooms pinned Memory while keeping Window_revs pinned"
                true
                ((not m_p_esc1.nav.zoomed)
                && Knowledge_memory_store.is_memory_diff_pinned m_p_esc1.knowledge);
              let m_p_esc2, _ = step_k m_p_esc1 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Second Esc unpins Window_revs back to prior Window_7d" true
                (Knowledge_state.equal_memory_diff_window
                   m_p_esc2.knowledge.memory_diff_window
                   Knowledge_state.Window_7d))
      ; Alcotest.test_case
            "Wave 3 Layer 3: Depth-1 inspector replacement, Ask return preservation, Skill delete close, scroll isolation"
            `Quick
            (fun () ->
              let key k : Keymap.Input.key_event =
                { key = k; mods = Keymap.Input.no_mods }
              in
              let step_k m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
              let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 ~lang:Say.Lang_en () in
              (* 1. Depth-1 replacement preserves original workspace return frame; single Esc returns cleanly *)
              let m_origin =
                {
                  base with
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Pulse;
                      pane_index = 2;
                      keeper_detail_scroll_offset = 17;
                    };
                }
              in
              let m_insp1, _ =
                Nav_open.open_inspector m_origin (Nav.Tool_inspector "masc_status")
              in
              let m_insp1_sc =
                { m_insp1 with nav = { m_insp1.nav with inspector_scroll_offset = 9 } }
              in
              let m_insp2, _ =
                Nav_open.open_inspector m_insp1_sc (Nav.Skill_inspector "ocaml-coding")
              in
              Alcotest.(check bool)
                "Depth-1 replacement replaces inspector and resets inspector_scroll_offset while keeping keeper_detail_scroll_offset"
                true
                (Option.equal Nav.equal_inspector (Model.active_inspector m_insp2)
                   (Some (Nav.Skill_inspector "ocaml-coding"))
                 && m_insp2.nav.inspector_scroll_offset = 0
                 && m_insp2.nav.keeper_detail_scroll_offset = 17);
              let m_back, _ = step_k m_insp2 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Single Esc from replaced inspector restores original Pulse pane 2 and preserves keeper_detail_scroll_offset"
                true
                (Option.is_none m_back.nav.inspector
                 && Option.is_none m_back.nav.inspector_return
                 && Nav.equal_workspace m_back.nav.workspace Nav.Pulse
                 && m_back.nav.pane_index = 2
                 && m_back.nav.inspector_scroll_offset = 0
                 && m_back.nav.keeper_detail_scroll_offset = 17);
              (* 2. Ask_answer overlay draft survives depth-1 inspector replacement and restores on Esc *)
              let ask = sample_ask ~id:"w3-ask-1" ~keeper:"alpha" () in
              let m_ask =
                {
                  base with
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Work;
                      pane_index = 1;
                      overlay = Some Nav.Ask_answer;
                    };
                  work = Work_store.set_tab Nav.Work_inbox base.work;
                  ask_modal = Some (Ask_modal_draft.ask_modal_for ask);
                }
              in
              let m_a1, _ =
                Nav_open.open_inspector m_ask (Nav.Tool_inspector "masc_status")
              in
              let m_a2, _ =
                Nav_open.open_inspector m_a1 (Nav.Skill_inspector "ocaml-coding")
              in
              let m_a_back, _ = step_k m_a2 (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc after depth-1 inspector replacement restores Ask_answer overlay and draft"
                true
                (Option.is_none m_a_back.nav.inspector
                 && Option.equal Nav.equal_overlay m_a_back.nav.overlay
                      (Some Nav.Ask_answer)
                 && Option.is_some m_a_back.ask_modal);
              (* 3. Skill delete HTTP success closes Skill_inspector via close_inspector and restores return pane *)
              let outcome : Wire_skills.skill_editor_outcome =
                {
                  status = "deleted";
                  snapshot_revision = None;
                  reason = None;
                  recovery_id = None;
                  audit_status = None;
                  preview = None;
                }
              in
              let m_del, cmds_del =
                Update.step ~now:t0 m_insp2
                  (Msg.Http_reply
                     {
                       epoch = m_insp2.epoch;
                       reply =
                         Msg.Reply_skill_editor_outcome
                           {
                             modal_submission_id = m_insp2.modal_submission_seq;
                             action = `Delete;
                             reference = "ocaml-coding";
                             result = Ok outcome;
                           };
                     })
              in
              Alcotest.(check bool)
                "Skill delete closes Skill_inspector, restores original pane 2, and clears inspector_return"
                true
                (Option.is_none m_del.nav.inspector
                 && Option.is_none m_del.nav.inspector_return
                 && m_del.nav.pane_index = 2
                 && List.exists
                      (function
                        | Cmd.Http_get { req = Cmd.Get_skills; _ } -> true
                        | _ -> false)
                      cmds_del);
              (* 4. Skill delete with an unrelated overlay open preserves overlay, avoids clobbering Settings config, and deduplicates Get_skills *)
              let m_insp2_ov =
                {
                  m_insp2 with
                  nav = { m_insp2.nav with overlay = Some Nav.Palette };
                }
              in
              let m_del_ov, cmds_del_ov =
                Update.step ~now:t0 m_insp2_ov
                  (Msg.Http_reply
                     {
                       epoch = m_insp2_ov.epoch;
                       reply =
                         Msg.Reply_skill_editor_outcome
                           {
                             modal_submission_id = m_insp2.modal_submission_seq;
                             action = `Delete;
                             reference = "ocaml-coding";
                             result = Ok outcome;
                           };
                     })
              in
              let flat_del_ov = Cmd.flatten cmds_del_ov in
              let get_skills_count cmds =
                List.length
                  (List.filter
                     (function
                       | Cmd.Http_get { req = Cmd.Get_skills; _ } -> true
                       | _ -> false)
                     cmds)
              in
              Alcotest.(check bool)
                "Skill delete with Palette overlay closes inspector, preserves overlay, and emits Get_skills plus underlying fetches"
                true
                (Option.is_none m_del_ov.nav.inspector
                 && Option.equal Nav.equal_overlay m_del_ov.nav.overlay
                      (Some Nav.Palette)
                 && get_skills_count flat_del_ov = 1
                 && List.length flat_del_ov > 1);
              (* 4b. Dedup branch: underlying Runtime_tools_usage / Tools_keeper_skills already requests Get_skills *)
              let m_rt_skills =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Runtime; pane_index = 0 };
                  runtime =
                    {
                      (Runtime_state.set_tab Nav.Runtime_tools_usage base.runtime)
                      with
                      tools_subview = Runtime_state.Tools_keeper_skills;
                    };
                }
              in
              let m_rt_insp, _ =
                Nav_open.open_inspector m_rt_skills
                  (Nav.Skill_inspector "ocaml-coding")
              in
              let m_rt_insp_ov =
                {
                  m_rt_insp with
                  nav = { m_rt_insp.nav with overlay = Some Nav.Palette };
                }
              in
              let m_rt_del, cmds_rt_del =
                Update.step ~now:t0 m_rt_insp_ov
                  (Msg.Http_reply
                     {
                       epoch = m_rt_insp_ov.epoch;
                       reply =
                         Msg.Reply_skill_editor_outcome
                           {
                             modal_submission_id = m_insp2.modal_submission_seq;
                             action = `Delete;
                             reference = "ocaml-coding";
                             result = Ok outcome;
                           };
                     })
              in
              Alcotest.(check bool)
                "Skill delete over Runtime Skills tab deduplicates Get_skills to exactly 1"
                true
                (Option.is_none m_rt_del.nav.inspector
                 && get_skills_count (Cmd.flatten cmds_rt_del) = 1);
              (* 4c. Settings overlay over Keepers > Config: closing Skill_inspector must not clobber Settings target/schema *)
              let m_k_roster, _ =
                Update.step ~now:t0 base
                  (Msg.Http_reply
                     {
                       epoch = base.epoch;
                       reply =
                         roster_reply
                           (Ok (roster_of [ sample_keeper "alpha" ]));
                     })
              in
              let m_k_cfg =
                {
                  m_k_roster with
                  nav = { m_k_roster.nav with workspace = Nav.Keepers; pane_index = 1 };
                  fleet =
                    { m_k_roster.fleet with keeper_dive_tab = Nav.Keeper_config };
                }
              in
              let m_k_insp, _ =
                Nav_open.open_inspector m_k_cfg
                  (Nav.Skill_inspector "ocaml-coding")
              in
              let m_k_settings =
                {
                  m_k_insp with
                  nav =
                    {
                      m_k_insp.nav with
                      overlay = Some (Nav.Settings Nav.Settings_sandbox_ssh);
                    };
                  config =
                    {
                      (Config_store.set_target Wire_config.Target_runtime
                         m_k_insp.config)
                      with
                      schema = Observed.absent;
                    };
                }
              in
              let m_k_del, k_del_cmds =
                Update.step ~now:t0 m_k_settings
                  (Msg.Http_reply
                     {
                       epoch = m_k_settings.epoch;
                       reply =
                         Msg.Reply_skill_editor_outcome
                           {
                             modal_submission_id = m_insp2.modal_submission_seq;
                             action = `Delete;
                             reference = "ocaml-coding";
                             result = Ok outcome;
                           };
                     })
              in
              Alcotest.(check bool)
                "Skill delete with Settings overlay over Keepers Config closes the inspector"
                true (Option.is_none m_k_del.nav.inspector);
              Alcotest.(check bool)
                "Skill delete with Settings overlay over Keepers Config keeps Settings overlay"
                true
                (Option.equal Nav.equal_overlay m_k_del.nav.overlay
                   (Some (Nav.Settings Nav.Settings_sandbox_ssh)));
              Alcotest.(check bool)
                "Skill delete with Settings overlay over Keepers Config keeps Target_runtime"
                true
                (match m_k_del.config.target with
                 | Wire_config.Target_runtime -> true
                 | Wire_config.Target_keeper _
                 | Wire_config.Target_keeper_create ->
                     false);
              (* The Keepers config tab under the overlay may ask for its own
                 target's schema. The Settings schema slot waits only on a
                 Settings-target read: an absent slot waits on the read that
                 went out, and the step reserves the slot only for its own
                 target. *)
              Alcotest.(check bool)
                "Skill delete with Settings overlay over Keepers Config leaves the schema waiting only on a Target_runtime read"
                true
                (not (Observed.is_loading m_k_del.config.schema)
                 || List.exists
                      (function
                        | Cmd.Http_get { req = Cmd.Get_config_schema target; _ } ->
                            Config_store.equal_config_target target Wire_config.Target_runtime
                        | _ -> false)
                      (Cmd.flatten k_del_cmds));
              (* The Keepers config tab alone, with the Settings target held:
                 its Keeper's schema read goes out and the Settings slot does
                 not wait on it. *)
              let m_k_alone, k_alone_cmds =
                Update.step ~now:t0
                  { m_k_cfg with
                    config =
                      { (Config_store.set_target Wire_config.Target_runtime m_k_cfg.config) with
                        schema = Observed.absent } }
                  (Msg.Http_reply
                     { epoch = m_k_cfg.epoch;
                       reply =
                         Msg.Reply_action_ack
                           { label = Say.literal "saved"; ack_scope = Msg.Ack_refresh_view;
                             for_modal = None; result = Ok () } })
              in
              Alcotest.(check bool)
                "Keepers config tab alone asks for its Keeper's schema" true
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_config_schema (Wire_config.Target_keeper _); _ } -> true
                     | _ -> false)
                   (Cmd.flatten k_alone_cmds));
              Alcotest.(check bool)
                "a Keeper's schema read leaves the Settings schema slot alone" false
                (Observed.is_loading m_k_alone.config.schema);
              (* 5. Knowledge Memory view mode switches do not reset keeper_detail_scroll_offset *)
              let m_kmem =
                {
                  base with
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Knowledge;
                      keeper_detail_scroll_offset = 17;
                    };
                  knowledge =
                    {
                      (Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge)
                      with
                      memory_subview = Knowledge_state.Mem_diff_flow;
                    };
                }
              in
              let m_kmem_t, _ = step_k m_kmem (char_key "t") in
              let m_kmem_e, _ = step_k m_kmem_t (char_key "e") in
              let m_kmem_f, _ = step_k m_kmem_e (char_key "f") in
              Alcotest.(check bool)
                "Knowledge Memory [t]/[e]/[f] view switches transition modes and preserve keeper_detail_scroll_offset"
                true
                (m_kmem_t.nav.keeper_detail_scroll_offset = 17
                 && m_kmem_e.nav.keeper_detail_scroll_offset = 17
                 && m_kmem_f.nav.keeper_detail_scroll_offset = 17
                 && m_kmem_t.knowledge.memory_view_mode
                    = Knowledge_state.View_diff
                 && m_kmem_e.knowledge.memory_view_mode
                    = Knowledge_state.View_evolution
                 && m_kmem_f.knowledge.memory_view_mode
                    = Knowledge_state.View_facts))
      ] )
  ; ( "focus_and_keys"
    , [ Alcotest.test_case
            "Layer 1: input, Esc-cascade, focus-trap, modal & key-hijack fixes"
            `Quick test_layer1_input_esc_focus_traps
      ] )
  ]
