open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let suites =
  [ ( "keepers_workspace"
    , [ Alcotest.test_case
            "Wave 2 Layer 1: unified Keepers workspace replaces Dive_keeper with full parity"
            `Quick
            (fun () ->
              let step_k m k = Update.step ~now:t0 m (Msg.Key_event k) in
              let base =
                let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 () in
                {
                  m0 with
                  fleet =
                    Fleet_roster.apply_keepers ~observed_at:t0
                      [ sample_keeper "alpha"; sample_keeper "beta" ]
                      m0.fleet
                    |> Fleet_roster.select_keeper "alpha";
                }
              in
              (* 1. /model over a Keeper opens Models at that Keeper *)
              let m_kp_focus =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Keepers; zoomed = true };
                }
              in
              let m_models, _ =
                Update.execute_slash ~now:t0 m_kp_focus Slash.Model
              in
              Alcotest.(check bool) "/model in Keepers Focus Mode looks for alpha" true
                (Pane_focus.models_in_front m_models
                 &&
                 match m_models.runtime.models.Models_store.panel with
                 | Some (Models_panel.Keepers { query; _ }) -> String.equal query "alpha"
                 | Some _ | None -> false);
              (* 2. Narrow-screen (80x24) zoomed Keepers > Chat bare Esc unzooms instead of killing server-observed Turn_token, while Ctrl+X interrupts *)
              let narrow_chat =
                let m_n = Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 () in
                {
                  m_n with
                  nav = { m_n.nav with workspace = Nav.Keepers; zoomed = true };
                  fleet =
                    m_n.fleet
                    |> Fleet_roster.select_keeper "alpha"
                    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
                    |> Fleet_turns.apply_turns ~observed_at:t0
                         [
                           {
                             keeper_name = "alpha";
                             chat_control_token = Some "ctrl-narrow";
                             state =
                               Wire_keeper_turns.Turn_active
                                 {
                                   lane = Wire_keeper_turns.Lane_chat;
                                   turn_ref = None;
                                   started_at_unix = 100.0;
                                   interrupt_token = "tok-narrow-1";
                                   preview_observed_through = None;
                                   preview = None;
                                 };
                           };
                         ];
                }
              in
              let m_n_esc, cmds_n_esc =
                step_k narrow_chat (key Keymap.Input.Escape)
              in
              Alcotest.(check bool)
                "Narrow zoomed Keepers > Chat bare Esc unzooms without interrupting server-observed Turn_token"
                true
                ((not m_n_esc.nav.zoomed)
                && not
                     (List.exists
                        (function
                          | Cmd.Http_post
                              { req = Cmd.Post_keeper_turn_interrupt _; _ } ->
                              true
                          | _ -> false)
                        (Cmd.flatten cmds_n_esc)));
              let _, cmds_n_cx =
                step_k narrow_chat (char_key ~ctrl:true "x")
              in
              Alcotest.(check bool)
                "Narrow zoomed Keepers > Chat Ctrl+X still interrupts server-observed Turn_token"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         {
                           req =
                             Cmd.Post_keeper_turn_interrupt
                               {
                                 keeper = "alpha";
                                 target = `Turn_token "tok-narrow-1";
                               };
                           _;
                         } ->
                         true
                     | _ -> false)
                   (Cmd.flatten cmds_n_cx));
              (* 3. [o] on Keepers > Identity prioritizes auth URL over chat URL *)
              let kc_with_url =
                let ks =
                  Keeper_context_store.get_keeper ~keeper:"alpha"
                    base.keeper_context
                in
                let ks' =
                  {
                    ks with
                    github_login =
                      {
                        ks.github_login with
                        device_url =
                          External_url.of_string "https://github.com/login/device";
                      };
                  }
                in
                {
                  base.keeper_context with
                  by_keeper =
                    Keeper_context_store.String_map.add "alpha" ks'
                      base.keeper_context.by_keeper;
                }
              in
              let m_id_open =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Keepers; pane_index = 1 };
                  fleet =
                    Fleet_roster.set_keeper_dive_tab Nav.Keeper_identity base.fleet;
                  keeper_context = kc_with_url;
                }
              in
              let _, cmds_id_o = step_k m_id_open (char_key "o") in
              Alcotest.(check bool)
                "[o] on Keepers > Identity opens GitHub device_url" true
                (List.exists
                   (function
                     | Cmd.Open_external_url url ->
                         String.equal (url :> string) "https://github.com/login/device"
                     | _ -> false)
                   (Cmd.flatten cmds_id_o));
              (* 4. Keeper_config [a] opens Models and [e] opens Settings scoped to alpha *)
              let m_cfg_p1 =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Keepers; pane_index = 1 };
                  fleet =
                    Fleet_roster.set_keeper_dive_tab Nav.Keeper_config base.fleet;
                }
              in
              let m_cfg_a, _ = step_k m_cfg_p1 (char_key "a") in
              Alcotest.(check bool)
                "Keepers > Config [a] opens Models" true
                (Pane_focus.models_in_front m_cfg_a);
              let m_cfg_e, _ = step_k m_cfg_p1 (char_key "e") in
              Alcotest.(check bool)
                "Keepers > Config [e] opens Settings scoped to Target_keeper alpha"
                true
                (Option.equal Nav.equal_overlay m_cfg_e.nav.overlay
                   (Some (Nav.Settings Nav.Settings_keepers_companies))
                && Config_store.equal_config_target m_cfg_e.config.target
                     (Wire_config.Target_keeper "alpha"));
              (* 5. Ask_answer [C] jumps to Keepers > Chat preserving ask_modal; 1 Esc restores Ask_answer on wide *)
              let ask_row = sample_ask ~id:"ask-w2" ~keeper:"beta" () in
              let m_ask =
                {
                  base with
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Work;
                      overlay = Some Nav.Ask_answer;
                    };
                  ask_modal = Some (Ask_modal_draft.ask_modal_for ask_row);
                }
              in
              let m_ask_c, _ = step_k m_ask (char_key ~shift:true "C") in
              Alcotest.(check bool)
                "Ask_answer [C] jumps to Keepers > Chat beta preserving ask_modal"
                true
                (Nav.equal_workspace m_ask_c.nav.workspace Nav.Keepers
                && Option.is_none (Model.active_inspector m_ask_c)
                && Option.is_none m_ask_c.nav.overlay
                && Option.equal String.equal (Model.selected_keeper_name m_ask_c)
                     (Some "beta")
                && Option.is_some m_ask_c.ask_modal);
              let m_ask_back, _ = step_k m_ask_c (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "1 Esc from Ask_answer [C] on wide viewport restores Ask_answer with draft"
                true
                (Option.equal Nav.equal_overlay m_ask_back.nav.overlay
                   (Some Nav.Ask_answer)
                && Option.is_some m_ask_back.ask_modal
                && Nav.equal_workspace m_ask_back.nav.workspace Nav.Work);
              (* 6. Incidents [o] Source_keeper jumps to Keepers > Chat and Esc returns to Incidents *)
              let incs, _ =
                Incidents.push ~occurred_at_unix:1_795_254_000.0
                  ~source:(Health.Source_keeper "beta")
                  ~summary:(Say.literal "Keeper stall")
                  ~detail:"stalled" ~status:Health.Resolved Incidents.empty
              in
              let m_inc =
                {
                  base with
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Pulse;
                      overlay = Some Nav.Incidents;
                    };
                  incidents = incs;
                }
              in
              let m_inc_o, _ = step_k m_inc (char_key "o") in
              Alcotest.(check bool)
                "Incidents [o] Source_keeper jumps to Keepers > Chat beta" true
                (Nav.equal_workspace m_inc_o.nav.workspace Nav.Keepers
                && Option.equal String.equal (Model.selected_keeper_name m_inc_o)
                     (Some "beta")
                && Option.is_none m_inc_o.nav.overlay);
              let m_inc_back, _ = step_k m_inc_o (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc after Incidents [o] Source_keeper restores Incidents overlay"
                true
                (Option.equal Nav.equal_overlay m_inc_back.nav.overlay
                   (Some Nav.Incidents)
                && Nav.equal_workspace m_inc_back.nav.workspace Nav.Pulse);
              (* 7. Narrow viewport (90x28) Ask_answer [C] auto-zooms Focus Mode *)
              let m_narrow_ask =
                {
                  m_ask with
                  viewport = { cols = 90; rows = 28 };
                  breakpoint = Model.Compact;
                }
              in
              let m_n_ask_c, _ = step_k m_narrow_ask (char_key ~shift:true "C") in
              Alcotest.(check bool)
                "Narrow viewport Ask_answer [C] auto-zooms Keepers Focus Mode"
                true
                (Nav.equal_workspace m_n_ask_c.nav.workspace Nav.Keepers
                && m_n_ask_c.nav.zoomed))
      ; Alcotest.test_case
            "Keeper tabs, Trace section switcher, Work and Sandbox"
            `Quick
            (fun () ->
              let step_k m k = Update.step ~now:t0 m (Msg.Key_event k) in
              let base =
                let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 () in
                {
                  m0 with
                  fleet =
                    Fleet_roster.apply_keepers ~observed_at:t0
                      [ sample_keeper "alpha"; sample_keeper "beta" ]
                      m0.fleet
                    |> Fleet_roster.select_keeper "alpha";
                }
              in
              (* 1. [t] and { / } switch Trace sections cleanly without overloading [v] *)
              let m_tr0 =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Keepers; pane_index = 1 };
                  fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace base.fleet;
                }
              in
              let m_tr_v1, _ = step_k m_tr0 (char_key "v") in
              let ks_v1 =
                Keeper_context_store.get_keeper ~keeper:"alpha"
                  m_tr_v1.keeper_context
              in
              Alcotest.(check bool)
                "[v] on Trace_context cycles context subtab without changing trace_section"
                true
                (Keeper_context_store.equal_trace_section ks_v1.trace_section
                   Keeper_context_store.Trace_context
                && Keeper_context_store.equal_context_subtab ks_v1.subtab
                     Keeper_context_store.Ctx_flow);
              let m_tr_tools, cmds_tools = step_k m_tr0 (char_key "t") in
              let ks_tools =
                Keeper_context_store.get_keeper ~keeper:"alpha"
                  m_tr_tools.keeper_context
              in
              Alcotest.(check bool)
                "[t] advances Trace_context -> Trace_tool_calls and fetches tool calls"
                true
                (Keeper_context_store.equal_trace_section ks_tools.trace_section
                   Keeper_context_store.Trace_tool_calls
                && List.exists
                     (function
                       | Cmd.Http_get
                           { req = Cmd.Get_keeper_tool_calls { keeper = "alpha"; _ }; _ }
                         ->
                           true
                       | _ -> false)
                     (Cmd.flatten cmds_tools));
              let m_tr_logs, cmds_logs = step_k m_tr_tools (char_key "}") in
              let ks_logs =
                Keeper_context_store.get_keeper ~keeper:"alpha"
                  m_tr_logs.keeper_context
              in
              Alcotest.(check bool)
                "[}] advances Trace_tool_calls -> Trace_metrics_logs and fetches metrics"
                true
                (Keeper_context_store.equal_trace_section ks_logs.trace_section
                   Keeper_context_store.Trace_metrics_logs
                && List.exists
                     (function
                       | Cmd.Http_get
                           { req = Cmd.Get_keeper_metrics { keeper = "alpha" }; _ } ->
                           true
                       | _ -> false)
                     (Cmd.flatten cmds_logs));
              let m_tr_logs_v, _ = step_k m_tr_logs (char_key "v") in
              let ks_logs_v =
                Keeper_context_store.get_keeper ~keeper:"alpha"
                  m_tr_logs_v.keeper_context
              in
              Alcotest.(check bool)
                "[v] on Trace_metrics_logs toggles Logs_metrics -> Logs_sandbox without leaving section"
                true
                (Keeper_context_store.equal_trace_section ks_logs_v.trace_section
                   Keeper_context_store.Trace_metrics_logs
                && Keeper_context_store.equal_logs_subview ks_logs_v.logs_subview
                     Keeper_context_store.Logs_sandbox);
              let m_tr_rt, cmds_rt = step_k m_tr_logs (char_key "t") in
              let ks_rt =
                Keeper_context_store.get_keeper ~keeper:"alpha"
                  m_tr_rt.keeper_context
              in
              Alcotest.(check bool)
                "[t] advances Trace_metrics_logs -> Trace_runtime and fetches runtime trace"
                true
                (Keeper_context_store.equal_trace_section ks_rt.trace_section
                   Keeper_context_store.Trace_runtime
                && List.exists
                     (function
                       | Cmd.Http_get
                           {
                             req = Cmd.Get_keeper_runtime_trace { keeper = "alpha"; _ };
                             _;
                           } ->
                           true
                       | _ -> false)
                     (Cmd.flatten cmds_rt));
              let m_tr_back, _ = step_k m_tr_rt (char_key "{") in
              let ks_back =
                Keeper_context_store.get_keeper ~keeper:"alpha"
                  m_tr_back.keeper_context
              in
              Alcotest.(check bool)
                "[{] steps backward Trace_runtime -> Trace_metrics_logs" true
                (Keeper_context_store.equal_trace_section ks_back.trace_section
                   Keeper_context_store.Trace_metrics_logs);
              (* 2. Infra > Activity_logs [Enter] jumps to Keepers > Trace (Trace_runtime) without Dive_infra, and Esc returns *)
              let m_infra_act =
                let inf =
                  base.infra
                  |> Infra_store.set_tab Nav.Infra_activity_logs
                  |> Infra_store.set_source_filter Infra_store.Source_events
                  |> Infra_store.push_activity
                       {
                         at_unix = 1795252000.0;
                         kind = Infra_store.Activity_turn_complete;
                         keeper = Some "beta";
                         summary = "turn done";
                         detail = None;
                       }
                in
                {
                  base with
                  nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
                  infra = inf;
                }
              in
              let m_rt_jump, cmds_rt_jump =
                step_k m_infra_act (key Keymap.Input.Enter)
              in
              let ks_beta =
                Keeper_context_store.get_keeper ~keeper:"beta"
                  m_rt_jump.keeper_context
              in
              Alcotest.(check bool)
                "Infra > Activity_logs [Enter] jumps to Keepers > Trace (Trace_runtime) for beta with zero dive"
                true
                (Option.is_none (Model.active_inspector m_rt_jump)
                && Nav.equal_workspace m_rt_jump.nav.workspace Nav.Keepers
                && Nav.equal_keeper_tab m_rt_jump.fleet.keeper_dive_tab
                     Nav.Keeper_trace
                && Option.equal String.equal (Model.selected_keeper_name m_rt_jump)
                     (Some "beta")
                && Keeper_context_store.equal_trace_section ks_beta.trace_section
                     Keeper_context_store.Trace_runtime
                && List.exists
                     (function
                       | Cmd.Http_get
                           {
                             req = Cmd.Get_keeper_runtime_trace { keeper = "beta"; _ };
                             _;
                           } ->
                           true
                       | _ -> false)
                     (Cmd.flatten cmds_rt_jump));
              let m_rt_ret, _ = step_k m_rt_jump (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc after Infra -> Trace_runtime jump returns to Infra > Activity_logs"
                true
                (Nav.equal_workspace m_rt_ret.nav.workspace Nav.Infra
                && Nav.equal_infra_tab m_rt_ret.infra.active_tab
                     Nav.Infra_activity_logs);
              (* 3. Keepers > Work & Sandbox: [p] probes sandbox, [o] jumps to Infra > Sandboxes, Esc returns *)
              let m_wsb =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Keepers; pane_index = 1 };
                  fleet =
                    Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox
                      base.fleet;
                }
              in
              let _, cmds_probe = step_k m_wsb (char_key "p") in
              Alcotest.(check bool)
                "[p] on Keepers > Work & Sandbox emits Post_sandbox_probe for alpha"
                true
                (List.exists
                   (function
                     | Cmd.Http_post
                         { req = Cmd.Post_sandbox_probe (`Keeper "alpha"); _ } ->
                         true
                     | _ -> false)
                   (Cmd.flatten cmds_probe));
              let m_sbox_jump, _ = step_k m_wsb (char_key "o") in
              Alcotest.(check bool)
                "[o] on Keepers > Work & Sandbox jumps to Infra > Sandboxes" true
                (Nav.equal_workspace m_sbox_jump.nav.workspace Nav.Infra
                && Nav.equal_infra_tab m_sbox_jump.infra.active_tab
                     Nav.Infra_sandboxes);
              let m_sbox_ret, _ = step_k m_sbox_jump (key Keymap.Input.Escape) in
              Alcotest.(check bool)
                "Esc after [o] returns to Keepers > Work & Sandbox" true
                (Nav.equal_workspace m_sbox_ret.nav.workspace Nav.Keepers
                && Nav.equal_keeper_tab m_sbox_ret.fleet.keeper_dive_tab
                     Nav.Keeper_work_sandbox))
      ; Alcotest.test_case
            "Infra_sandboxes [e] opens keeper Sandbox settings and [S] opens runtime SSH pools settings"
            `Quick
            (fun () ->
              let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:36 ~lang:Say.Lang_en () in
              let step_k m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
              let infra_with_alpha =
                Infra_store.apply_sandboxes ~observed_at:t0
                  (Tui_sandbox_fixture.fleet [ "alpha" ])
                  (Infra_store.set_tab Nav.Infra_sandboxes base.infra)
              in
              let m_sb =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
                  infra = infra_with_alpha;
                  config = Config_store.set_search_query "stale-filter" base.config;
                }
              in
              let m_e, cmds_e = step_k m_sb (char_key "e") in
              Alcotest.(check bool)
                "[e] on Infra_sandboxes opens Settings_sandbox_ssh for selected keeper, clears search_query, and fetches keeper schema"
                true
                (Option.equal Nav.equal_overlay m_e.nav.overlay
                   (Some (Nav.Settings Nav.Settings_sandbox_ssh))
                 && Nav.equal_settings_tab m_e.config.active_tab
                      Nav.Settings_sandbox_ssh
                 && String.equal m_e.config.search_query ""
                 && (match m_e.config.target with
                    | Wire_config.Target_keeper "alpha" -> true
                    | Wire_config.Target_keeper _
                    | Wire_config.Target_runtime
                    | Wire_config.Target_keeper_create ->
                        false)
                 && List.exists
                      (function
                        | Cmd.Http_get
                            {
                              req =
                                Cmd.Get_config_schema
                                  (Wire_config.Target_keeper "alpha");
                              _;
                            } ->
                            true
                        | _ -> false)
                      (Cmd.flatten cmds_e));
              Alcotest.(check bool)
                "[e] the keeper schema waits on the read it sent" true
                (Observed.is_loading m_e.config.schema);
              let m_s, cmds_s = step_k m_sb (char_key "S") in
              Alcotest.(check bool)
                "[S] on Infra_sandboxes opens Settings_sandbox_ssh for Target_runtime, clears search_query, and fetches runtime schema"
                true
                (Option.equal Nav.equal_overlay m_s.nav.overlay
                   (Some (Nav.Settings Nav.Settings_sandbox_ssh))
                 && Nav.equal_settings_tab m_s.config.active_tab
                      Nav.Settings_sandbox_ssh
                 && String.equal m_s.config.search_query ""
                 && (match m_s.config.target with
                    | Wire_config.Target_runtime -> true
                    | Wire_config.Target_keeper _
                    | Wire_config.Target_keeper_create ->
                        false)
                 && List.exists
                      (function
                        | Cmd.Http_get
                            {
                              req =
                                Cmd.Get_config_schema Wire_config.Target_runtime;
                              _;
                            } ->
                            true
                        | _ -> false)
                      (Cmd.flatten cmds_s));
              Alcotest.(check bool)
                "[S] the runtime schema waits on the read it sent" true
                (Observed.is_loading m_s.config.schema);
              let m_sb_sidebar =
                { m_sb with nav = { m_sb.nav with sidebar_focused = true } }
              in
              let m_sb_side_e, _ = step_k m_sb_sidebar (char_key "e") in
              Alcotest.(check bool)
                "[e] while sidebar is focused does not open Settings_sandbox_ssh"
                true
                (Option.is_none m_sb_side_e.nav.overlay);
              let m_sb_empty =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
                  infra = Infra_store.set_tab Nav.Infra_sandboxes base.infra;
                }
              in
              let m_e_empty, _ = step_k m_sb_empty (char_key "e") in
              Alcotest.(check bool)
                "[e] on empty Infra_sandboxes falls back to Target_runtime Settings_sandbox_ssh"
                true
                (Option.equal Nav.equal_overlay m_e_empty.nav.overlay
                   (Some (Nav.Settings Nav.Settings_sandbox_ssh))
                 &&
                 match m_e_empty.config.target with
                 | Wire_config.Target_runtime -> true
                 | Wire_config.Target_keeper _
                 | Wire_config.Target_keeper_create ->
                     false);
              let m_sb_filtered =
                {
                  m_sb with
                  fleet = { m_sb.fleet with filter_query = "unrelated-filter" };
                }
              in
              let m_o, _ = step_k m_sb_filtered (char_key "o") in
              Alcotest.(check bool)
                "[o] on Infra_sandboxes uses jump_to_keeper (clears conflicting filter, syncs drafts, opens Work & Sandbox)"
                true
                (Nav.equal_workspace m_o.nav.workspace Nav.Keepers
                 && Nav.equal_keeper_tab m_o.fleet.keeper_dive_tab
                      Nav.Keeper_work_sandbox
                 && String.equal m_o.fleet.filter_query ""
                 && Option.equal String.equal m_o.fleet.selected_keeper
                      (Some "alpha")
                 && Option.equal String.equal m_o.drafts.active_keeper
                      (Some "alpha"));
              let m_kws =
                {
                  m_o with
                  config = Config_store.set_search_query "old" m_o.config;
                }
              in
              let m_kws_e, _ = step_k m_kws (char_key "e") in
              Alcotest.(check bool)
                "[e] on Keepers > Work & Sandbox opens Settings_sandbox_ssh for selected keeper"
                true
                (Option.equal Nav.equal_overlay m_kws_e.nav.overlay
                   (Some (Nav.Settings Nav.Settings_sandbox_ssh))
                 && String.equal m_kws_e.config.search_query ""
                 &&
                 match m_kws_e.config.target with
                 | Wire_config.Target_keeper "alpha" -> true
                 | Wire_config.Target_keeper _
                 | Wire_config.Target_runtime
                 | Wire_config.Target_keeper_create ->
                     false);
              let m_rt_c =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Runtime; pane_index = 0 };
                  runtime =
                    Runtime_state.set_tab Nav.Runtime_connectors base.runtime;
                }
              in
              let m_rt_ce, _ = step_k m_rt_c (char_key "e") in
              Alcotest.(check bool)
                "[e] on Runtime > Connectors opens Settings_voice_integrations"
                true
                (Option.equal Nav.equal_overlay m_rt_ce.nav.overlay
                   (Some (Nav.Settings Nav.Settings_voice_integrations)));
              let m_wk_c =
                {
                  base with
                  nav = { base.nav with workspace = Nav.Work; pane_index = 0 };
                  work = Work_store.set_tab Nav.Work_candle_scorecard base.work;
                }
              in
              let m_wk_ce, _ = step_k m_wk_c (char_key "e") in
              Alcotest.(check bool)
                "[e] on Work > Candle Scorecard opens Settings_board_memory_candle"
                true
                (Option.equal Nav.equal_overlay m_wk_ce.nav.overlay
                   (Some (Nav.Settings Nav.Settings_board_memory_candle))))
      ; Alcotest.test_case
            "Terminal_focus blur dims visual focus while preserving logical focus & restores cleanly"
            `Quick (fun () ->
              let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
              let m0 =
                {
                  m0 with
                  nav = { m0.nav with workspace = Nav.Work; pane_index = 1 };
                }
              in
              Alcotest.(check bool) "initial terminal_focused is true" true
                m0.terminal_focused;
              Alcotest.(check bool) "focused pane 1 active before blur" true
                (Pane_focus.pane_focused m0 1);
              Alcotest.(check bool) "detail_pane_focused active before blur" true
                (Pane_focus.detail_pane_focused ~detail_index:1 m0);
              let m_blur, _ =
                Update.step ~now:t0 m0 (Msg.Terminal_focus false)
              in
              Alcotest.(check bool) "terminal_focused becomes false on Focus_out"
                false m_blur.terminal_focused;
              Alcotest.(check bool) "body_has_focus false while terminal blurred"
                false (Pane_focus.body_has_focus m_blur);
              Alcotest.(check bool) "pane_focused false while terminal blurred"
                false (Pane_focus.pane_focused m_blur 1);
              Alcotest.(check bool)
                "detail_pane_focused false while terminal blurred" false
                (Pane_focus.detail_pane_focused ~detail_index:1 m_blur);
              Alcotest.(check int)
                "logical pane_index preserved during terminal blur" 1
                m_blur.nav.pane_index;
              let m_refocus, _ =
                Update.step ~now:t1 m_blur (Msg.Terminal_focus true)
              in
              Alcotest.(check bool) "terminal_focused restored on Focus_in" true
                m_refocus.terminal_focused;
              Alcotest.(check bool) "pane_focused restored identically" true
                (Pane_focus.pane_focused m_refocus 1);
              Alcotest.(check bool) "detail_pane_focused restored identically"
                true (Pane_focus.detail_pane_focused ~detail_index:1 m_refocus);
              (* Composer & sidebar logical focus survive blur/refocus without losing text *)
              let m_comp =
                {
                  m0 with
                  drafts =
                    m0.drafts
                    |> Drafts.set_focus true
                    |> Drafts.set_current_text_and_cursor ~text:"keep me"
                         ~cursor:7;
                }
              in
              let m_comp_blur, _ =
                Update.step ~now:t0 m_comp (Msg.Terminal_focus false)
              in
              Alcotest.(check bool)
                "logical composer focus preserved during blur" true
                (Drafts.is_focused m_comp_blur.drafts);
              Alcotest.(check string) "composer draft text preserved during blur"
                "keep me" (Drafts.current_draft m_comp_blur.drafts).text;
              Alcotest.(check int) "composer cursor preserved during blur"
                7 (Drafts.current_draft m_comp_blur.drafts).cursor;
              let m_comp_back, _ =
                Update.step ~now:t1 m_comp_blur (Msg.Terminal_focus true)
              in
              Alcotest.(check bool) "composer still focused on refocus" true
                (Drafts.is_focused m_comp_back.drafts);
              let m_side =
                { m0 with nav = { m0.nav with sidebar_focused = true } }
              in
              let m_side_blur, _ =
                Update.step ~now:t0 m_side (Msg.Terminal_focus false)
              in
              Alcotest.(check bool) "logical sidebar_focused preserved on blur"
                true m_side_blur.nav.sidebar_focused)
      ; Alcotest.test_case
            "Keeper_banner.keeper_hero_height SSOT & Infra_repos_changes split PR scroll parity"
            `Quick (fun () ->
              (* 1. Keeper_banner.keeper_hero_height thresholds & tab matrix *)
              List.iter
                (fun tab ->
                  Alcotest.(check int) "no keeper -> 0 (embedded)" 0
                    (Keeper_banner.keeper_hero_height ~embedded:true ~tab
                       ~has_keeper:false ~inner_h:30);
                  Alcotest.(check int) "no keeper -> 0 (zoomed)" 0
                    (Keeper_banner.keeper_hero_height ~embedded:false ~tab
                       ~has_keeper:false ~inner_h:30);
                  Alcotest.(check int) "embedded inner_h=9 -> 0" 0
                    (Keeper_banner.keeper_hero_height ~embedded:true ~tab
                       ~has_keeper:true ~inner_h:9);
                  let expected_embedded_10 =
                    match tab with
                    | Nav.Keeper_chat | Nav.Keeper_memory -> 0
                    | Nav.Keeper_trace
                    | Nav.Keeper_work_sandbox
                    | Nav.Keeper_config
                    | Nav.Keeper_identity ->
                        1
                  in
                  Alcotest.(check int) "embedded inner_h=10 matches tab"
                    expected_embedded_10
                    (Keeper_banner.keeper_hero_height ~embedded:true ~tab
                       ~has_keeper:true ~inner_h:10);
                  let expected_zoomed_22 =
                    match tab with
                    | Nav.Keeper_chat | Nav.Keeper_memory -> 0
                    | Nav.Keeper_trace
                    | Nav.Keeper_work_sandbox
                    | Nav.Keeper_config
                    | Nav.Keeper_identity ->
                        5
                  in
                  Alcotest.(check int) "zoomed inner_h=21 -> 0" 0
                    (Keeper_banner.keeper_hero_height ~embedded:false ~tab
                       ~has_keeper:true ~inner_h:21);
                  Alcotest.(check int) "zoomed inner_h=22 matches tab"
                    expected_zoomed_22
                    (Keeper_banner.keeper_hero_height ~embedded:false ~tab
                       ~has_keeper:true ~inner_h:22))
                Nav.all_keeper_tabs;
              (* 2. Chat_transcript.keeper_content_rect_size consumes hero SSOT *)
              let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
              let fleet =
                m0.fleet
                |> Fleet_roster.apply_keepers ~observed_at:t0
                     [ sample_keeper "alpha" ]
                |> Fleet_roster.select_keeper "alpha"
              in
              let zoomed_h_for tab =
                let m =
                  {
                    m0 with
                    fleet = Fleet_roster.set_keeper_dive_tab tab fleet;
                    nav = { m0.nav with workspace = Nav.Keepers; zoomed = true };
                  }
                in
                snd (Chat_transcript.keeper_content_rect_size ~embedded:false ~model:m)
              in
              let h_chat = zoomed_h_for Nav.Keeper_chat in
              let h_mem = zoomed_h_for Nav.Keeper_memory in
              let h_work = zoomed_h_for Nav.Keeper_work_sandbox in
              let h_trace = zoomed_h_for Nav.Keeper_trace in
              let h_cfg = zoomed_h_for Nav.Keeper_config in
              let h_id = zoomed_h_for Nav.Keeper_identity in
              Alcotest.(check int) "zoomed Keeper_memory matches Keeper_chat height"
                h_chat h_mem;
              Alcotest.(check int)
                "zoomed Keeper_work_sandbox deducts 5-row hero" (h_chat - 5)
                h_work;
              Alcotest.(check int) "zoomed Keeper_trace deducts 5-row hero"
                (h_chat - 5) h_trace;
              Alcotest.(check int) "zoomed Keeper_config deducts 5-row hero"
                (h_chat - 5) h_cfg;
              Alcotest.(check int) "zoomed Keeper_identity deducts 5-row hero"
                (h_chat - 5) h_id;
              (* 3. Infra_repos_changes collapsed PR row height in split vs zoomed *)
              let repo : Wire_infra.repository =
                {
                  id = "repo-1";
                  name = "masc";
                  codebase = None;
                  url = "https://example.com/masc";
                  default_branch = "main";
                  resolved_local_path = "/tmp/masc";
                  status = Wire_infra.Repo_active;
                  auto_sync = true;
                  keepers = [ "alpha" ];
                }
              in
              let act : Wire_infra.repository_activity =
                {
                  window_hours = 24.0;
                  changes =
                    [
                      {
                        path = "a.ml";
                        keeper = "alpha";
                        change =
                          Wire_infra.Change_write
                            {
                              content =
                                String.concat "\n"
                                  (List.init 80 (fun i ->
                                       Printf.sprintf "line %d" i));
                            };
                        line_evidence = None;
                        succeeded = true;
                      };
                    ];
                  incomplete = 0;
                  unattributed = 0;
                }
              in
              let mk_pr n : Wire_infra.repository_pull_row =
                {
                  repo_slug = "jeong-sik/masc";
                  number = n;
                  draft = false;
                  checks = "passing";
                  review = "approved";
                  mergeable = "mergeable";
                  author = Some "jeong-sik";
                  keeper = None;
                  title = Some (Printf.sprintf "PR %d" n);
                  head_review = "reviewed_on_head";
                }
              in
              let mk_pulls_snap prs : Wire_infra.repository_pulls_snapshot =
                {
                  reader_state = "ready";
                  reader_detail = None;
                  repositories_error = None;
                  entries =
                    [
                      {
                        repository_id = repo.id;
                        slug = Some "jeong-sik/masc";
                        state = "read";
                        undecodable = 0;
                        failure_summary = None;
                        pulls = prs;
                      };
                    ];
                }
              in
              let end_diff_offset ~zoomed prs =
                let m_infra =
                  {
                    m0 with
                    nav =
                      {
                        m0.nav with
                        workspace = Nav.Infra;
                        pane_index = 2;
                        zoomed;
                      };
                    infra =
                      m0.infra
                      |> Infra_store.set_tab Nav.Infra_repos_changes
                      |> Infra_store.apply_repositories ~observed_at:t0 [ repo ]
                      |> Infra_store.apply_repo_activity ~repo_id:repo.id
                           ~observed_at:t0 act
                      |> Infra_store.apply_repository_pulls ~observed_at:t0
                           (mk_pulls_snap prs);
                  }
                in
                let m_end, _ =
                  Update.step ~now:t0 m_infra (Msg.Key_event (key Keymap.Input.End))
                in
                m_end.infra.diff_scroll_offset
              in
              let split_0 = end_diff_offset ~zoomed:false [] in
              let split_1 = end_diff_offset ~zoomed:false [ mk_pr 1 ] in
              let split_4 =
                end_diff_offset ~zoomed:false
                  [ mk_pr 1; mk_pr 2; mk_pr 3; mk_pr 4 ]
              in
              Alcotest.(check int)
                "split view collapses 1 PR to 1 row (same End scroll as 0 PRs)"
                split_0 split_1;
              Alcotest.(check int)
                "split view collapses 4 PRs to 1 row (same End scroll as 0 PRs)"
                split_0 split_4;
              let zoomed_0 = end_diff_offset ~zoomed:true [] in
              let zoomed_4 =
                end_diff_offset ~zoomed:true
                  [ mk_pr 1; mk_pr 2; mk_pr 3; mk_pr 4 ]
              in
              Alcotest.(check int)
                "zoomed view expands 4 PRs (+4 rows over 0-PR header)"
                (zoomed_0 + 4) zoomed_4)
      ; Alcotest.test_case
            "TUI tool expand: Space+Ctrl+O parity, bounded /tool-result hydration & multi-page pagination"
            `Quick
            (fun () ->
              let keeper = "alpha-1" in
              let tool_result_gets cmds =
                List.filter_map
                  (function
                    | Cmd.Http_get
                        {
                          req =
                            Cmd.Get_keeper_tool_result
                              { keeper = k; execution_id; offset; max_bytes; source_id };
                          _;
                        } ->
                        Some (k, execution_id, offset, max_bytes, source_id)
                    | _ -> None)
                  (Cmd.flatten cmds)
              in
              let m0 =
                let base = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:36 () in
                {
                  base with
                  fleet =
                    Fleet_roster.apply_keepers ~observed_at:t0
                      [ sample_keeper keeper; sample_keeper "beta-2" ]
                      base.fleet
                    |> Fleet_roster.select_keeper keeper;
                  nav =
                    {
                      base.nav with
                      workspace = Nav.Keepers;
                      zoomed = true;
                      pane_index = 0;
                    };
                }
              in
              (* 1. Space + Ctrl+O non-deadlock parity + mode toasts *)
              let m_sp, _ = Update.step ~now:t0 m0 (Msg.Key_event (char_key " ")) in
              Alcotest.(check bool) "Space expands chat_tools_mode to Tools_full" true
                (Slash.equal_tools_mode (Chat_tool_groups.tools_mode m_sp)
                   Slash.Tools_full);
              Alcotest.(check bool) "Space sets chat_turn_details_expanded=true" true
                m_sp.fleet.chat_turn_details_expanded;
              Alcotest.(check bool) "Space emits tools mode toast" true
                (Option.is_some m_sp.toast);
              let m_co, _ =
                Update.step ~now:t1 m_sp (Msg.Key_event (char_key ~ctrl:true "o"))
              in
              Alcotest.(check bool)
                "Ctrl+O after Space never deadlocks (cycles to Tools_compact)"
                true
                (Slash.equal_tools_mode (Chat_tool_groups.tools_mode m_co)
                   Slash.Tools_compact);
              Alcotest.(check bool)
                "Ctrl+O to Tools_compact clears chat_turn_details_expanded"
                false m_co.fleet.chat_turn_details_expanded;
              let m_sp2, _ = Update.step ~now:t1 m_co (Msg.Key_event (char_key " ")) in
              let m_slash_cmp, _ =
                Update.execute_slash ~now:t1 m_sp2
                  (Slash.Tools (Some Slash.Tools_compact))
              in
              Alcotest.(check bool)
                "/tools compact after Space returns to Tools_compact" true
                (Slash.equal_tools_mode (Chat_tool_groups.tools_mode m_slash_cmp)
                   Slash.Tools_compact
                 && not m_slash_cmp.fleet.chat_turn_details_expanded);
              let m_res_mode, _ =
                Update.step ~now:t1 m_slash_cmp
                  (Msg.Key_event (char_key ~ctrl:true "o"))
              in
              Alcotest.(check bool) "Ctrl+O compact -> results" true
                (Slash.equal_tools_mode (Chat_tool_groups.tools_mode m_res_mode)
                   Slash.Tools_results);
              let m_sp_collapse, _ =
                Update.step ~now:t1 m_res_mode (Msg.Key_event (char_key " "))
              in
              Alcotest.(check bool) "Space from Tools_results collapses to Tools_compact"
                true
                (Slash.equal_tools_mode (Chat_tool_groups.tools_mode m_sp_collapse)
                   Slash.Tools_compact);
              (* 2. Bounded on-demand /tool-result hydration (max 6 most recent) + in-flight & keeper guards *)
              let mk_tool_msg idx : Wire_chat_history.chat_message =
                {
                  id = Printf.sprintf "tm-%d" idx;
                  role = Wire_chat_history.Role_tool;
                  content = Printf.sprintf {|{"idx":%d}|} idx;
                  ts_unix = 1_700_000_000.0 +. float_of_int idx;
                  turn_ref = Some (Printf.sprintf "tr-%d" idx);
                  model_used = None;
                  tool_call_id = Some (Printf.sprintf "tc-%d" idx);
                  tool_call_name = Some "bash";
                  execution_id = Some (Printf.sprintf "ex-%d" idx);
                  provenance = None;
                  failure_kind = None;
                  thinking = None;
                  retained_images = [];
                  tool_meta = None;
                  trace_tools = [];
                }
              in
              let asst_trace_msg : Wire_chat_history.chat_message =
                {
                  id = "asst-trace-8";
                  role = Wire_chat_history.Role_assistant;
                  content = "Summary";
                  ts_unix = 1_700_000_020.0;
                  turn_ref = Some "tr-8";
                  model_used = None;
                  tool_call_id = None;
                  tool_call_name = None;
                  execution_id = None;
                  provenance = None;
                  failure_kind = None;
                  thinking = None;
                  retained_images = [];
                  tool_meta = None;
                  trace_tools =
                    [
                      {
                        name = "read_file";
                        tool_call_id = Some "tc-8";
                        execution_id = Some "ex-8";
                        status = Some Wire_chat_history.Trace_tool_ok;
                        dur = Some "15ms";
                        args = Some {|{"path":"a.ml"}|};
                        result = None;
                      };
                    ];
                }
              in
              let hist_page : Wire_chat_history.chat_history_page =
                {
                  messages = List.init 7 (fun i -> mk_tool_msg (i + 1)) @ [ asst_trace_msg ];
                  has_more = false;
                  next_cursor = None;
                }
              in
              let m_hist_compact, cmds_hist_compact =
                Update.step ~now:t0 m0
                  (Msg.Http_reply
                     {
                       epoch = m0.epoch;
                       reply =
                         Msg.Reply_chat_history { keeper; result = Ok hist_page };
                     })
              in
              Alcotest.(check int) "compact history load dispatches 0 tool-result fetches"
                0 (List.length (tool_result_gets cmds_hist_compact));
              let m_exp1, cmds_exp1 =
                Update.step ~now:t1 m_hist_compact
                  (Msg.Key_event (char_key ~ctrl:true "o"))
              in
              let gets1 = tool_result_gets cmds_exp1 in
              Alcotest.(check int) "expanding caps on-demand fetches at 6 most recent"
                6 (List.length gets1);
              Alcotest.(check (list string))
                "fetches prioritize newest 6 execution_ids (ex-8..ex-3)"
                [ "ex-8"; "ex-7"; "ex-6"; "ex-5"; "ex-4"; "ex-3" ]
                (List.map (fun (_, eid, _, _, _) -> eid) gets1);
              (* Re-delivering history while inflight emits 0 duplicate fetches for ex-8..ex-3,
                 and picks up remaining uncached ex-2, ex-1 only (2 fetches). *)
              let m_hist_again, cmds_hist_again =
                Update.step ~now:t1 m_exp1
                  (Msg.Http_reply
                     {
                       epoch = m_exp1.epoch;
                       reply =
                         Msg.Reply_chat_history { keeper; result = Ok hist_page };
                     })
              in
              let gets_again = tool_result_gets cmds_hist_again in
              Alcotest.(check (list string))
                "in-flight guard skips ex-8..ex-3 and only fetches remaining ex-2, ex-1"
                [ "ex-2"; "ex-1" ]
                (List.map (fun (_, eid, _, _, _) -> eid) gets_again);
              (* History reply for another keeper while viewing alpha-1 dispatches 0 fetches *)
              let _, cmds_other =
                Update.step ~now:t1 m_hist_again
                  (Msg.Http_reply
                     {
                       epoch = m_hist_again.epoch;
                       reply =
                         Msg.Reply_chat_history
                           { keeper = "beta-2"; result = Ok hist_page };
                     })
              in
              Alcotest.(check int) "keeper switch guard skips inactive keeper history" 0
                (List.length (tool_result_gets cmds_other));
              (* Hydrate ex-8 with eof=false, then cycle Tools_results -> Tools_full to fetch page 1 *)
              let m_ex8_p0, _ =
                Update.step ~now:t1 m_hist_again
                  (Msg.Http_reply
                     {
                       epoch = m_hist_again.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "ex-8";
                             result =
                               Ok
                                 (Wire_keeper_tool_calls.Tool_result_page
                                    {
                                      keeper;
                                      execution_id = "ex-8";
                                      source_id = "src-ex8";
                                      body_sha256 = "sha0";
                                      recorded_bytes = 32000;
                                      is_error = false;
                                      offset = 0;
                                      next_offset = 16384;
                                      total_bytes = 32000;
                                      eof = false;
                                      content = "PAGE0\n";
                                      encoding = "utf-8";
                                    });
                           };
                     })
              in
              let m_full_cont, cmds_full_cont =
                Update.step ~now:t1 m_ex8_p0
                  (Msg.Key_event (char_key ~ctrl:true "o"))
              in
              Alcotest.(check bool)
                "Tools_results -> Tools_full dispatches continuation page for eof=false ex-8"
                true
                (List.exists
                   (function
                     | k, "ex-8", Some 16384, Some 16384, Some "src-ex8"
                       when String.equal k keeper ->
                         true
                     | _ -> false)
                   (tool_result_gets cmds_full_cont));
              (* Live KEEPER_TOOL_RESULT_READY while expanded dispatches /tool-result *)
              let m_stream =
                {
                  m_full_cont with
                  fleet =
                    Fleet_chat_stream.start_chat_stream ~keeper ~request_id:"req-live-9"
                      m_full_cont.fleet;
                }
              in
              let m_ready, cmds_ready =
                Update.step ~now:t1 m_stream
                  (Msg.Chat_stream_chunk
                     {
                       epoch = m_stream.epoch;
                       keeper;
                       request_id = "req-live-9";
                       is_btw = false;
                       position = None;
                       chunk =
                         Wire_chat_stream.Chunk_tool_end
                           {
                             operation_id = Some "op-live-9";
                             tool_use_id = "scope-1-block-0";
                             tool_name = Some "bash";
                             execution_id = Some "ex-live-9";
                             ok = None;
                             output_preview = None;
                           };
                     })
              in
              Alcotest.(check bool)
                "live Chunk_tool_end with execution_id while expanded fetches /tool-result"
                true
                (List.exists
                   (function
                     | k, "ex-live-9", Some 0, Some 16384, None
                       when String.equal k keeper ->
                         true
                     | _ -> false)
                   (tool_result_gets cmds_ready));
              let live_buf =
                Fleet_state.String_map.find keeper m_ready.fleet.chat_streams
              in
              Alcotest.(check (option string))
                "active_tool_call retains execution_id" (Some "ex-live-9")
                (List.hd live_buf.tools).execution_id;
              (* 3. Multi-page pagination in Keeper_tool_calls via [Enter] + [Space] & 32-entry LRU *)
              let call_entry : Wire_keeper_tool_calls.tool_call_entry =
                {
                  ts_unix = 1_700_000_050.0;
                  tool = "bash";
                  execution_id = Some "exec-big";
                  tool_use_id = Some "tu-big";
                  turn_kind = Some "direct";
                  duration_ms = Some 80.0;
                  outcome = Wire_keeper_tool_calls.Succeeded;
                  failure_class = None;
                  execution_mode = None;
                  batch_index = None;
                  batch_size = None;
                  definition_source = Some "core";
                  input = `Assoc [ ("cmd", `String "cat big.log") ];
                  output = "truncated";
                  original_bytes = Some 40000;
                  truncated_to = Some 1024;
                  file_target = None;
                }
              in
              let m_tc0 =
                let kc =
                  Keeper_context_store.apply_tool_calls ~observed_at:t0 ~keeper
                    {
                      keeper;
                      count = 1;
                      health = None;
                      stale_reason = None;
                      entries = [ call_entry ];
                    }
                    Keeper_context_store.empty
                  |> Keeper_context_store.set_trace_section ~keeper
                       Keeper_context_store.Trace_tool_calls
                in
                {
                  m0 with
                  fleet =
                    Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace m0.fleet;
                  keeper_context = kc;
                }
              in
              let m_tc1, cmds_tc1 =
                Update.step ~now:t0 m_tc0 (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check (list string)) "Enter fetches page 0" [ "exec-big" ]
                (List.map (fun (_, eid, _, _, _) -> eid) (tool_result_gets cmds_tc1));
              (* Space while inflight does not duplicate *)
              let _, cmds_tc_dup =
                Update.step ~now:t0 m_tc1 (Msg.Key_event (char_key " "))
              in
              Alcotest.(check int) "Space while inflight emits 0 duplicate fetches" 0
                (List.length (tool_result_gets cmds_tc_dup));
              (* Deliver page 0 *)
              let m_tc2, _ =
                Update.step ~now:t1 m_tc1
                  (Msg.Http_reply
                     {
                       epoch = m_tc1.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Ok
                                 (Wire_keeper_tool_calls.Tool_result_page
                                    {
                                      keeper;
                                      execution_id = "exec-big";
                                      source_id = "src-big";
                                      body_sha256 = "sha-b";
                                      recorded_bytes = 40000;
                                      is_error = false;
                                      offset = 0;
                                      next_offset = 16384;
                                      total_bytes = 40000;
                                      eof = false;
                                      content = "PART0\n";
                                      encoding = "utf-8";
                                    });
                           };
                     })
              in
              (* Space now requests page 1 with offset=16384 and source_id="src-big" *)
              let m_tc3, cmds_tc3 =
                Update.step ~now:t1 m_tc2 (Msg.Key_event (char_key " "))
              in
              Alcotest.(check bool)
                "Space fetches continuation page (offset=16384, source_id=src-big)"
                true
                (match tool_result_gets cmds_tc3 with
                | [ (k, "exec-big", Some 16384, Some 16384, Some "src-big") ] ->
                    String.equal k keeper
                | _ -> false);
              (* Mismatched source_id slice does not corrupt page 0 *)
              let m_tc_bad, _ =
                Update.step ~now:t1 m_tc3
                  (Msg.Http_reply
                     {
                       epoch = m_tc3.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Ok
                                 (Wire_keeper_tool_calls.Tool_result_page
                                    {
                                      keeper;
                                      execution_id = "exec-big";
                                      source_id = "src-stale";
                                      body_sha256 = "sha-x";
                                      recorded_bytes = 40000;
                                      is_error = false;
                                      offset = 16384;
                                      next_offset = 40000;
                                      total_bytes = 40000;
                                      eof = true;
                                      content = "WRONG\n";
                                      encoding = "utf-8";
                                    });
                           };
                     })
              in
              (* Valid page 1 appends cleanly *)
              let m_tc4, _ =
                Update.step ~now:t1 m_tc_bad
                  (Msg.Http_reply
                     {
                       epoch = m_tc_bad.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Ok
                                 (Wire_keeper_tool_calls.Tool_result_page
                                    {
                                      keeper;
                                      execution_id = "exec-big";
                                      source_id = "src-big";
                                      body_sha256 = "sha-b";
                                      recorded_bytes = 40000;
                                      is_error = false;
                                      offset = 16384;
                                      next_offset = 40000;
                                      total_bytes = 40000;
                                      eof = true;
                                      content = "PART1\n";
                                      encoding = "utf-8";
                                    });
                           };
                     })
              in
              let ks_final =
                Keeper_context_store.get_keeper ~keeper m_tc4.keeper_context
              in
              (match Keeper_context_store.tool_result_for_selected_call ks_final with
              | Some
                  (Wire_keeper_tool_calls.Tool_result_page
                     { offset = 0; next_offset = 40000; eof = true; content; _ }) ->
                  Alcotest.(check string) "multi-page content accumulated cleanly"
                    "PART0\nPART1\n" content
              | _ -> Alcotest.fail "expected accumulated eof=true Tool_result_page");
              (* A result that may be old is read from its first page again. *)
              let first_again =
                Keeper_context_store.tool_result_for_selected_call
                  (Keeper_context_store.get_keeper ~keeper m_tc2.keeper_context)
              in
              (match
                 Option.map
                   (fun first ->
                     Keeper_context_store.mark_stale_all m_tc4.keeper_context
                     |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                          ~execution_id:"exec-big" first
                     |> Keeper_context_store.get_keeper ~keeper
                     |> Keeper_context_store.tool_result_for_execution
                          ~execution_id:"exec-big")
                   first_again
               with
              | Some
                  (Observed.Value
                     { data = Wire_keeper_tool_calls.Tool_result_page { content; _ };
                       freshness = Observed.Fresh; _ }) ->
                  Alcotest.(check string) "the pages read past it stay"
                    "PART0\nPART1\n" content
              | _ -> Alcotest.fail "expected the whole result, fresh again");
              (* Bounded 32-entry LRU eviction *)
              let kc_lru =
                List.init 35 (fun i -> Printf.sprintf "lru-%02d" i)
                |> List.fold_left
                     (fun acc eid ->
                       Keeper_context_store.apply_tool_result ~observed_at:t1
                         ~keeper ~execution_id:eid
                         Wire_keeper_tool_calls.Tool_result_pending acc)
                     Keeper_context_store.empty
              in
              let ks_lru = Keeper_context_store.get_keeper ~keeper kc_lru in
              Alcotest.(check int) "LRU cache capped at 32 entries" 32
                (Keeper_context_store.String_map.cardinal ks_lru.tool_results);
              Alcotest.(check bool) "oldest entry lru-00 evicted" false
                (Keeper_context_store.String_map.mem "lru-00" ks_lru.tool_results);
              Alcotest.(check bool) "newest entry lru-34 retained" true
                (Keeper_context_store.String_map.mem "lru-34" ks_lru.tool_results);

              (* P1-1: Epoch advance (clear_epoch_logins / Server_start_result Ok) clears tool_result_inflight *)
              let m_inflight =
                {
                  m_tc1 with
                  keeper_context =
                    Keeper_context_store.mark_tool_result_inflight ~keeper
                      ~execution_id:"exec-epoch-1" m_tc1.keeper_context;
                }
              in
              Alcotest.(check bool) "inflight set populated before epoch advance" true
                (Keeper_context_store.is_tool_result_inflight
                   ~execution_id:"exec-epoch-1"
                   (Keeper_context_store.get_keeper ~keeper m_inflight.keeper_context));
              let m_new_epoch, _ =
                Update.step ~now:t1 m_inflight (Msg.Server_start_result (Ok ()))
              in
              Alcotest.(check bool) "epoch advance clears tool_result_inflight" false
                (Keeper_context_store.is_tool_result_inflight
                   ~execution_id:"exec-epoch-1"
                   (Keeper_context_store.get_keeper ~keeper m_new_epoch.keeper_context));

              (* P1-2: Orphan offset>0 slice ignored (never stored headless), zero-progress guard,
                       and utf-8 -> base64 / offset=0 base64 handling *)
              let kc_orphan =
                Keeper_context_store.empty
                |> Keeper_context_store.mark_tool_result_inflight ~keeper
                     ~execution_id:"exec-orphan"
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-orphan"
                     (Wire_keeper_tool_calls.Tool_result_page
                        {
                          keeper;
                          execution_id = "exec-orphan";
                          source_id = "src-o";
                          body_sha256 = "sha-o";
                          recorded_bytes = 32768;
                          is_error = false;
                          offset = 16384;
                          next_offset = 32768;
                          total_bytes = 32768;
                          eof = true;
                          content = "HEADLESS_SLICE";
                          encoding = "utf-8";
                        })
              in
              let ks_orphan = Keeper_context_store.get_keeper ~keeper kc_orphan in
              Alcotest.(check bool) "orphan offset>0 slice clears inflight" false
                (Keeper_context_store.is_tool_result_inflight
                   ~execution_id:"exec-orphan" ks_orphan);
              Alcotest.(check bool) "orphan offset>0 slice does not populate cache" false
                (Keeper_context_store.String_map.mem "exec-orphan"
                   ks_orphan.tool_results);

              (* Zero-progress continuation does not duplicate content *)
              let kc_zp0 =
                Keeper_context_store.empty
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-zp"
                     (Wire_keeper_tool_calls.Tool_result_page
                        {
                          keeper;
                          execution_id = "exec-zp";
                          source_id = "src-zp";
                          body_sha256 = "sha-zp";
                          recorded_bytes = 32768;
                          is_error = false;
                          offset = 0;
                          next_offset = 16384;
                          total_bytes = 32768;
                          eof = false;
                          content = "CHUNK0";
                          encoding = "utf-8";
                        })
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-zp"
                     (Wire_keeper_tool_calls.Tool_result_page
                        {
                          keeper;
                          execution_id = "exec-zp";
                          source_id = "src-zp";
                          body_sha256 = "sha-zp";
                          recorded_bytes = 32768;
                          is_error = false;
                          offset = 16384;
                          next_offset = 16384;
                          total_bytes = 32768;
                          eof = false;
                          content = "DUP_SHOULD_NOT_APPEND";
                          encoding = "utf-8";
                        })
              in
              (match
                 Observed.to_option
                   (Keeper_context_store.tool_result_for_execution
                      ~execution_id:"exec-zp"
                      (Keeper_context_store.get_keeper ~keeper kc_zp0))
               with
              | Some (Wire_keeper_tool_calls.Tool_result_page { content; eof; _ }) ->
                  Alcotest.(check string) "zero-progress keeps CHUNK0 without duplicating"
                    "CHUNK0" content;
                  Alcotest.(check bool) "zero-progress keeps eof=false" false eof
              | _ -> Alcotest.fail "expected cached page after zero-progress guard");

              (* Mixed utf-8 -> base64 continuation preserves prior utf-8 + appends marker + keeps honest eof=false while stopping paging *)
              let kc_mixed =
                kc_zp0
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-zp"
                     (Wire_keeper_tool_calls.Tool_result_page
                        {
                          keeper;
                          execution_id = "exec-zp";
                          source_id = "src-zp";
                          body_sha256 = "sha-zp";
                          recorded_bytes = 32768;
                          is_error = false;
                          offset = 16384;
                          next_offset = 24576;
                          total_bytes = 32768;
                          eof = false;
                          content = "AAECAw==";
                          encoding = "base64";
                        })
              in
              let ks_mixed = Keeper_context_store.get_keeper ~keeper kc_mixed in
              (match
                 Observed.to_option
                   (Keeper_context_store.tool_result_for_execution
                      ~execution_id:"exec-zp" ks_mixed)
               with
              | Some
                  (Wire_keeper_tool_calls.Tool_result_page
                     { content; eof; next_offset; encoding; _ }) ->
                  Alcotest.(check string)
                    "utf-8 -> base64 preserves utf-8 and appends binary marker"
                    "CHUNK0\n\n[binary/base64 · 32768B]" content;
                  Alcotest.(check bool)
                    "utf-8 -> base64 preserves honest server eof=false" false eof;
                  Alcotest.(check int)
                    "utf-8 -> base64 preserves server next_offset" 24576 next_offset;
                  Alcotest.(check bool)
                    "utf-8 -> base64 marks encoding as binary" true
                    (Keeper_context_store.is_binary_encoding encoding)
              | _ -> Alcotest.fail "expected mixed utf-8 -> base64 marker page");
              Alcotest.(check bool)
                "utf-8 -> base64 stops paging in Chat (next_tool_result_params = None)"
                true
                (Option.is_none
                   (Keeper_context_store.next_tool_result_params
                      ~allow_next_page:true ~refetch_when_eof:false
                      ~execution_id:"exec-zp" ks_mixed));
              Alcotest.(check bool)
                "utf-8 -> base64 stops paging in Tool Calls (next_tool_result_params = None)"
                true
                (Option.is_none
                   (Keeper_context_store.next_tool_result_params
                      ~allow_non_retryable:true ~allow_next_page:true
                      ~refetch_when_eof:true ~execution_id:"exec-zp" ks_mixed));

              (* Single offset=0 base64 page preserves honest server eof while stopping paging *)
              let kc_b64 =
                Keeper_context_store.empty
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-b64"
                     (Wire_keeper_tool_calls.Tool_result_page
                        {
                          keeper;
                          execution_id = "exec-b64";
                          source_id = "src-b64";
                          body_sha256 = "sha-b64";
                          recorded_bytes = 32768;
                          is_error = false;
                          offset = 0;
                          next_offset = 4096;
                          total_bytes = 32768;
                          eof = false;
                          content = "AAECAw==";
                          encoding = "base64";
                        })
              in
              let ks_b64 = Keeper_context_store.get_keeper ~keeper kc_b64 in
              (match
                 Observed.to_option
                   (Keeper_context_store.tool_result_for_execution
                      ~execution_id:"exec-b64" ks_b64)
               with
              | Some (Wire_keeper_tool_calls.Tool_result_page { content; eof; _ }) ->
                  Alcotest.(check string) "offset=0 base64 displays marker"
                    "[binary/base64 · 32768B]" content;
                  Alcotest.(check bool)
                    "offset=0 base64 preserves honest server eof=false" false eof
              | _ -> Alcotest.fail "expected offset=0 base64 marker page");
              Alcotest.(check bool)
                "offset=0 base64 stops further paging (next_tool_result_params = None)"
                true
                (Option.is_none
                   (Keeper_context_store.next_tool_result_params
                      ~allow_next_page:true ~refetch_when_eof:true
                      ~execution_id:"exec-b64" ks_b64));

              (* P2 continuation failure (offset > 0 non-409): preserves already-loaded page bytes,
                 records Page_continuation_failed, and resumes from next_offset + source_id (NOT offset=0) *)
              let m_cont_503, _ =
                Update.step ~now:t1 m_tc3
                  (Msg.Http_reply
                     {
                       epoch = m_tc3.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Error
                                 (Msg.Http_error
                                    {
                                      status = 503;
                                      body = "upstream temporarily unavailable";
                                      api_error = None;
                                    });
                           };
                     })
              in
              let ks_503 =
                Keeper_context_store.get_keeper ~keeper m_cont_503.keeper_context
              in
              Alcotest.(check bool) "continuation 503 clears inflight" false
                (Keeper_context_store.is_tool_result_inflight
                   ~execution_id:"exec-big" ks_503);
              (match Keeper_context_store.tool_result_for_selected_call ks_503 with
              | Some
                  (Wire_keeper_tool_calls.Tool_result_page
                     { content = "PART0\n"; next_offset = 16384; eof = false; _ })
                ->
                  ()
              | _ ->
                  Alcotest.fail
                    "continuation failure must preserve already-loaded page 0 bytes");
              (match
                 Keeper_context_store.tool_result_page_error
                   ~execution_id:"exec-big" ks_503
               with
              | Some
                  (Keeper_context_store.Page_continuation_failed
                     { retryable = true; _ }) ->
                  ()
              | _ ->
                  Alcotest.fail
                    "continuation 503 must record retryable Page_continuation_failed");
              (match
                 Keeper_context_store.next_tool_result_params
                   ~allow_next_page:true ~refetch_when_eof:false
                   ~execution_id:"exec-big" ks_503
               with
              | Some
                  {
                    offset = 16384;
                    max_bytes = 16384;
                    source_id = Some "src-big";
                  } ->
                  ()
              | _ ->
                  Alcotest.fail
                    "retryable continuation failure must resume at next_offset + source_id");
              (* Pressing Space in Tool Calls retries from next_offset=16384, and succeeding clears the error *)
              let m_retry_503, cmds_retry_503 =
                Update.step ~now:t1 m_cont_503 (Msg.Key_event (char_key " "))
              in
              Alcotest.(check bool)
                "Tool Calls Space retries continuation at offset=16384, source_id=src-big"
                true
                (match tool_result_gets cmds_retry_503 with
                | [ (k, "exec-big", Some 16384, Some 16384, Some "src-big") ] ->
                    String.equal k keeper
                | _ -> false);
              let m_after_retry, _ =
                Update.step ~now:t1 m_retry_503
                  (Msg.Http_reply
                     {
                       epoch = m_retry_503.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Ok
                                 (Wire_keeper_tool_calls.Tool_result_page
                                    {
                                      keeper;
                                      execution_id = "exec-big";
                                      source_id = "src-big";
                                      body_sha256 = "sha-b";
                                      recorded_bytes = 40000;
                                      is_error = false;
                                      offset = 16384;
                                      next_offset = 40000;
                                      total_bytes = 40000;
                                      eof = true;
                                      content = "PART1_RECOVERED\n";
                                      encoding = "utf-8";
                                    });
                           };
                     })
              in
              let ks_after_retry =
                Keeper_context_store.get_keeper ~keeper
                  m_after_retry.keeper_context
              in
              Alcotest.(check bool)
                "successful continuation clears Page_continuation_failed" true
                (Option.is_none
                   (Keeper_context_store.tool_result_page_error
                      ~execution_id:"exec-big" ks_after_retry));
              (match
                 Keeper_context_store.tool_result_for_selected_call ks_after_retry
               with
              | Some (Wire_keeper_tool_calls.Tool_result_page { content; eof = true; _ }) ->
                  Alcotest.(check string) "recovered continuation appends cleanly"
                    "PART0\nPART1_RECOVERED\n" content
              | _ -> Alcotest.fail "expected recovered full Tool_result_page");

              (* Non-retryable continuation failure (HTTP 400): preserves loaded page,
                 blocks Chat auto-hydration (no loop), allows manual Tool Calls retry *)
              let m_cont_400, _ =
                Update.step ~now:t1 m_tc3
                  (Msg.Http_reply
                     {
                       epoch = m_tc3.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Error
                                 (Msg.Http_error
                                    {
                                      status = 400;
                                      body = "bad offset";
                                      api_error = None;
                                    });
                           };
                     })
              in
              let ks_400 =
                Keeper_context_store.get_keeper ~keeper m_cont_400.keeper_context
              in
              Alcotest.(check bool)
                "Chat auto-hydration stops on non-retryable continuation failure"
                true
                (Option.is_none
                   (Keeper_context_store.next_tool_result_params
                      ~allow_next_page:true ~refetch_when_eof:false
                      ~execution_id:"exec-big" ks_400));
              let _, cmds_manual_400 =
                Update.step ~now:t1 m_cont_400
                  (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check bool)
                "Tool Calls manual Enter retries non-retryable continuation at next_offset"
                true
                (match tool_result_gets cmds_manual_400 with
                | [ (k, "exec-big", Some 16384, Some 16384, Some "src-big") ] ->
                    String.equal k keeper
                | _ -> false);

              (* Continuation 404 Not Found: preserves already-loaded page, clears inflight,
                 and records non-retryable Page_continuation_failed ("404 Not Found") *)
              let m_cont_404, _ =
                Update.step ~now:t1 m_tc3
                  (Msg.Http_reply
                     {
                       epoch = m_tc3.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Error
                                 (Msg.Http_error
                                    {
                                      status = 404;
                                      body = "not found";
                                      api_error = None;
                                    });
                           };
                     })
              in
              let ks_cont_404 =
                Keeper_context_store.get_keeper ~keeper
                  m_cont_404.keeper_context
              in
              Alcotest.(check bool) "continuation 404 clears inflight" false
                (Keeper_context_store.is_tool_result_inflight
                   ~execution_id:"exec-big" ks_cont_404);
              (match Keeper_context_store.tool_result_for_selected_call ks_cont_404 with
              | Some
                  (Wire_keeper_tool_calls.Tool_result_page
                     { content = "PART0\n"; next_offset = 16384; eof = false; _ })
                ->
                  ()
              | _ ->
                  Alcotest.fail
                    "continuation 404 must preserve already-loaded page 0 bytes");
              (match
                 Keeper_context_store.tool_result_page_error
                   ~execution_id:"exec-big" ks_cont_404
               with
              | Some
                  (Keeper_context_store.Page_continuation_failed
                     { reason = "404 Not Found"; retryable = false }) ->
                  ()
              | _ ->
                  Alcotest.fail
                    "continuation 404 must record non-retryable Page_continuation_failed (404 Not Found)");
              Alcotest.(check bool)
                "Chat auto-hydration stops on continuation 404" true
                (Option.is_none
                   (Keeper_context_store.next_tool_result_params
                      ~allow_next_page:true ~refetch_when_eof:false
                      ~execution_id:"exec-big" ks_cont_404));

              (* P1-3 / P2: 409 Conflict preserves loaded page content, records Page_source_changed,
                 and resets next fetch to offset=0, source_id=None *)
              let m_409, _ =
                Update.step ~now:t1 m_tc3
                  (Msg.Http_reply
                     {
                       epoch = m_tc3.epoch;
                       reply =
                         Msg.Reply_keeper_tool_result
                           {
                             keeper;
                             execution_id = "exec-big";
                             result =
                               Error
                                 (Msg.Http_error
                                    {
                                      status = 409;
                                      body = "source_id mismatch";
                                      api_error = None;
                                    });
                           };
                     })
              in
              let ks_409 = Keeper_context_store.get_keeper ~keeper m_409.keeper_context in
              Alcotest.(check bool) "409 clears inflight" false
                (Keeper_context_store.is_tool_result_inflight
                   ~execution_id:"exec-big" ks_409);
              (match Keeper_context_store.tool_result_for_selected_call ks_409 with
              | Some (Wire_keeper_tool_calls.Tool_result_page { content = "PART0\n"; _ }) ->
                  ()
              | _ ->
                  Alcotest.fail
                    "409 Conflict must keep already-loaded page 0 visible");
              (match
                 Keeper_context_store.tool_result_page_error
                   ~execution_id:"exec-big" ks_409
               with
              | Some (Keeper_context_store.Page_source_changed _) -> ()
              | _ ->
                  Alcotest.fail
                    "409 Conflict must record Page_source_changed");
              (match
                 Keeper_context_store.next_tool_result_params
                   ~allow_next_page:true ~refetch_when_eof:false
                   ~execution_id:"exec-big" ks_409
               with
              | Some { offset = 0; source_id = None; _ } -> ()
              | _ ->
                  Alcotest.fail
                    "409 Conflict must reset next fetch to offset=0, source_id=None");
              let ks_stale_cleared =
                Keeper_context_store.mark_stale_all m_409.keeper_context
                |> Keeper_context_store.get_keeper ~keeper
              in
              Alcotest.(check bool) "mark_stale_all clears tool_result_page_errors"
                true
                (Option.is_none
                   (Keeper_context_store.tool_result_page_error
                      ~execution_id:"exec-big" ks_stale_cleared));

              (* P2-4: Tool_calls right-pane scroll clamp accounts for the 3rd result-status header row *)
              let big_input =
                `Assoc
                  (List.init 40 (fun i ->
                       (Printf.sprintf "field_%02d" i, `Int i)))
              in
              let tall_call = { call_entry with input = big_input } in
              let kc_tall =
                Keeper_context_store.empty
                |> Keeper_context_store.set_trace_section ~keeper
                     Keeper_context_store.Trace_tool_calls
                |> Keeper_context_store.apply_tool_calls ~observed_at:t0 ~keeper
                     {
                       keeper;
                       count = 1;
                       health = None;
                       stale_reason = None;
                       entries = [ tall_call ];
                     }
              in
              let ks_tall = Keeper_context_store.get_keeper ~keeper kc_tall in
              let total_detail_lines =
                List.length (Chat_tool_output.flattened_tool_call_lines ks_tall tall_call)
              in
              let m_tall0 =
                {
                  m_tc0 with
                  viewport = { Model.cols = 120; rows = 24 };
                  breakpoint = Model.Standard;
                  keeper_context = kc_tall;
                  nav = { m_tc0.nav with pane_index = 1 };
                }
              in
              let m_tall_end =
                let rec scroll_n n m =
                  if n <= 0 then m
                  else
                    let m', _ =
                      Update.step ~now:t1 m
                        (Msg.Key_event (key Keymap.Input.Page_down))
                    in
                    scroll_n (n - 1) m'
                in
                scroll_n 20 m_tall0
              in
              let ks_tall_end =
                Keeper_context_store.get_keeper ~keeper m_tall_end.keeper_context
              in
              (* Compare against a call with no execution_id & no original_bytes (2 header rows) *)
              let call_2hdr =
                { tall_call with execution_id = None; original_bytes = None }
              in
              let m_2hdr0 =
                {
                  m_tall0 with
                  keeper_context =
                    Keeper_context_store.empty
                    |> Keeper_context_store.set_trace_section ~keeper
                         Keeper_context_store.Trace_tool_calls
                    |> Keeper_context_store.apply_tool_calls ~observed_at:t0
                         ~keeper
                         {
                           keeper;
                           count = 1;
                           health = None;
                           stale_reason = None;
                           entries = [ call_2hdr ];
                         };
                }
              in
              let m_2hdr_end =
                let rec scroll_n n m =
                  if n <= 0 then m
                  else
                    let m', _ =
                      Update.step ~now:t1 m
                        (Msg.Key_event (key Keymap.Input.Page_down))
                    in
                    scroll_n (n - 1) m'
                in
                scroll_n 20 m_2hdr0
              in
              let ks_2hdr_end =
                Keeper_context_store.get_keeper ~keeper m_2hdr_end.keeper_context
              in
              Alcotest.(check bool) "detail lines exceed viewport" true
                (total_detail_lines > 25);
              Alcotest.(check int)
                "3-row header call scrolls 1 row further than 2-row header call"
                (ks_2hdr_end.call_detail_scroll_offset + 1)
                ks_tall_end.call_detail_scroll_offset;

              (* P3: mark_tool_result_absent clears legacy ks.tool_result when no page is loaded
                 & retry-inflight shows Loading *)
              let kc_abs =
                m_tc0.keeper_context
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-big"
                     Wire_keeper_tool_calls.Tool_result_pending
                |> Keeper_context_store.mark_tool_result_absent ~keeper
                     ~execution_id:"exec-big"
              in
              let ks_abs = Keeper_context_store.get_keeper ~keeper kc_abs in
              Alcotest.(check bool) "mark_tool_result_absent clears legacy tool_result slot"
                true
                (match ks_abs.tool_result with
                | Observed.Absent -> true
                | _ -> false);
              let ks_retry_inflight =
                Keeper_context_store.empty
                |> Keeper_context_store.apply_tool_result ~observed_at:t1 ~keeper
                     ~execution_id:"exec-pend"
                     Wire_keeper_tool_calls.Tool_result_pending
                |> Keeper_context_store.mark_tool_result_inflight ~keeper
                     ~execution_id:"exec-pend"
                |> Keeper_context_store.get_keeper ~keeper
              in
              let secs_retry =
                Chat_tool_groups.project_tool_details
                  ~tools_mode:Slash.Tools_results ~args:None ~inline_result:None
                  ~execution_id:(Some "exec-pend") ~tool_running:false
                  ~keeper_state:ks_retry_inflight
              in
              Alcotest.(check bool)
                "re-fetching Tool_result_pending renders Loading result notice"
                true
                (List.exists
                   (function
                     | Chat_tool_groups.Tool_section_notice { text; _ } ->
                         String.equal
                           (Say.resolve Say.Lang_en text)
                           "Loading result…"
                     | Chat_tool_groups.Tool_section_label _
                     | Chat_tool_groups.Tool_section_payload _ ->
                         false)
                   secs_retry))
      ] )
  ]
