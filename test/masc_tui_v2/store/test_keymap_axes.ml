open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_store
open Test_keymap_matrix_fixture

(* ---------- 1. Axis A x C: Screen/Dive Contexts x Keys ---------- *)

let test_axis_a_screen_dive_matrix () =
  let base = populated_model ~cols:140 ~rows:40 () in
  let base_no_attn =
    populated_model ~cols:140 ~rows:40 ~with_attention:false ()
  in
  let base_compact = populated_model ~cols:90 ~rows:28 () in
  let base_micro = populated_model ~cols:60 ~rows:18 () in
  let with_ws ?(zoomed = false) ws (m : Model.t) =
    {
      m with
      nav =
        {
          m.nav with
          workspace = ws;
          inspector = None;
          overlay = None;
          pane_index = 0;
          zoomed;
        };
    }
  in
  let contexts : (string * Model.t) list =
    [
      ("Pulse/Wide+Attn", with_ws Nav.Pulse base);
      ("Pulse/Wide-NoAttn", with_ws Nav.Pulse base_no_attn);
      ("Pulse/Compact", with_ws Nav.Pulse base_compact);
      ("Pulse/Micro", with_ws Nav.Pulse base_micro);
      ( "Work/Pipeline/Wide"
      , {
          (with_ws Nav.Work base) with
          work = Work_store.set_tab Nav.Work_pipeline base.work;
        } );
      ( "Work/Pipeline/Zoom"
      , {
          (with_ws ~zoomed:true Nav.Work base) with
          work = Work_store.set_tab Nav.Work_pipeline base.work;
        } );
      ( "Work/Tasks/Wide"
      , {
          (with_ws Nav.Work base) with
          work = Work_store.set_tab Nav.Work_tasks base.work;
        } );
      ( "Work/Schedules/Wide"
      , {
          (with_ws Nav.Work base) with
          work = Work_store.set_tab Nav.Work_schedules base.work;
        } );
      ( "Work/Inbox/Wide"
      , {
          (with_ws Nav.Work base) with
          work = Work_store.set_tab Nav.Work_inbox base.work;
        } );
      ( "Work/Candle/Wide"
      , {
          (with_ws Nav.Work base) with
          work = Work_store.set_tab Nav.Work_candle_scorecard base.work;
        } );
      ( "Knowledge/Board/Wide"
      , {
          (with_ws Nav.Knowledge base) with
          knowledge = Knowledge_store.set_tab Nav.Knowledge_board base.knowledge;
        } );
      ( "Knowledge/Wiki/Wide"
      , {
          (with_ws Nav.Knowledge base) with
          knowledge = Knowledge_store.set_tab Nav.Knowledge_wiki base.knowledge;
        } );
      ( "Knowledge/Artifacts/Wide"
      , {
          (with_ws Nav.Knowledge base) with
          knowledge =
            Knowledge_store.set_tab Nav.Knowledge_artifacts base.knowledge;
        } );
      ( "Knowledge/Memory/Wide"
      , {
          (with_ws Nav.Knowledge base) with
          knowledge =
            Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
        } );
      ("Keepers/WideSplit", with_ws Nav.Keepers base);
      ("Keepers/Compact", with_ws Nav.Keepers base_compact);
      ("Keepers/Zoomed", with_ws ~zoomed:true Nav.Keepers base);
      ( "Runtime/Models/Wide"
      , {
          (with_ws Nav.Runtime base) with
          runtime =
            Runtime_state.set_tab Nav.Runtime_models base.runtime;
        } );
      ( "Runtime/Efficiency/Wide"
      , {
          (with_ws Nav.Runtime base) with
          runtime =
            Runtime_state.set_tab Nav.Runtime_efficiency_spend base.runtime;
        } );
      ( "Runtime/JobRuns/Wide"
      , {
          (with_ws Nav.Runtime base) with
          runtime =
            Runtime_state.set_tab Nav.Runtime_job_runs base.runtime;
        } );
      ( "Runtime/Tools/Wide"
      , {
          (with_ws Nav.Runtime base) with
          runtime = Runtime_state.set_tab Nav.Runtime_tools_usage base.runtime;
        } );
      ( "Runtime/Connectors/Wide"
      , {
          (with_ws Nav.Runtime base) with
          runtime = Runtime_state.set_tab Nav.Runtime_connectors base.runtime;
        } );
      ( "Runtime/AddonsBrowser/Wide"
      , {
          (with_ws Nav.Runtime base) with
          runtime =
            Runtime_state.set_tab Nav.Runtime_addons_browser base.runtime;
        } );
      ( "Infra/Sandboxes/Wide"
      , {
          (with_ws Nav.Infra base) with
          infra = Infra_store.set_tab Nav.Infra_sandboxes base.infra;
        } );
      ( "Infra/Sandboxes/Compact"
      , {
          (with_ws Nav.Infra base_compact) with
          infra = Infra_store.set_tab Nav.Infra_sandboxes base_compact.infra;
        } );
      ( "Infra/Repos/Wide"
      , {
          (with_ws Nav.Infra base) with
          infra = Infra_store.set_tab Nav.Infra_repos_changes base.infra;
        } );
      ( "Infra/Logs/Wide"
      , {
          (with_ws Nav.Infra base) with
          infra = Infra_store.set_tab Nav.Infra_activity_logs base.infra;
        } );
      ( "Keepers/Zoom/Chat"
      , let mk = with_ws Nav.Keepers base in
        {
          mk with
          fleet =
            mk.fleet
            |> Fleet_roster.select_keeper "alpha"
            |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
          nav = { mk.nav with zoomed = true; pane_index = 0 };
        } );
      ( "Keepers/Zoom/Memory"
      , let mk = with_ws Nav.Keepers base in
        {
          mk with
          fleet =
            mk.fleet
            |> Fleet_roster.select_keeper "alpha"
            |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
          nav = { mk.nav with zoomed = true; pane_index = 0 };
        } );
      ( "Keepers/Zoom/WorkSandbox"
      , let mk = with_ws Nav.Keepers base in
        {
          mk with
          fleet =
            mk.fleet
            |> Fleet_roster.select_keeper "alpha"
            |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
          nav = { mk.nav with zoomed = true; pane_index = 0 };
        } );
      ( "Keepers/Zoom/Trace"
      , let mk = with_ws Nav.Keepers base in
        {
          mk with
          fleet =
            mk.fleet
            |> Fleet_roster.select_keeper "alpha"
            |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
          nav = { mk.nav with zoomed = true; pane_index = 0 };
        } );
      ( "Keepers/Zoom/Config"
      , let mk = with_ws Nav.Keepers base in
        {
          mk with
          fleet =
            mk.fleet
            |> Fleet_roster.select_keeper "alpha"
            |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_config;
          nav = { mk.nav with zoomed = true; pane_index = 0 };
        } );
      ( "Work/Pipeline/Zoomed"
      , let mw = with_ws Nav.Work base in
        {
          mw with
          nav = { mw.nav with zoomed = true; pane_index = 0 };
          work = Result.get_ok (Work_store.select_goal_by_id ~goal_id:"goal-1" mw.work);
        } );
      ( "Work/Tasks/Zoomed"
      , let mw = with_ws Nav.Work base in
        {
          mw with
          nav = { mw.nav with zoomed = true; pane_index = 0 };
          work = Result.get_ok (Work_store.select_task_by_id ~task_id:"task-1" mw.work);
        } );
      ( "Knowledge/Board/Zoomed"
      , let mk = with_ws Nav.Knowledge base in
        {
          mk with
          nav = { mk.nav with zoomed = true; pane_index = 0 };
          knowledge = Knowledge_store.set_tab Nav.Knowledge_board mk.knowledge;
        } );
      ( "Knowledge/Wiki/Zoomed"
      , let mk = with_ws Nav.Knowledge base in
        {
          mk with
          nav = { mk.nav with zoomed = true; pane_index = 0 };
          knowledge = Knowledge_store.set_tab Nav.Knowledge_wiki mk.knowledge;
        } );
      ( "Infra/Sandboxes/Zoomed"
      , let mi = with_ws Nav.Infra base in
        { mi with nav = { mi.nav with zoomed = true; pane_index = 0 } } );
    ]
  in
  let keys : (string * Keymap.Input.key_event) list =
    [
      ("Tab", mk_key Keymap.Input.Tab);
      ("Shift+Tab", mk_key ~shift:true Keymap.Input.Tab);
      ("Up", mk_key Keymap.Input.Up);
      ("Down", mk_key Keymap.Input.Down);
      ("Left", mk_key Keymap.Input.Left);
      ("Right", mk_key Keymap.Input.Right);
      ("PgUp", mk_key Keymap.Input.Page_up);
      ("PgDn", mk_key Keymap.Input.Page_down);
      ("Home", mk_key Keymap.Input.Home);
      ("End", mk_key Keymap.Input.End);
      ("Enter", mk_key Keymap.Input.Enter);
      ("Esc", mk_key Keymap.Input.Escape);
      ("/", char_key "/");
      ("Space", char_key " ");
      ("n", char_key "n");
      ("f", char_key "f");
      ("o", char_key "o");
      ("y", char_key "y");
      ("a", char_key "a");
      ("x", char_key "x");
    ]
  in
  Alcotest.(check int) "Axis A contexts" 37 (List.length contexts);
  Alcotest.(check int) "Axis C keys" 20 (List.length keys);
  List.iter
    (fun (ctx_name, (m : Model.t)) ->
      let panes_before = Pane_layout.focusable_pane_count m in
      let dive_before = Model.active_inspector m in
      let is_micro = Model.equal_breakpoint m.breakpoint Model.Micro in
      List.iter
        (fun (kname, ev) ->
          record_case ();
          let tag = Printf.sprintf "[%s x %s]" ctx_name kname in
          let m', cmds = step m ev in
          (* Invariant 1: pane_index strictly within focusable_pane_count *)
          let panes_after = Int.max 1 (Pane_layout.focusable_pane_count m') in
          Alcotest.(check bool)
            (tag ^ " pane_index in bounds")
            true
            (m'.nav.pane_index >= 0 && m'.nav.pane_index < panes_after);
          (* Invariant 2: Tab / Shift+Tab unified focus ring (Body panes <-> Sidebar). *)
          let sb_vis_before = Sidebar_layout.sidebar_visible m in
          if String.equal kname "Tab" then begin
            if m.nav.pane_index + 1 < panes_before then begin
              Alcotest.(check int) (tag ^ " Tab pane_index")
                (m.nav.pane_index + 1) m'.nav.pane_index;
              Alcotest.(check bool) (tag ^ " Tab stays in body") false
                m'.nav.sidebar_focused
            end
            else if sb_vis_before then
              Alcotest.(check bool) (tag ^ " Tab wraps into visible sidebar") true
                m'.nav.sidebar_focused
            else begin
              let expected = if panes_before <= 1 then 0 else 0 in
              Alcotest.(check int) (tag ^ " Tab pane_index") expected
                m'.nav.pane_index
            end
          end;
          if String.equal kname "Shift+Tab" then begin
            if m.nav.pane_index > 0 then begin
              Alcotest.(check int) (tag ^ " Shift+Tab pane_index")
                (m.nav.pane_index - 1) m'.nav.pane_index;
              Alcotest.(check bool) (tag ^ " Shift+Tab stays in body") false
                m'.nav.sidebar_focused
            end
            else if sb_vis_before then
              Alcotest.(check bool) (tag ^ " Shift+Tab jumps left into sidebar")
                true m'.nav.sidebar_focused
            else begin
              let expected =
                if panes_before <= 1 then 0 else panes_before - 1
              in
              Alcotest.(check int)
                (tag ^ " Shift+Tab pane_index")
                expected m'.nav.pane_index
            end
          end;
          (* Invariant 3: Enter inside any Inspector stays on the same inspector (no nesting). *)
          if String.equal kname "Enter" && Option.is_some dive_before then
            Alcotest.(check bool)
              (tag ^ " Inspector Enter never replaces or drops inspector")
              true
              (Option.equal Nav.equal_inspector m'.nav.inspector dive_before);
          (* Invariant 4: Zero invisible filter traps on '/' *)
          if String.equal kname "/" then begin
            if is_micro then
              Alcotest.(check bool) (tag ^ " Micro '/' never focuses filter")
                false m'.nav.filter_focused
            else
              match dive_before with
              | Some _ ->
                  Alcotest.(check bool)
                    (tag ^ " Non-config dive '/' never traps filter")
                    false m'.nav.filter_focused;
                  Alcotest.(check bool)
                    (tag ^ " Non-config dive '/' focuses composer with '/'")
                    true
                    (Drafts.is_focused m'.drafts
                     && String.equal (Drafts.current_draft m'.drafts).text "/")
              | None when Pane_focus.is_keeper_config_active m ->
                  Alcotest.(check bool)
                    (tag ^ " Keeper_config '/' focuses filter")
                    true m'.nav.filter_focused
              | None
                when Nav.equal_workspace m.nav.workspace Nav.Pulse
                     || Model.is_in_keeper_chat m
                     || (Nav.equal_workspace m.nav.workspace Nav.Keepers
                         && m.nav.zoomed && Model.can_zoom_current_view m)
                     || (Nav.equal_workspace m.nav.workspace Nav.Runtime
                         && Nav.equal_runtime_tab m.runtime.active_tab
                              Nav.Runtime_models) ->
                  Alcotest.(check bool)
                    (tag ^ " Pulse/Keeper-Chat/Zoomed-Keepers '/' never traps invisible filter")
                    false m'.nav.filter_focused;
                  Alcotest.(check bool)
                    (tag ^ " Pulse/Keeper-Chat/Zoomed-Keepers '/' focuses composer with '/'")
                    true
                    (Drafts.is_focused m'.drafts
                     && String.equal (Drafts.current_draft m'.drafts).text "/")
              | None ->
                  Alcotest.(check bool)
                    (tag ^ " List workspace '/' focuses filter")
                    true m'.nav.filter_focused
          end;
          (* Invariant 5: Zero Space cross-tab bleed *)
          if String.equal kname "Space" then begin
            let is_infra_logs =
              Option.is_none dive_before
              && Nav.equal_workspace m.nav.workspace Nav.Infra
              && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_activity_logs
            in
            if not is_infra_logs then
              Alcotest.(check bool)
                (tag ^ " Space never bleeds infra.log_level_filter")
                true
                (m'.infra.log_level_filter = m.infra.log_level_filter);
            let is_work_pipe =
              Option.is_none dive_before
              && Nav.equal_workspace m.nav.workspace Nav.Work
              && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
            in
            if not is_work_pipe then
              Alcotest.(check bool)
                (tag ^ " Space never bleeds work.verification_view")
                true
                (m'.work.verification_view = m.work.verification_view);
            let is_work_tasks =
              Option.is_none dive_before
              && Option.is_none m.nav.overlay
              && Nav.equal_workspace m.nav.workspace Nav.Work
              && Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
            in
            if not is_work_tasks then
              Alcotest.(check bool)
                (tag ^ " Space never bleeds work.task_status_filter")
                true
                (Work_store.equal_task_status_filter m'.work.task_status_filter
                   m.work.task_status_filter);
            let is_runtime_ab =
              Option.is_none dive_before
              && Option.is_none m.nav.overlay
              && Nav.equal_workspace m.nav.workspace Nav.Runtime
              && Nav.equal_runtime_tab m.runtime.active_tab
                   Nav.Runtime_addons_browser
            in
            if not is_runtime_ab then
              Alcotest.(check bool)
                (tag ^ " Space never bleeds runtime.browser_right_focus")
                true
                (m'.runtime.browser_right_focus = m.runtime.browser_right_focus)
          end;
          (* Invariant 6: [f] has no modal on Runtime tabs. *)
          if String.equal kname "f" && Nav.equal_workspace m.nav.workspace Nav.Runtime then
            Alcotest.(check bool) (tag ^ " Runtime [f] leaves modals closed") true
              (Option.is_none m'.inline_modal);
          (* Invariant 7: Zero 'n' modal bleed onto invalid tabs *)
          if String.equal kname "n" then begin
            let is_valid_n =
              Option.is_none dive_before
              &&
              match m.nav.workspace with
              | Nav.Pulse | Nav.Keepers -> true
              | Nav.Work ->
                  Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
                  || Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
                  || Nav.equal_work_tab m.work.active_tab Nav.Work_schedules
              | Nav.Knowledge ->
                  Nav.equal_knowledge_tab m.knowledge.active_tab
                    Nav.Knowledge_board
              | Nav.Runtime ->
                  Nav.equal_runtime_tab m.runtime.active_tab
                    Nav.Runtime_connectors
                  || Nav.equal_runtime_tab m.runtime.active_tab
                       Nav.Runtime_addons_browser
              | Nav.Infra ->
                  Nav.equal_infra_tab m.infra.active_tab
                    Nav.Infra_repos_changes
            in
            let runtime_tab tab =
              Option.is_none dive_before && Nav.equal_workspace m.nav.workspace Nav.Runtime
              && Nav.equal_runtime_tab m.runtime.active_tab tab
            in
            let expected_form kind =
              (match m'.inline_modal, m'.nav.overlay with
              | Some modal, Some (Nav.Inline_action overlay) ->
                  Nav.equal_inline_action_kind modal.kind kind && Nav.equal_inline_action_kind overlay kind
              | _ -> false)
              && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) cmds)
            in
            if runtime_tab Nav.Runtime_addons_browser then
              Alcotest.(check bool) (tag ^ " 'n' opens add-on attachment with no catalog selection") true
                (expected_form Nav.Addon_attach_form)
            else if not is_valid_n then
              Alcotest.(check bool) (tag ^ " 'n' never bleeds modal/overlay") true
                (Option.is_none m'.inline_modal && Option.is_none m'.nav.overlay)
          end;
          (* Invariant 8: Zero 'o' Open_external_url bleed outside Repos/Wiki/Artifacts/Dives *)
          if String.equal kname "o" then begin
            let is_valid_o =
              match dive_before with
              | Some _ -> false
              | None ->
                  (Nav.equal_workspace m.nav.workspace Nav.Infra
                   && Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_repos_changes)
                  || (Nav.equal_workspace m.nav.workspace Nav.Knowledge
                      && (Nav.equal_knowledge_tab m.knowledge.active_tab
                            Nav.Knowledge_wiki
                          || Nav.equal_knowledge_tab m.knowledge.active_tab
                               Nav.Knowledge_artifacts))
                  || (Nav.equal_workspace m.nav.workspace Nav.Runtime
                      && Nav.equal_runtime_tab m.runtime.active_tab
                           Nav.Runtime_addons_browser)
            in
            if not is_valid_o then
              Alcotest.(check bool) (tag ^ " 'o' never emits Open_external_url")
                false
                (has_cmd
                   (function Cmd.Open_external_url _ -> true | _ -> false)
                   cmds)
          end)
        keys)
    contexts

(* ---------- 2. Axis B x C: 33 Overlay/Focus States x 14 Isolation Keys = 462 Cases ---------- *)

let test_axis_b_overlay_isolation_matrix () =
  let base = populated_model ~cols:140 ~rows:40 () in
  let bg =
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 1 };
      work = Work_store.set_tab Nav.Work_pipeline base.work;
    }
  in
  let bg_narrow =
    { bg with viewport = { cols = 68; rows = 28 }; breakpoint = Model.Compact }
  in
  let with_overlay ov (m : Model.t) =
    { m with nav = { m.nav with overlay = Some ov; filter_focused = false } }
  in
  let with_modal ?(submitting = false) ?btw kind =
    let modal = { (Modal_form.inline_modal_for kind) with submitting } in
    let drafts = match btw with Some d -> d | None -> bg.drafts in
    {
      (with_overlay (Nav.Inline_action kind) bg) with
      inline_modal = Some modal;
      drafts;
    }
  in
  let btw_answered_drafts =
    let d1, rid = Drafts.start_btw ~now:t0 ~keeper:"alpha" ~prompt:"hi" bg.drafts in
    Drafts.finish_btw ~request_id:rid ~reply:"hello" d1
  in
  let composer_with txt =
    let d = bg.drafts |> Drafts.set_focus true |> Drafts.set_current_text txt in
    { bg with nav = { bg.nav with overlay = None }; drafts = d }
  in
  let editing_config =
    let c0 = Config_store.enter_inspector bg.config in
    match Config_store.selected_field c0 with
    | Some f -> (
        match Config_store.begin_edit_field ~step_enum:false f c0 with
        | Ok c -> c
        | Error _ -> c0)
    | None -> c0
  in
  let states : (string * Model.t) list =
    [
      ( "Overlay/Palette/Commands"
      , {
          (with_overlay Nav.Palette bg) with
          palette = { mode = Model.Palette_commands; query = ""; selected = 0 };
        } );
      ( "Overlay/Palette/Keepers"
      , {
          (with_overlay Nav.Palette bg) with
          palette = { mode = Model.Palette_keepers; query = ""; selected = 0 };
        } );
      ( "Overlay/Settings/WideTree"
      , {
          (with_overlay (Nav.Settings Nav.Settings_general_ui) bg) with
          config = Config_store.set_pane Config_store.Pane_tree bg.config;
        } );
      ( "Overlay/Settings/WideInsp"
      , {
          (with_overlay (Nav.Settings Nav.Settings_general_ui) bg) with
          config = Config_store.set_pane Config_store.Pane_inspector bg.config;
        } );
      ( "Overlay/Settings/Narrow68"
      , {
          (with_overlay (Nav.Settings Nav.Settings_general_ui) bg_narrow) with
          config = Config_store.set_pane Config_store.Pane_tree bg_narrow.config;
        } );
      ( "Overlay/Settings/Editing"
      , {
          (with_overlay (Nav.Settings Nav.Settings_general_ui) bg) with
          config = editing_config;
        } );
      ( "Overlay/Settings/SearchFocused"
      , {
          (with_overlay (Nav.Settings Nav.Settings_general_ui) bg) with
          nav =
            {
              bg.nav with
              overlay = Some (Nav.Settings Nav.Settings_general_ui);
              filter_focused = true;
            };
        } );
      ("Overlay/Incidents/Idle", with_overlay Nav.Incidents bg);
      ( "Overlay/Incidents/FilterFocused"
      , {
          (with_overlay Nav.Incidents bg) with
          nav =
            { bg.nav with overlay = Some Nav.Incidents; filter_focused = true };
        } );
      ( "Overlay/QueueContext/Queue"
      , with_overlay (Nav.Queue_context Nav.Drawer_queue) bg );
      ( "Overlay/QueueContext/Context"
      , with_overlay (Nav.Queue_context Nav.Drawer_context) bg );
      ( "Overlay/QueueContext/Schedules"
      , with_overlay (Nav.Queue_context Nav.Drawer_schedules) bg );
      ("Overlay/Help", with_overlay Nav.Help bg);
      ("Overlay/Modal/BtwIdle", with_modal Nav.Btw_query);
      ( "Overlay/Modal/BtwAnswered"
      , with_modal ~btw:btw_answered_drafts Nav.Btw_query );
      ("Overlay/Modal/BtwSubmitting", with_modal ~submitting:true Nav.Btw_query);
      ("Overlay/Modal/GateReject", with_modal (Nav.Gate_reject "gate-1"));
      ( "Overlay/Modal/VerifReject"
      , with_modal (Nav.Verification_reject "task-1") );
      ("Overlay/Modal/TaskCancel", with_modal (Nav.Task_cancel "task-1"));
      ("Overlay/Modal/ScheduleForm", with_modal Nav.Schedule_form);
      ("Overlay/Modal/ConnectorForm", with_modal Nav.Connector_form);
      ("Overlay/Modal/RepoAddForm", with_modal Nav.Repo_add_form);
      ("Overlay/Modal/BoardNewPost", with_modal Nav.Board_new_post);
      ("Overlay/Gate/Auth", with_overlay (Nav.System_gate Nav.Auth_gate) bg);
      ( "Overlay/Gate/Offline"
      , with_overlay (Nav.System_gate Nav.Server_offline) bg );
      ( "Overlay/Gate/Micro"
      , with_overlay (Nav.System_gate Nav.Micro_viewport) bg );
      ("Overlay/Gate/Media", with_overlay (Nav.System_gate Nav.Media_viewer) bg);
      ("Focus/Composer/Plain", composer_with "hello world");
      ("Focus/Composer/SlashPopup", composer_with "/");
      ("Focus/Composer/SlashArgPopup", composer_with "/theme ");
      ("Focus/Composer/MentionPopup", composer_with "@a");
    ]
  in
  let iso_keys : (string * Keymap.Input.key_event) list =
    [
      ("Tab", mk_key Keymap.Input.Tab);
      ("Shift+Tab", mk_key ~shift:true Keymap.Input.Tab);
      ("Ctrl+K", char_key ~ctrl:true "k");
      ("Ctrl+,", char_key ~ctrl:true ",");
      ("Alt+1", char_key ~alt:true "1");
      ("Up", mk_key Keymap.Input.Up);
      ("Down", mk_key Keymap.Input.Down);
      ("Home", mk_key Keymap.Input.Home);
      ("End", mk_key Keymap.Input.End);
      ("Enter", mk_key Keymap.Input.Enter);
      ("Esc", mk_key Keymap.Input.Escape);
      ("Ctrl+Q", char_key ~ctrl:true "q");
      ("Ctrl+Shift+Q", char_key ~ctrl:true ~shift:true "q");
      ("Ctrl+A", char_key ~ctrl:true "a");
    ]
  in
  Alcotest.(check int) "Axis B states" 31 (List.length states);
  Alcotest.(check int) "Axis B isolation keys" 14 (List.length iso_keys);
  List.iter
    (fun (sname, (m : Model.t)) ->
      let has_overlay = Option.is_some m.nav.overlay in
      let is_blocking_gate =
        match m.nav.overlay with
        | Some
            (Nav.System_gate
              (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport)) ->
            true
        | _ -> false
      in
      let draft_before = Drafts.current_draft m.drafts in
      List.iter
        (fun (kname, ev) ->
          record_case ();
          let tag = Printf.sprintf "[%s x %s]" sname kname in
          let m', cmds = step m ev in
          (* Invariant 1: Ctrl+Shift+Q NEVER emits Quit *)
          if String.equal kname "Ctrl+Shift+Q" then
            Alcotest.(check bool) (tag ^ " Ctrl+Shift+Q never quits") false
              (has_cmd (function Cmd.Quit _ -> true | _ -> false) cmds);
          (* Invariant 2: Ctrl+Q arms on 1st press and ALWAYS quits on 2nd press within 2.5s *)
          if String.equal kname "Ctrl+Q" then begin
            Alcotest.(check bool) (tag ^ " 1st Ctrl+Q arms without quitting") true
              (Option.is_some m'.quit_armed_at
               && not (has_cmd (function Cmd.Quit _ -> true | _ -> false) cmds));
            let _, cmds2 = step m' ev in
            Alcotest.(check bool) (tag ^ " 2nd Ctrl+Q always quits") true
              (has_cmd (function Cmd.Quit _ -> true | _ -> false) cmds2)
          end;
          (* Invariant 3: Tab / Shift+Tab NEVER leaks to background pane_index *)
          if
            (String.equal kname "Tab" || String.equal kname "Shift+Tab")
            && (has_overlay
                || String.starts_with ~prefix:"Focus/Composer/Slash" sname
                || String.starts_with ~prefix:"Focus/Composer/Mention" sname)
          then
            Alcotest.(check int)
              (tag ^ " Tab never leaks to background pane_index")
              m.nav.pane_index m'.nav.pane_index;
          (* Invariant 4: Blocking System_gate blocks Global chords *)
          if
            is_blocking_gate
            && (String.equal kname "Ctrl+K"
                || String.equal kname "Ctrl+,"
                || String.equal kname "Alt+1")
          then begin
            Alcotest.(check bool)
              (tag ^ " blocking gate preserves overlay")
              true (m'.nav.overlay = m.nav.overlay);
            Alcotest.(check bool)
              (tag ^ " blocking gate preserves workspace")
              true
              (Nav.equal_workspace m'.nav.workspace m.nav.workspace)
          end;
          (* Invariant 5: Composer raw keys NEVER leak when any overlay is open *)
          if has_overlay && String.equal kname "Ctrl+A" then begin
            let d' = Drafts.current_draft m'.drafts in
            Alcotest.(check int)
              (tag ^ " Ctrl+A never mutates hidden composer cursor")
              draft_before.cursor d'.cursor
          end;
          (* Invariant 6: Narrow Settings (<72 cols) Tab stays Pane_tree *)
          if
            String.equal sname "Overlay/Settings/Narrow68"
            && String.equal kname "Tab"
          then
            Alcotest.(check bool)
              (tag ^ " narrow Settings Tab keeps Pane_tree")
              true
              (Config_store.equal_settings_pane m'.config.settings_pane
                 Config_store.Pane_tree);
          (* Invariant 7: Queue_context Tab cycles drawer tab *)
          if
            String.equal sname "Overlay/QueueContext/Queue"
            && String.equal kname "Tab"
          then
            Alcotest.(check bool)
              (tag ^ " Queue_context Tab advances Queue -> Context")
              true
              (m'.nav.overlay = Some (Nav.Queue_context Nav.Drawer_context));
          (* Invariant 8: Palette Tab moves palette selection *)
          if
            String.equal sname "Overlay/Palette/Commands"
            && String.equal kname "Tab"
          then
            Alcotest.(check int)
              (tag ^ " Palette Tab advances selection 0 -> 1")
              1 m'.palette.selected;
          (* Invariant 9: Guarded modal blocks Tab/Down *)
          if
            (String.equal sname "Overlay/Modal/BtwSubmitting"
             || String.equal sname "Overlay/Modal/BtwAnswered")
            && (String.equal kname "Tab" || String.equal kname "Down")
          then
            Alcotest.(check bool)
              (tag ^ " non-editable modal ignores Tab/Down")
              true (m'.inline_modal = m.inline_modal))
        iso_keys)
    states

let enter_hint_name = function
  | Nav_enter.Enter_hint_hidden -> "hidden"
  | Nav_enter.Enter_hint_dive -> "dive"
  | Nav_enter.Enter_hint_memory_reading -> "memory reading"
  | Nav_enter.Enter_hint_edit_field -> "edit field"
  | Nav_enter.Enter_hint_confirm_field -> "confirm field"
  | Nav_enter.Enter_hint_machine_stream -> "Watch stream"

let test_enter_hint_follows_enter_plan () =
  let m_base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let no_target_views : (string * Model.t) list =
    [
      ( "Runtime/Connectors"
      , {
          m_base with
          nav = { m_base.nav with workspace = Nav.Runtime };
          runtime =
            Runtime_state.set_tab Nav.Runtime_connectors m_base.runtime;
        } );
      ( "Infra/Repos"
      , {
          m_base with
          nav = { m_base.nav with workspace = Nav.Infra };
          infra = Infra_store.set_tab Nav.Infra_repos_changes m_base.infra;
        } );
      ( "Infra/Logs (empty)"
      , {
          m_base with
          nav = { m_base.nav with workspace = Nav.Infra };
          infra =
            {
              (Infra_store.set_tab Nav.Infra_activity_logs m_base.infra) with
              logs = [];
              activity_events = [];
            };
        } );
      ( "Work/Harness"
      , {
          m_base with
          nav = { m_base.nav with workspace = Nav.Work };
          work = Work_store.set_tab Nav.Work_harness m_base.work;
        } );
      ( "Work/Candle"
      , {
          m_base with
          nav = { m_base.nav with workspace = Nav.Work };
          work = Work_store.set_tab Nav.Work_candle_scorecard m_base.work;
        } );
    ]
  in
  List.iter
    (fun (label, (m : Model.t)) ->
      Alcotest.(check string)
        (label ^ ": footer drops Enter")
        "hidden"
        (enter_hint_name (Nav_enter.enter_hint m));
      let m', cmds = Nav_enter.dive_selected m in
      Alcotest.(check bool)
        (label ^ ": Enter opens no inspector")
        true
        (Option.equal Nav.equal_inspector m.nav.inspector m'.nav.inspector);
      Alcotest.(check int) (label ^ ": Enter sends no request") 0
        (List.length cmds))
    no_target_views;
  let infra_logs_populated =
    {
      m_base with
      nav = { m_base.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_activity_logs m_base.infra;
    }
  in
  Alcotest.(check string) "Infra/Logs (populated): footer offers Enter" "dive"
    (enter_hint_name (Nav_enter.enter_hint infra_logs_populated));
  let infra_logs_dived, _ = Nav_enter.dive_selected infra_logs_populated in
  Alcotest.(check bool) "Infra/Logs (populated): Enter zooms log detail in place"
    true
    (infra_logs_dived.nav.zoomed && Option.is_none infra_logs_dived.nav.inspector);
  let keepers =
    { m_base with nav = { m_base.nav with workspace = Nav.Keepers } }
  in
  Alcotest.(check string) "Keepers: footer offers Enter" "dive"
    (enter_hint_name (Nav_enter.enter_hint keepers));
  let dived, _ = Nav_enter.dive_selected keepers in
  Alcotest.(check bool) "Keepers: Enter toggles Focus Mode (zoomed=true, inspector=None)"
    true (dived.nav.zoomed && Option.is_none dived.nav.inspector);
  (* Keeper config takes Enter before the keymap and edits a field, both in
     Focus Mode (zoomed) and in the Keepers detail pane. *)
  let config_dive =
    {
      keepers with
      fleet =
        keepers.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_config;
      nav =
        {
          keepers.nav with
          zoomed = true;
        };
    }
  in
  Alcotest.(check string) "Keeper config dive: Enter edits a field"
    "edit field"
    (enter_hint_name (Nav_enter.enter_hint config_dive));
  let config_pane =
    {
      keepers with
      nav = { keepers.nav with pane_index = 1 };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_config keepers.fleet;
    }
  in
  Alcotest.(check string) "Keepers config pane: Enter edits a field"
    "edit field"
    (enter_hint_name (Nav_enter.enter_hint config_pane))

let suites =
  [ ( "enter_hint"
    , [ Alcotest.test_case "footer offers Enter only where Enter acts"
            `Quick test_enter_hint_follows_enter_plan
      ] )
  ; ( "axis_a_screen_dive_x_keys"
    , [ Alcotest.test_case "37 contexts x 20 keys (740 cases)" `Quick
            test_axis_a_screen_dive_matrix
      ] )
  ; ( "axis_b_overlay_focus_x_isolation"
    , [ Alcotest.test_case "31 states x 14 isolation keys (434 cases)" `Quick
            test_axis_b_overlay_isolation_matrix
      ] )
  ]
