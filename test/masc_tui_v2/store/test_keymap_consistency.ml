open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture

let has_any_http_post cmds =
  List.exists
    (function Cmd.Http_post _ -> true | _ -> false)
    (Cmd.flatten cmds)

let test_part2_keymap_consistency_spatial_overlays_and_safe_space () =
  (* 1. Zero keymap collisions *)
  Alcotest.(check int) "Keymap.collisions () = []" 0
    (List.length (Keymap.collisions ()));

  let base = populated_model () in

  (* 2. Spatial <- / -> across ALL 6 workspaces + dive:
     -> advances pane_index (never cycles sub-tabs), <- moves back to pane 0 then enters sidebar *)
  List.iter
    (fun ws ->
      let m_ws =
        {
          base with
          nav =
            {
              base.nav with
              workspace = ws;
              pane_index = 0;
              sidebar_focused = false;
              overlay = None;
              inspector = None;
            };
        }
      in
      let ws_lbl = Say.resolve Say.Lang_en (Nav.workspace_label ws) in
      let m_left, _ = step m_ws (mk_key Keymap.Input.Left) in
      Alcotest.(check bool)
        (Printf.sprintf "ws %s pane 0 Left enters docked sidebar" ws_lbl)
        true (Sidebar_layout.sidebar_has_focus m_left);
      let m_right, _ = step m_ws (mk_key Keymap.Input.Right) in
      let panes = Pane_layout.focusable_pane_count m_ws in
      let expected_p = if panes > 1 then 1 else 0 in
      Alcotest.(check int)
        (Printf.sprintf "ws %s Right moves spatially to pane %d" ws_lbl
           expected_p)
        expected_p m_right.nav.pane_index;
      Alcotest.(check bool)
        (Printf.sprintf
           "ws %s Right never cycles Work/Knowledge/Keepers/Runtime/Infra sub-tabs"
           ws_lbl)
        true
        (Nav.equal_work_tab m_right.work.active_tab m_ws.work.active_tab
         && Nav.equal_knowledge_tab m_right.knowledge.active_tab
              m_ws.knowledge.active_tab
         && Nav.equal_keepers_fleet_mode m_right.fleet.fleet_mode
              m_ws.fleet.fleet_mode
         && Nav.equal_runtime_tab m_right.runtime.active_tab
              m_ws.runtime.active_tab
         && Nav.equal_infra_tab m_right.infra.active_tab m_ws.infra.active_tab))
    Nav.all_workspaces;

  (* Sidebar Right on an overlay item exits cleanly to pane 0 (no trap!) *)
  let settings_idx = Nav.menu_item_index Nav.Menu_settings in
  let m_sb_ov =
    {
      base with
      nav =
        {
          base.nav with
          sidebar_focused = true;
          sidebar_cursor = settings_idx;
          pane_index = 1;
        };
    }
  in
  let m_sb_exit, _ = step m_sb_ov (mk_key Keymap.Input.Right) in
  Alcotest.(check bool) "Sidebar Right on overlay target exits sidebar cleanly"
    true
    ((not (Sidebar_layout.sidebar_has_focus m_sb_exit))
     && m_sb_exit.nav.pane_index = 0
     && Option.is_none m_sb_exit.nav.overlay);

  (* 3. 7 / 8 / 9 / 0 open utility overlays from Unfocused_nav AND from focused sidebar *)
  let check_digit_overlay label m digit check_ov =
    let m', _ = step m (char_key digit) in
    Alcotest.(check bool) (label ^ " '" ^ digit ^ "' opens expected overlay") true
      (check_ov m'.nav.overlay && not m'.nav.sidebar_focused)
  in
  let m_sb = { base with nav = { base.nav with sidebar_focused = true } } in
  List.iter
    (fun (lbl, src) ->
      check_digit_overlay lbl src "7" (function
        | Some (Nav.Settings _) -> true
        | _ -> false);
      check_digit_overlay lbl src "8" (function
        | Some Nav.Incidents -> true
        | _ -> false);
      check_digit_overlay lbl src "9" (function
        | Some (Nav.Queue_context _) -> true
        | _ -> false);
      check_digit_overlay lbl src "0" (function
        | Some Nav.Help -> true
        | _ -> false))
    [ ("unfocused", base); ("sidebar", m_sb) ];

  (* 2b. Split & zoomed <- -> round-trip preserves workspace/inspector/zoomed and emits 0 refetches *)
  let m_dive_kp =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          pane_index = 0;
          zoomed = false;
          sidebar_focused = false;
        };
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
    }
  in
  let m_dk_l, _ = step m_dive_kp (mk_key Keymap.Input.Left) in
  Alcotest.(check bool) "Keepers Split pane 0 Left enters docked sidebar" true
    (Sidebar_layout.sidebar_has_focus m_dk_l);
  let m_dk_rt, cmds_dk_rt = step m_dk_l (mk_key Keymap.Input.Right) in
  Alcotest.(check bool)
    "Keepers Split Left -> Right preserves Keepers and exits sidebar" true
    ((not (Sidebar_layout.sidebar_has_focus m_dk_rt))
     && m_dk_rt.nav.pane_index = 0
     && Nav.equal_workspace m_dk_rt.nav.workspace Nav.Keepers
     && Option.equal String.equal (Model.selected_keeper_name m_dk_rt)
          (Some "alpha")
     && Nav.equal_keeper_tab m_dk_rt.fleet.keeper_dive_tab Nav.Keeper_chat);
  Alcotest.(check int) "Keepers Split Left -> Right emits 0 spurious refetches" 0
    (List.length (Cmd.flatten cmds_dk_rt));

  let m_dive_verif =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          pane_index = 0;
          sidebar_focused = false;
          inspector = Some (Nav.Verification_inspector "ver-1");
        };
    }
  in
  let m_dg_l, _ = step m_dive_verif (mk_key Keymap.Input.Left) in
  let m_dg_rt, cmds_dg_rt = step m_dg_l (mk_key Keymap.Input.Right) in
  Alcotest.(check bool) "Verification_inspector Left -> Right preserves inspector"
    true
    ((not (Sidebar_layout.sidebar_has_focus m_dg_rt))
     &&
     match Model.active_inspector m_dg_rt with
     | Some (Nav.Verification_inspector "ver-1") -> true
     | _ -> false);
  Alcotest.(check int) "Verification_inspector Left -> Right emits 0 refetches" 0
    (List.length (Cmd.flatten cmds_dg_rt));

  let m_zoomed =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          pane_index = 0;
          zoomed = true;
          sidebar_focused = false;
        };
    }
  in
  let m_z_l, _ = step m_zoomed (mk_key Keymap.Input.Left) in
  let m_z_rt, cmds_z_rt = step m_z_l (mk_key Keymap.Input.Right) in
  Alcotest.(check bool) "Zoomed Keepers Left -> Right preserves zoomed=true"
    true
    ((not (Sidebar_layout.sidebar_has_focus m_z_rt)) && m_z_rt.nav.zoomed);
  Alcotest.(check int) "Zoomed Keepers Left -> Right emits 0 refetches" 0
    (List.length (Cmd.flatten cmds_z_rt));

  (* Wide Keepers: <- -> Down onto Menu_keeper_tab Keeper_trace -> -> lands on pane_index=1 *)
  let m_kp_wide =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          pane_index = 0;
          zoomed = false;
          inspector = None;
          sidebar_focused = false;
        };
    }
  in
  let m_kp_sb, _ = step m_kp_wide (mk_key Keymap.Input.Left) in
  let m_kp_ctx, _ = step m_kp_sb (mk_key Keymap.Input.Down) in
  let m_kp_enter_r, _ = step m_kp_ctx (mk_key Keymap.Input.Right) in
  Alcotest.(check bool)
    "Wide Keepers Left -> Down (Menu_keeper_tab Keeper_trace) -> Right lands on pane_index=1"
    true
    ((not (Sidebar_layout.sidebar_has_focus m_kp_enter_r))
     && m_kp_enter_r.nav.pane_index = 1
     && Nav.equal_keeper_tab m_kp_enter_r.fleet.keeper_dive_tab
          Nav.Keeper_trace);

  (* Zoomed Keepers on Keeper_identity: <- -> -> preserves zoomed=true with 0 refetches *)
  let m_z_id =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          pane_index = 0;
          zoomed = true;
          inspector = None;
          sidebar_focused = false;
        };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_identity base.fleet;
    }
  in
  let m_z_id_l, _ = step m_z_id (mk_key Keymap.Input.Left) in
  let m_z_id_rt, cmds_z_id_rt = step m_z_id_l (mk_key Keymap.Input.Right) in
  Alcotest.(check bool)
    "Zoomed Keepers (Keeper_identity) Left -> Right preserves zoomed=true" true
    ((not (Sidebar_layout.sidebar_has_focus m_z_id_rt))
     && m_z_id_rt.nav.zoomed
     && Nav.equal_keeper_tab m_z_id_rt.fleet.keeper_dive_tab
          Nav.Keeper_identity);
  Alcotest.(check int)
    "Zoomed Keepers (Keeper_identity) Left -> Right emits 0 refetches" 0
    (List.length (Cmd.flatten cmds_z_id_rt));

  (* 2c. Compact/narrow (<132 cols, sidebar_visible = false) & single-pane <- / -> clamping *)
  let m_narrow =
    {
      base with
      viewport = { cols = 100; rows = 28 };
      breakpoint = Model.Compact;
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          pane_index = 0;
          sidebar_focused = false;
        };
      work = Work_store.set_tab Nav.Work_schedules base.work;
    }
  in
  Alcotest.(check bool) "Narrow 100 cols has sidebar_visible=false" false
    (Sidebar_layout.sidebar_visible m_narrow);
  let m_n_l, _ = step m_narrow (mk_key Keymap.Input.Left) in
  Alcotest.(check bool) "Narrow pane 0 Left never enters hidden sidebar" false
    (Sidebar_layout.sidebar_has_focus m_n_l);
  Alcotest.(check int) "Narrow pane 0 Left clamps at pane 0" 0
    m_n_l.nav.pane_index;
  let m_n_r, _ = step m_narrow (mk_key Keymap.Input.Right) in
  let n_panes = Pane_layout.focusable_pane_count m_narrow in
  Alcotest.(check int) "Narrow Right clamps at focusable_pane_count - 1"
    (Int.max 0 (n_panes - 1)) m_n_r.nav.pane_index;
  Alcotest.(check bool) "Narrow Right never cycles sub-tab" true
    (Nav.equal_work_tab m_n_r.work.active_tab Nav.Work_schedules);

  (* 4. 7 / 8 / 9 / 0 AND '[' / ']' NEVER hijack ANY focused text input *)
  let m_comp =
    {
      base with
      drafts =
        base.drafts |> Drafts.set_active_keeper "alpha" |> Drafts.set_focus true;
    }
  in
  let m_comp_d, _ = type_str m_comp "7890[]" in
  Alcotest.(check string) "Composer types literal 7890[]" "7890[]"
    (Drafts.current_draft m_comp_d.drafts).text;
  Alcotest.(check bool) "Composer 7890[] opens 0 overlays" true
    (Option.is_none m_comp_d.nav.overlay);

  let m_filt =
    {
      base with
      nav = { base.nav with workspace = Nav.Work; filter_focused = true };
      work = Work_store.set_tab Nav.Work_tasks base.work;
    }
  in
  let m_filt_d, _ = type_str m_filt "7890[]" in
  Alcotest.(check string) "Filter bar types literal 7890[]" "7890[]"
    m_filt_d.work.filter_query;
  Alcotest.(check bool) "Filter bar 7890[] keeps Work_tasks and 0 overlays" true
    (Option.is_none m_filt_d.nav.overlay
     && Nav.equal_work_tab m_filt_d.work.active_tab Nav.Work_tasks);

  let m_pal, _ = Palette_search.open_palette base Model.Palette_commands in
  let m_pal_d, _ = type_str m_pal "7890[]" in
  Alcotest.(check string) "Palette types literal 7890[]" "7890[]"
    m_pal_d.palette.query;
  Alcotest.(check bool) "Palette stays Palette on 7890[]" true
    (Option.equal Nav.equal_overlay m_pal_d.nav.overlay (Some Nav.Palette));

  let m_inl, _ = Nav_forms.open_inline_modal base (Nav.Gate_reject "g-1") in
  let m_inl_d, _ = type_str m_inl "7890[]" in
  Alcotest.(check bool) "Inline modal stays open and types 7890[]" true
    (Option.equal Nav.equal_overlay m_inl_d.nav.overlay
       (Some (Nav.Inline_action (Nav.Gate_reject "g-1")))
     &&
     match m_inl_d.inline_modal with
     | Some md -> Text_util.contains_ci ~needle:"7890[]" (Modal_form.modal_field_value ~key:"reason" md)
     | None -> false);

  (* Settings inline field edit: 7890[] types literally, no tab switch / overlay *)
  let m_set_edit =
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_general_ui);
        };
      config =
        {
          base.config with
          active_tab = Nav.Settings_general_ui;
          settings_pane = Config_store.Pane_inspector;
          editing_field_key = Some "tui.sample";
          editing_buffer = "";
        };
    }
  in
  let m_set_d, _ = type_str m_set_edit "7890[]" in
  Alcotest.(check string) "Settings field edit types literal 7890[]" "7890[]"
    m_set_d.config.editing_buffer;
  Alcotest.(check bool) "Settings field edit stays on Settings_general_ui" true
    (Option.equal Nav.equal_overlay m_set_d.nav.overlay
       (Some (Nav.Settings Nav.Settings_general_ui)));

  (* Keeper_config inline field edit: 7890[] types literally, no tab switch / overlay *)
  let m_kc_edit =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_config;
      config =
        {
          base.config with
          editing_field_key = Some "keeper.group";
          editing_buffer = "";
        };
    }
  in
  let m_kc_d, _ = type_str m_kc_edit "7890[]" in
  Alcotest.(check string) "Keeper_config field edit types literal 7890[]" "7890[]"
    m_kc_d.config.editing_buffer;
  Alcotest.(check bool) "Keeper_config field edit keeps Keeper_config and 0 overlays"
    true
    (Option.is_none m_kc_d.nav.overlay && Pane_focus.is_keeper_config_active m_kc_d);

  (* Ask free-text edit: 7890[] types literally, no question switch / overlay *)
  let mq_ft = mk_multi_question_ask () in
  let m_ask_ft0 =
    let m_am =
      Ask_modal_draft.ask_modal_for mq_ft
      |> Ask_modal_draft.ask_modal_select_question 1
      |> Ask_modal_draft.ask_modal_enter_free_text
    in
    {
      base with
      nav = { base.nav with overlay = Some Nav.Ask_answer };
      ask_modal = Some m_am;
    }
  in
  let m_ask_ft_d, _ = type_str m_ask_ft0 "7890[]" in
  Alcotest.(check bool) "Ask free-text types literal 7890[] staying on Q2" true
    (Option.equal Nav.equal_overlay m_ask_ft_d.nav.overlay (Some Nav.Ask_answer)
     &&
     match m_ask_ft_d.ask_modal with
     | Some am ->
         am.question_idx = 1
         && am.editing_free_text
         &&
         (match Ask_modal_draft.ask_modal_current_question am with
         | Some q ->
             String.equal (Ask_modal_draft.ask_question_draft_for am q).free_text
               "7890[]"
         | None -> false)
     | None -> false);

  (* 5. Space ZERO-POST guarantee in Keeper_identity (Dive & Split) + explicit 'a'/'Enter' toggle *)
  let sample_oauth_snap : Wire_keeper_oauth.oauth_attached_tools_snapshot =
    {
      keeper = "alpha";
      providers =
        [
          {
            provider = "openai";
            provider_label = "OpenAI";
            attached = Some true;
            accounts =
              Wire_keeper_oauth.Accounts_listed
                [ Wire_keeper_oauth.Account_held
                    {
                      account = "default";
                      tool_count = 1;
                      login_ended_at = None;
                      shared_by = None;
                    } ];
            app_state_kind = "connected";
            switch = Wire_keeper_oauth.Switch_on;
            also_on = [];
            discovered_at = None;
            tools = [ "search" ];
            problem = None;
          };
        ];
    }
  in
  let m_id_dive =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_identity;
      keeper_context =
        Keeper_context_store.apply_oauth_attached_tools ~observed_at:t0
          ~keeper:"alpha" sample_oauth_snap base.keeper_context;
    }
  in
  let _, cmds_id_space = step m_id_dive (char_key " ") in
  Alcotest.(check bool) "Keeper_identity Space emits ZERO network POSTs" false
    (has_any_http_post cmds_id_space);
  let _, cmds_id_a = step m_id_dive (char_key "a") in
  Alcotest.(check bool) "Keeper_identity 'a' emits Post_oauth_identity_switch" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_oauth_identity_switch _; _ } -> true
         | _ -> false)
       cmds_id_a);
  let _, cmds_id_ent = step m_id_dive (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Keeper_identity Dive Enter emits Post_oauth_identity_switch"
    true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_oauth_identity_switch _; _ } -> true
         | _ -> false)
       cmds_id_ent);
  (* U disconnects the provider on the second press, not the first *)
  let is_oauth_disconnect = function
    | Cmd.Http_post
        {
          req =
            Cmd.Post_oauth_disconnect
              { keeper = "alpha"; provider = "openai"; account = "default" };
          _;
        } ->
        true
    | _ -> false
  in
  let m_id_asked, cmds_id_u1 = step m_id_dive (char_key ~shift:true "U") in
  Alcotest.(check bool) "Keeper_identity first U sends no OAuth disconnect" false
    (has_cmd is_oauth_disconnect cmds_id_u1);
  let _, cmds_id_u2 = step m_id_asked (char_key ~shift:true "U") in
  Alcotest.(check bool) "Keeper_identity second U sends Post_oauth_disconnect"
    true
    (has_cmd is_oauth_disconnect cmds_id_u2);

  (* Embedded Split Keepers pane_index=1 Keeper_identity: Space=0 POSTs, a/Enter=switch *)
  let selected_name =
    match Fleet_roster.selected_keeper_summary base.fleet with
    | Some k -> k.name
    | None -> "alpha"
  in
  let m_id_split =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          pane_index = 1;
          inspector = None;
          sidebar_focused = false;
        };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_identity base.fleet;
      keeper_context =
        Keeper_context_store.apply_oauth_attached_tools ~observed_at:t0
          ~keeper:selected_name
          { sample_oauth_snap with keeper = selected_name }
          base.keeper_context;
    }
  in
  let _, cmds_sp_space = step m_id_split (char_key " ") in
  Alcotest.(check bool) "Keeper_identity Split Space emits ZERO network POSTs"
    false (has_any_http_post cmds_sp_space);
  let _, cmds_sp_a = step m_id_split (char_key "a") in
  Alcotest.(check bool)
    "Keeper_identity Split 'a' emits Post_oauth_identity_switch" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_oauth_identity_switch _; _ } -> true
         | _ -> false)
       cmds_sp_a);
  let _, cmds_sp_ent = step m_id_split (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool)
    "Keeper_identity Split Enter emits Post_oauth_identity_switch" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_oauth_identity_switch _; _ } -> true
         | _ -> false)
       cmds_sp_ent);

  (* The key turns a switch to its other side. A switch that the server could
     not read, or did not say, has none, so neither key asks for a change. *)
  let with_switch switch =
    {
      m_id_dive with
      keeper_context =
        Keeper_context_store.apply_oauth_attached_tools ~observed_at:t0
          ~keeper:"alpha"
          {
            sample_oauth_snap with
            providers =
              List.map
                (fun (p : Wire_keeper_oauth.oauth_attached_provider) -> { p with switch })
                sample_oauth_snap.providers;
          }
          base.keeper_context;
    }
  in
  let asked_for (_, cmds) =
    List.filter_map
      (function
        | Cmd.Http_post { req = Cmd.Post_oauth_identity_switch { enabled; _ }; _ } ->
            Some enabled
        | _ -> None)
      (Cmd.flatten cmds)
  in
  List.iter
    (fun (stand, switch, expected) ->
      List.iter
        (fun (key_name, ev) ->
          Alcotest.(check (list bool))
            (Printf.sprintf "[%s] on a switch that is %s" key_name stand)
            expected
            (asked_for (step (with_switch switch) ev)))
        [ ("a", char_key "a"); ("Enter", mk_key Keymap.Input.Enter) ])
    [
      ("on", Wire_keeper_oauth.Switch_on, [ false ]);
      ("off", Wire_keeper_oauth.Switch_off, [ true ]);
      ("unreadable", Wire_keeper_oauth.Switch_unreadable "the file does not read", []);
      ("without a login", Wire_keeper_oauth.Switch_not_connected, []);
      ("unreported", Wire_keeper_oauth.Switch_unreported, []);
    ];
  (* A service that the server could not read is not called unattached. *)
  let row_of attached =
    let m =
      {
        m_id_dive with
        keeper_context =
          Keeper_context_store.apply_oauth_attached_tools ~observed_at:t0
            ~keeper:"alpha"
            {
              sample_oauth_snap with
              providers =
                List.map
                  (fun (p : Wire_keeper_oauth.oauth_attached_provider) ->
                    { p with attached })
                  sample_oauth_snap.providers;
            }
            base.keeper_context;
      }
    in
    List.filter_map
      (function
        | Keeper_identity_rows.Identity_oauth { attachment; _ } -> Some attachment
        | Keeper_identity_rows.Identity_oauth_account _
        | Keeper_identity_rows.Identity_github -> None)
      (Keeper_identity_rows.keeper_identity_entries m ~name:"alpha")
  in
  Alcotest.(check bool) "attached, unattached and not read are three rows" true
    (row_of (Some true) = [ Keeper_identity_rows.Attached ]
    && row_of (Some false) = [ Keeper_identity_rows.Unattached ]
    && row_of None = [ Keeper_identity_rows.Attachment_unread ]);

  (* 5b. A service held under a second account lists each account on its own
     row; [U] and refresh on an account's row reach that account, and the
     service's row cuts nothing. *)
  let with_accounts accounts =
    let snap =
      {
        sample_oauth_snap with
        providers =
          List.map
            (fun (p : Wire_keeper_oauth.oauth_attached_provider) -> { p with accounts })
            sample_oauth_snap.providers;
      }
    in
    {
      m_id_dive with
      keeper_context =
        Keeper_context_store.apply_oauth_attached_tools ~observed_at:t0
          ~keeper:"alpha" snap base.keeper_context;
    }
  in
  let held ?login_ended_at account tool_count =
    Wire_keeper_oauth.Account_held { account; tool_count; login_ended_at; shared_by = None }
  in
  let row_names (m : Model.t) =
    List.map
      (function
        | Keeper_identity_rows.Identity_oauth { accounts = Keeper_identity_rows.Default_only; _ } -> "service"
        | Keeper_identity_rows.Identity_oauth
            { accounts = Keeper_identity_rows.Account_rows_follow { default_held = true }; _ } ->
            "service:per-account"
        | Keeper_identity_rows.Identity_oauth
            { accounts = Keeper_identity_rows.Account_rows_follow { default_held = false }; _ } ->
            "service:per-account:no-default"
        | Keeper_identity_rows.Identity_oauth { accounts = Keeper_identity_rows.Accounts_unlisted _; _ } ->
            "service:unlisted"
        | Keeper_identity_rows.Identity_oauth_account { account; _ } ->
            Wire_keeper_oauth.oauth_account_name account
        | Keeper_identity_rows.Identity_github -> "github")
      (Keeper_identity_rows.keeper_identity_entries m ~name:"alpha")
  in
  let m_two =
    with_accounts (Wire_keeper_oauth.Accounts_listed [ held "default" 1; held "work" 3 ])
  in
  Alcotest.(check (list string)) "each account of the service has a row"
    [ "service:per-account"; "default"; "work"; "github" ]
    (row_names m_two);
  (* Puts the selection on the row named [row], so a check on what a row does
     fails when the row is not where it is looked for. *)
  let select row (m : Model.t) =
    let names = row_names m in
    let rec index i = function
      | [] -> Alcotest.failf "no %s row in [%s]" row (String.concat "; " names)
      | r :: _ when String.equal r row -> i
      | _ :: rest -> index (i + 1) rest
    in
    let rows =
      List.map Keeper_identity_rows.identity_row_of_entry
        (Keeper_identity_rows.keeper_identity_entries m ~name:"alpha")
    in
    let current =
      Option.value ~default:0
        (Keeper_context_store.identity_row_index ~rows
           (Keeper_context_store.get_keeper ~keeper:"alpha" m.keeper_context).identity_selected)
    in
    {
      m with
      keeper_context =
        Keeper_context_store.move_identity_selection ~keeper:"alpha" ~rows
          ~delta:(index 0 names - current) m.keeper_context;
    }
  in
  let disconnects account = function
    | Cmd.Http_post
        { req = Cmd.Post_oauth_disconnect { provider = "openai"; account = a; _ }; _ } ->
        String.equal a account
    | _ -> false
  in
  let any_disconnect = function
    | Cmd.Http_post { req = Cmd.Post_oauth_disconnect _; _ } -> true
    | _ -> false
  in
  let press_u m = step m (char_key ~shift:true "U") in
  let press_u_twice m = snd (press_u (fst (press_u m))) in
  Alcotest.(check bool) "U twice on the work row disconnects work" true
    (has_cmd (disconnects "work") (press_u_twice (select "work" m_two)));
  Alcotest.(check bool) "U twice on the default row disconnects default" true
    (has_cmd (disconnects "default") (press_u_twice (select "default" m_two)));
  Alcotest.(check bool) "U twice on the service row disconnects nothing" false
    (has_cmd any_disconnect (press_u_twice (select "service:per-account" m_two)));
  (* The first press arms one account; a second press on another asks again. *)
  let armed_on_work, _ = press_u (select "work" m_two) in
  Alcotest.(check bool) "U on work then U on default disconnects nothing" false
    (has_cmd any_disconnect (snd (press_u (select "default" armed_on_work))));
  let refreshes account = function
    | Cmd.Http_post
        { req = Cmd.Post_oauth_identity_refresh { provider = "openai"; account = a; _ }; _ } ->
        String.equal a account
    | _ -> false
  in
  let any_refresh = function
    | Cmd.Http_post { req = Cmd.Post_oauth_identity_refresh _; _ } -> true
    | _ -> false
  in
  let refresh m = snd (Update_actions.execute_action ~now:t0 m Keymap.Refresh) in
  Alcotest.(check bool) "refresh on the work row refreshes work" true
    (has_cmd (refreshes "work") (refresh (select "work" m_two)));
  Alcotest.(check bool) "refresh on the default row refreshes default" true
    (has_cmd (refreshes "default") (refresh (select "default" m_two)));
  Alcotest.(check bool) "refresh on the service row of account rows refreshes none" false
    (has_cmd any_refresh (refresh (select "service:per-account" m_two)));
  (* A default whose catalog does not read gets a row too, so its trouble
     shows and it can be refreshed by name. *)
  let m_default_broken =
    with_accounts
      (Wire_keeper_oauth.Accounts_listed
         [ Wire_keeper_oauth.Account_unreadable { account = "default"; problem = "bad json" } ])
  in
  Alcotest.(check (list string)) "an unreadable default has a row"
    [ "service:per-account"; "default"; "github" ]
    (row_names m_default_broken);
  Alcotest.(check bool) "refresh on an unreadable default row refreshes default" true
    (has_cmd (refreshes "default") (refresh (select "default" m_default_broken)));
  (* Unlisted accounts are not read as default alone: the service's row says
     so, and still reaches default, the account it names. *)
  let m_unlisted = with_accounts (Wire_keeper_oauth.Accounts_unlisted "permission denied") in
  Alcotest.(check (list string)) "an unlisted service keeps one row and says so"
    [ "service:unlisted"; "github" ]
    (row_names m_unlisted);
  Alcotest.(check bool) "U twice on an unlisted service row disconnects default" true
    (has_cmd (disconnects "default") (press_u_twice (select "service:unlisted" m_unlisted)));
  Alcotest.(check bool) "refresh on an unlisted service row refreshes default" true
    (has_cmd (refreshes "default") (refresh (select "service:unlisted" m_unlisted)));
  (* The selection keeps the row it names as replies change the rows: an
     account's row that goes leaves the selection on its own service's row,
     not on whatever row slid into its place; that account coming back does
     not take the highlight; a service that goes leaves nothing selected. The
     fixture has a service on each side of openai, so a selection that only
     slid would land on one of them. *)
  let service ?(accounts = [ held "default" 1 ]) provider :
      Wire_keeper_oauth.oauth_attached_provider =
    {
      (List.hd sample_oauth_snap.providers) with
      provider;
      provider_label = provider;
      accounts = Wire_keeper_oauth.Accounts_listed accounts;
    }
  in
  let reply_with providers (m : Model.t) =
    fst
      (Update.step ~now:t0 m
         (Msg.Http_reply
            {
              epoch = m.epoch;
              reply =
                Msg.Reply_oauth_attached_tools
                  {
                    keeper = "alpha";
                    result = Ok { sample_oauth_snap with providers };
                  };
            }))
  in
  let spread = [ service "anthropic"; service ~accounts:[ held "default" 1; held "work" 3 ] "openai"; service "zoom" ] in
  let folded = [ service "anthropic"; service "openai"; service "zoom" ] in
  let keys (m : Model.t) =
    List.map
      (function
        | Keeper_identity_rows.Identity_oauth { provider; _ } -> provider
        | Keeper_identity_rows.Identity_oauth_account { provider; account; _ } ->
            provider ^ ":" ^ Wire_keeper_oauth.oauth_account_name account
        | Keeper_identity_rows.Identity_github -> "github")
      (Keeper_identity_rows.keeper_identity_entries m ~name:"alpha")
  in
  let selected_key (m : Model.t) =
    match Keeper_identity_rows.selected_identity_entry m ~name:"alpha" with
    | Some (Keeper_identity_rows.Identity_oauth { provider; _ }) -> provider
    | Some (Keeper_identity_rows.Identity_oauth_account { provider; account; _ }) ->
        provider ^ ":" ^ Wire_keeper_oauth.oauth_account_name account
    | Some Keeper_identity_rows.Identity_github -> "github"
    | None -> "none"
  in
  let pick key (m : Model.t) =
    let rows =
      List.map Keeper_identity_rows.identity_row_of_entry (Keeper_identity_rows.keeper_identity_entries m ~name:"alpha")
    in
    let rec index i = function
      | [] -> Alcotest.failf "no %s row in [%s]" key (String.concat "; " (keys m))
      | k :: _ when String.equal k key -> i
      | _ :: rest -> index (i + 1) rest
    in
    let current =
      Option.value ~default:0
        (Keeper_context_store.identity_row_index ~rows
           (Keeper_context_store.get_keeper ~keeper:"alpha" m.keeper_context).identity_selected)
    in
    {
      m with
      keeper_context =
        Keeper_context_store.move_identity_selection ~keeper:"alpha" ~rows
          ~delta:(index 0 (keys m) - current) m.keeper_context;
    }
  in
  let m_spread = reply_with spread m_id_dive in
  Alcotest.(check (list string)) "openai's accounts sit between two services"
    [ "anthropic"; "openai"; "openai:default"; "openai:work"; "zoom"; "github" ]
    (keys m_spread);
  let m_work_folded = reply_with folded (pick "openai:work" m_spread) in
  Alcotest.(check string) "the selection on an account row that goes moves to its service" "openai"
    (selected_key m_work_folded);
  Alcotest.(check string) "the selection below rows that go stays on its row" "zoom"
    (selected_key (reply_with folded (pick "zoom" m_spread)));
  Alcotest.(check string) "the account coming back does not take the selection" "openai"
    (selected_key (reply_with spread m_work_folded));
  let m_zoom_gone =
    reply_with [ service "anthropic"; service "openai" ] (pick "zoom" m_spread)
  in
  Alcotest.(check string) "a service that goes leaves nothing selected" "none"
    (selected_key m_zoom_gone);
  let any_post cmds =
    has_cmd (function Cmd.Http_post _ | Cmd.Http_post_stream _ -> true | _ -> false) cmds
  in
  Alcotest.(check bool) "l with nothing selected sends nothing" false
    (any_post (snd (step m_zoom_gone (char_key "l"))));
  Alcotest.(check string) "a key after the selected service went lands on the first row" "anthropic"
    (selected_key (fst (step m_zoom_gone (mk_key Keymap.Input.Down))));
  (* The first row is at the top of the view, so a move from a row that went
     scrolls back there; the scroll left by the gone row would hide it. *)
  let scrolled =
    Keeper_context_store.move_identity_scroll ~keeper:"alpha" ~max_scroll:10 ~delta:5
      m_zoom_gone.keeper_context
  in
  let rows =
    List.map Keeper_identity_rows.identity_row_of_entry
      (Keeper_identity_rows.keeper_identity_entries m_zoom_gone ~name:"alpha")
  in
  let offset_after_down kc =
    (Keeper_context_store.get_keeper ~keeper:"alpha"
       (Keeper_context_store.move_identity_selection ~keeper:"alpha" ~rows ~max_scroll:10
          ~delta:1 kc))
      .identity_scroll_offset
  in
  Alcotest.(check int) "a move from a row that went scrolls back to the top" 0
    (offset_after_down scrolled);
  Alcotest.(check int) "a move from a row on the tab scrolls with it" 6
    (offset_after_down
       (Keeper_context_store.select_identity_row ~keeper:"alpha"
          (Keeper_context_store.Identity_row_service "anthropic") scrolled));
  Alcotest.(check (list string)) "a service held under work alone says default is not held"
    [ "service:per-account:no-default"; "work"; "github" ]
    (row_names (with_accounts (Wire_keeper_oauth.Accounts_listed [ held "work" 2 ])));
  (* [l] logs default in from its row; another account's login carries a
     name the pending login does not keep, so it sends nothing. *)
  let logs_in = function
    | Cmd.Http_post { req = Cmd.Post_oauth_login { provider = "openai"; _ }; _ } -> true
    | _ -> false
  in
  let press_l m = snd (step m (char_key "l")) in
  Alcotest.(check bool) "l on the default row logs default in" true
    (has_cmd logs_in (press_l (select "default" m_two)));
  Alcotest.(check bool) "l on the work row sends no login" false
    (has_cmd logs_in (press_l (select "work" m_two)));

  (* 6. Space ZERO-POST / ZERO-FETCH guarantee in Keeper_memory (non-Facts-Tree view) *)
  let m_mem_dive =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
    }
  in
  let _, cmds_mem_space = step m_mem_dive (char_key " ") in
  Alcotest.(check int) "Keeper_memory Space emits 0 network cmds outside Facts Tree"
    0 (List.length (Cmd.flatten cmds_mem_space))

let test_keeper_lifecycle_keymap_matrix () =
  Alcotest.(check int) "zero keymap collisions with W and D" 0
    (List.length (Keymap.collisions ()));
  let m0 = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  let has_lifecycle_post cmds =
    has_cmd
      (function
        | Cmd.Http_post { req = Cmd.Post_keeper_lifecycle _; _ } -> true
        | _ -> false)
      cmds
  in
  (* Outside Keepers (1 Pulse, 2 Work, 3 Knowledge, 5 Runtime, 6 Infra): W and D are silent no-ops *)
  List.iter
    (fun digit ->
      let m_ws, _ = step m0 (char_key digit) in
      let _, cmds_w = step m_ws (char_key ~shift:true "W") in
      let m_d, cmds_d = step m_ws (char_key ~shift:true "D") in
      Alcotest.(check bool) ("workspace " ^ digit ^ " ignores W") false
        (has_lifecycle_post cmds_w);
      Alcotest.(check bool) ("workspace " ^ digit ^ " ignores D") false
        (has_lifecycle_post cmds_d || Option.is_some m_d.keeper_stop_armed))
    [ "1"; "2"; "3"; "5"; "6" ];
  (* On 4 Keepers: W dispatches immediately; D arms on 1st press and shuts down on 2nd *)
  let m_k, _ = step m0 (char_key "4") in
  let _, cmds_kw = step m_k (char_key ~shift:true "W") in
  Alcotest.(check bool) "4 Keepers W dispatches lifecycle POST" true
    (has_lifecycle_post cmds_kw);
  let m_kd1, cmds_kd1 = step m_k (char_key ~shift:true "D") in
  Alcotest.(check bool) "4 Keepers 1st D arms without POST" true
    (Option.is_some m_kd1.keeper_stop_armed && not (has_lifecycle_post cmds_kd1));
  let m_kd2, cmds_kd2 = step m_kd1 (char_key ~shift:true "D") in
  Alcotest.(check bool) "4 Keepers 2nd D confirms Keeper_shutdown" true
    (Option.is_none m_kd2.keeper_stop_armed && has_lifecycle_post cmds_kd2);
  let m_k_narrow, _ =
    Update.step ~now:t0 m_k (Msg.Resize { cols = 106; rows = 36 })
  in
  let m_k_narrow_armed, _ = step m_k_narrow (char_key ~shift:true "D") in
  Alcotest.(check bool) "Narrow split 1st D arms stop" true
    (Option.is_some m_k_narrow_armed.keeper_stop_armed);
  (* Palette / Ask modal / Goal_drop inline modal / Composer / Filter / Sidebar / Settings edit / Keeper_config edit isolate BOTH W and D *)
  let m_pal, _ = step m_k (char_key ~ctrl:true "k") in
  let m_with_ask =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Pulse; overlay = None; inspector = None };
      work = Work_store.empty |> Work_store.apply_asks ~observed_at:t0 [ mk_single_ask () ];
    }
    |> Model.rebuild_attention
  in
  let m_ask, _ = step m_with_ask (char_key ~shift:true "Y") in
  Alcotest.(check bool) "precondition: Y on Ask opens Ask_answer modal" true
    (Option.equal Nav.equal_overlay m_ask.nav.overlay (Some Nav.Ask_answer));
  let m_goal_drop, _ =
    Nav_forms.open_inline_modal m_k (Nav.Goal_drop "goal-1")
  in
  let m_comp = { m_k with drafts = Drafts.set_focus true m_k.drafts } in
  let m_filt = { m_k with nav = { m_k.nav with filter_focused = true } } in
  let m_sb = Nav_sidebar.enter_sidebar_focus m_k in
  let m_set_edit =
    {
      m_k with
      nav = { m_k.nav with overlay = Some (Nav.Settings Nav.Settings_general_ui) };
      config =
        {
          m_k.config with
          editing_field_key = Some "server.port";
          editing_buffer = "8935";
          editing_cursor = 4;
        };
    }
  in
  let m_kcfg_edit =
    let m_dive, _ =
      Nav_jump.jump_to_keeper ~preserve_return:false ~zoomed:true
        ~tab:Nav.Keeper_config m_k "alpha"
    in
    {
      m_dive with
      config =
        {
          m_dive.config with
          editing_field_key = Some "keeper.instructions";
          editing_buffer = "hi";
          editing_cursor = 2;
        };
    }
  in
  List.iter
    (fun (label, surf_m) ->
      let m_w, cmds_w = step surf_m (char_key ~shift:true "W") in
      let m_d, cmds_d = step surf_m (char_key ~shift:true "D") in
      Alcotest.(check bool) (label ^ " isolates W (no POST)") false
        (has_lifecycle_post cmds_w);
      Alcotest.(check bool) (label ^ " isolates W (no arm)") true
        (Option.is_none m_w.keeper_stop_armed);
      Alcotest.(check bool) (label ^ " isolates D (no POST)") false
        (has_lifecycle_post cmds_d);
      Alcotest.(check bool) (label ^ " isolates D (no arm)") true
        (Option.is_none m_d.keeper_stop_armed))
    [
      ("Palette", m_pal);
      ("Ask modal", m_ask);
      ("Goal_drop modal", m_goal_drop);
      ("Composer", m_comp);
      ("Filter", m_filt);
      ("Sidebar", m_sb);
      ("Settings edit", m_set_edit);
      ("Keeper_config edit", m_kcfg_edit);
    ]

let test_p1_shortcut_and_classifier_regressions () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let step m kev = Update.step ~now:t0 m (Msg.Key_event kev) in

  (* 1. [d] on Keeper_memory & Knowledge_memory switches to View_diff (never Keeper_purge_confirm). *)
  let m_kmem, _ =
    Nav_jump.jump_to_keeper ~zoomed:true ~tab:Nav.Keeper_memory m0 "alpha"
  in
  let m_kmem_d, _ = step m_kmem (char_key "d") in
  Alcotest.(check bool) "[d] on Keeper_memory switches to View_diff" true
    (Knowledge_state.equal_memory_view_mode m_kmem_d.knowledge.memory_view_mode
       Knowledge_state.View_diff);
  Alcotest.(check bool) "[d] on Keeper_memory does not open Keeper_purge_confirm"
    true (Option.is_none m_kmem_d.nav.overlay);

  let m_know_mem =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; overlay = None; inspector = None };
      knowledge = { m0.knowledge with active_tab = Nav.Knowledge_memory };
    }
  in
  let m_know_d, _ = step m_know_mem (char_key "d") in
  Alcotest.(check bool) "[d] on Knowledge_memory switches to View_diff" true
    (Knowledge_state.equal_memory_view_mode m_know_d.knowledge.memory_view_mode
       Knowledge_state.View_diff);

  (* 2. [D] on Kmem_diff_flow disarms stale keeper_stop_armed and pins diff range. *)
  let m_diff_armed =
    {
      m_kmem with
      keeper_stop_armed = Some ("alpha", t0);
      knowledge =
        {
          m_kmem.knowledge with
          keeper_memory_subview = Knowledge_state.Kmem_diff_flow;
        };
    }
  in
  let m_after_pin, _ = step m_diff_armed (char_key ~shift:true "D") in
  Alcotest.(check bool) "[D] on Kmem_diff_flow disarms stale keeper_stop_armed"
    true (Option.is_none m_after_pin.keeper_stop_armed);

  (* 3. Approval Strip [Y] on Artifacts & [J] on zoomed Goal take priority over contextual intercepts. *)
  let m_art_ask =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; overlay = None; inspector = None };
      knowledge = { m0.knowledge with active_tab = Nav.Knowledge_artifacts };
      work = Work_store.empty |> Work_store.apply_asks ~observed_at:t0 [ mk_single_ask () ];
    }
    |> Model.rebuild_attention
  in
  let m_art_y, _ = step m_art_ask (char_key ~shift:true "Y") in
  Alcotest.(check bool) "[Y] on Artifacts with Ask active opens Ask_answer modal"
    true (Option.equal Nav.equal_overlay m_art_y.nav.overlay (Some Nav.Ask_answer));

  let m_goal_ask, _ = Nav_jump.jump_to_goal ~zoomed:true m_art_ask "goal-1" in
  let m_goal_j, _ = step m_goal_ask (char_key ~shift:true "J") in
  Alcotest.(check bool) "[J] on zoomed Goal with Ask active teleports instead of scrolling"
    true
    (Option.equal Nav.equal_overlay m_goal_j.nav.overlay (Some Nav.Ask_answer));

  (* 4. [v] on Work > Tasks cycles task_status_filter matching the [v/Space] hint. *)
  let m_tasks =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work; overlay = None; inspector = None };
      work = { m0.work with active_tab = Nav.Work_tasks };
    }
  in
  let m_tasks_v, _ = step m_tasks (char_key "v") in
  Alcotest.(check bool) "[v] on Work > Tasks cycles task_status_filter" true
    (m_tasks_v.work.task_status_filter <> m_tasks.work.task_status_filter);

  (* 5. Keymap.Open_external_editor handles Knowledge_wiki zoomed (from Palette). *)
  let m0_wiki =
    {
      m0 with
      knowledge =
        m0.knowledge
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0
             {
               pages_total = 1;
               pages = [ mk_wiki_summary ~slug:"handbook" ~title:"Handbook" ];
               lint = empty_wiki_lint;
             };
    }
  in
  let m_wiki, _ =
    Nav_jump.jump_to_knowledge_wiki ~zoomed:true m0_wiki "handbook"
  in
  let _, wiki_cmds =
    Update_actions.execute_action ~now:t0 m_wiki Keymap.Open_external_editor
  in
  Alcotest.(check bool) "Open_external_editor emits Edit_wiki_page on zoomed Knowledge_wiki"
    true
    (List.exists
       (function
         | Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "handbook") -> true
         | _ -> false)
       (Cmd.flatten wiki_cmds));

  let runtime = { m0 with nav = { m0.nav with workspace = Nav.Runtime } } in
  let opens_runtime_editor model =
    let _, cmds = step model (char_key ~ctrl:true "e") in
    List.exists
      (function
        | Cmd.Open_editor_escape_hatch Cmd.Edit_runtime_toml -> true
        | _ -> false)
      (Cmd.flatten cmds)
  in
  Alcotest.(check bool) "Ctrl+E opens the Runtime editor for an account Admin" true
    (opens_runtime_editor runtime);
  Alcotest.(check bool) "Ctrl+E denies Runtime editing for an account Admin PAT" false
    (opens_runtime_editor { runtime with auth_session = Rbac.admin_pat });
  Alcotest.(check bool) "Ctrl+E denies Runtime editing for an account Worker" false
    (opens_runtime_editor { runtime with auth_session = Rbac.worker_session });
  let can_show_runtime_editor auth_session overlay =
    let model =
      { runtime with auth_session; nav = { runtime.nav with overlay = Some overlay } }
    in
    Rbac_policy.can_run_keymap_action_in_model model Keymap.Open_external_editor
  in
  let editor_discovery_overlays = [ Nav.Palette; Nav.Help ] in
  Alcotest.(check bool) "Runtime editor is available in Palette and Help for an account Admin" true
    (List.for_all (can_show_runtime_editor runtime.auth_session) editor_discovery_overlays);
  Alcotest.(check bool) "Runtime editor is hidden from an account Worker in Palette and Help" false
    (List.exists (can_show_runtime_editor Rbac.worker_session) editor_discovery_overlays);

  let cases =
    Infra_store.
      [ "keeper.tool_exec", Activity_tool_call
      ; "tool.called", Activity_tool_call
      ; "keeper.turn_completed", Activity_turn_complete
      ; "keeper.turn_blocked", Activity_turn_complete
      ; "keeper.turn_input_required", Activity_turn_complete
      ; "keeper.turn_cancelled", Activity_turn_complete
      ; "keeper.turn_skipped", Activity_turn_complete
      ; "tool.execute", Activity_other
      ; "turn.completed", Activity_other
      ; "keeper.turn_started", Activity_other
      ; "TOOL.CALLED", Activity_other
      ; " tool.called ", Activity_other
      ; "board.posted", Activity_other
      ]
  in
  let wire_rows =
    List.mapi
      (fun i (kind, _) ->
        `Assoc
          [ "seq", `Int (i + 1)
          ; "ts_ms", `Int (1795254000000 + (i * 1000))
          ; "ts_iso", `String "2026-11-23T08:00:00Z"
          ; "kind", `String kind
          ])
      cases
  in
  let events =
    match Wire_infra.decode_activity_events_page (`Assoc [ "events", `List wire_rows ]) with
    | Ok decoded -> decoded
    | Error error -> Alcotest.fail error
  in
  let inf = Infra_store.apply_activity_events_backfill events Infra_store.empty in
  List.iter
    (fun (name, expected) ->
      let row =
        List.find_opt
          (fun (r : Infra_store.activity_row) -> String.equal r.summary name)
          inf.activity_events
      in
      match row with
      | Some row -> Alcotest.(check bool) name true (expected = row.kind)
      | None -> Alcotest.failf "missing activity event %S" name)
    cases

let test_batch_d_toast_tag_ime_and_keymap_ssot () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let m0 = populated_model ~with_attention:false () in
  let step m kev = Update.step ~now:t0 m (Msg.Key_event kev) in
  let toast_tag_is expected (m : Model.t) =
    match m.toast with
    | Some t -> (
        match t.tag, expected with
        | Model.Toast_generic, Model.Toast_generic
        | Model.Toast_quit_arm, Model.Toast_quit_arm
        | Model.Toast_keeper_stop_arm, Model.Toast_keeper_stop_arm ->
            true
        | ( Model.Toast_generic
          , (Model.Toast_quit_arm | Model.Toast_keeper_stop_arm) )
        | ( Model.Toast_quit_arm
          , (Model.Toast_generic | Model.Toast_keeper_stop_arm) )
        | ( Model.Toast_keeper_stop_arm
          , (Model.Toast_generic | Model.Toast_quit_arm) ) ->
            false)
    | None -> false
  in

  (* 1. Typed toast_tag SSOT: disarm_quit and disarm_keeper_stop only clear their own arm toast. *)
  let m_q1, _ = step m0 (char_key ~ctrl:true "q") in
  Alcotest.(check bool)
    "1st Ctrl+Q arms quit with Toast_quit_arm and SSOT message" true
    (Option.is_some m_q1.quit_armed_at
     && toast_tag_is Model.Toast_quit_arm m_q1
     &&
     match m_q1.toast with
     | Some t -> Say.equal t.message Armed_actions.quit_arm_toast_message
     | None -> false);
  let m_q_disarmed = Armed_actions.disarm_quit m_q1 in
  Alcotest.(check bool) "disarm_quit clears quit_armed_at and Toast_quit_arm"
    true
    (Option.is_none m_q_disarmed.quit_armed_at
     && Option.is_none m_q_disarmed.toast);
  let m_q_generic =
    Model.with_toast ~now:t0 ~level:Model.Toast_info
      (Say.make ~ko:"일반 알림" ~en:"Generic notice")
      m_q1
  in
  let m_q_keep = Armed_actions.disarm_quit m_q_generic in
  Alcotest.(check bool)
    "disarm_quit clears quit_armed_at while preserving Toast_generic" true
    (Option.is_none m_q_keep.quit_armed_at
     && toast_tag_is Model.Toast_generic m_q_keep);

  let m_k_view =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Keepers; overlay = None; inspector = None };
    }
  in
  let m_stop1, _ = step m_k_view (char_key ~shift:true "D") in
  Alcotest.(check bool) "1st [D] arms keeper_stop with Toast_keeper_stop_arm"
    true
    (Option.is_some m_stop1.keeper_stop_armed
     && toast_tag_is Model.Toast_keeper_stop_arm m_stop1);
  let m_stop_disarmed = Armed_actions.disarm_keeper_stop m_stop1 in
  Alcotest.(check bool)
    "disarm_keeper_stop clears keeper_stop_armed and Toast_keeper_stop_arm" true
    (Option.is_none m_stop_disarmed.keeper_stop_armed
     && Option.is_none m_stop_disarmed.toast);
  let m_stop_generic =
    Model.with_toast ~now:t0 ~level:Model.Toast_warning
      (Say.make ~ko:"다른 경고" ~en:"Other warning")
      m_stop1
  in
  let m_stop_keep = Armed_actions.disarm_keeper_stop m_stop_generic in
  Alcotest.(check bool)
    "disarm_keeper_stop clears keeper_stop_armed while preserving Toast_generic"
    true
    (Option.is_none m_stop_keep.keeper_stop_armed
     && toast_tag_is Model.Toast_generic m_stop_keep);
  let m_stop_with_quit_toast =
    Model.with_toast ~now:t0 ~tag:Model.Toast_quit_arm
      ~level:Model.Toast_warning Armed_actions.quit_arm_toast_message m_stop1
  in
  Alcotest.(check bool) "disarm_keeper_stop does not clear Toast_quit_arm" true
    (toast_tag_is Model.Toast_quit_arm
       (Armed_actions.disarm_keeper_stop m_stop_with_quit_toast));

  (* 2. Keymap.replay_ime_event preserves Shift on Korean 2-bulsik jamo and feeds pre_dispatch. *)
  let check_ime label ev expected_char =
    let replayed = Keymap.replay_ime_event ev in
    Alcotest.(check bool) label true
      (Keymap.Input.equal_key_event replayed
         {
           Keymap.Input.key = Keymap.Input.Char expected_char;
           mods = Keymap.Input.no_mods;
         })
  in
  check_ime "IME Shift+ㅓ -> J" (char_key ~shift:true "ㅓ") "J";
  check_ime "IME Shift+ㅏ -> K" (char_key ~shift:true "ㅏ") "K";
  check_ime "IME Shift+ㅡ -> M" (char_key ~shift:true "ㅡ") "M";
  check_ime "IME Shift+ㅇ -> D" (char_key ~shift:true "ㅇ") "D";
  check_ime "IME unshifted ㅓ -> j" (char_key "ㅓ") "j";
  check_ime "IME double-consonant ㅃ -> Q" (char_key "ㅃ") "Q";

  let m_art =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; overlay = None; inspector = None };
      knowledge = { m0.knowledge with active_tab = Nav.Knowledge_artifacts };
    }
  in
  let m_art_m, _ = step m_art (char_key ~shift:true "ㅡ") in
  Alcotest.(check bool)
    "Korean IME Shift+ㅡ (M) on Artifacts opens Media_viewer" true
    (Option.equal Nav.equal_overlay m_art_m.nav.overlay
       (Some (Nav.System_gate Nav.Media_viewer)));

  let m_kmem, _ =
    Nav_jump.jump_to_keeper ~zoomed:true ~tab:Nav.Keeper_memory m0 "alpha"
  in
  let m_kmem_diff =
    {
      m_kmem with
      keeper_stop_armed = Some ("alpha", t0);
      knowledge =
        {
          m_kmem.knowledge with
          keeper_memory_subview = Knowledge_state.Kmem_diff_flow;
        };
    }
  in
  let m_kmem_pin, _ = step m_kmem_diff (char_key ~shift:true "ㅇ") in
  Alcotest.(check bool)
    "Korean IME Shift+ㅇ (D) on Kmem_diff_flow disarms stale keeper_stop_armed"
    true (Option.is_none m_kmem_pin.keeper_stop_armed);

  let m_chat, _ =
    Nav_jump.jump_to_keeper ~zoomed:true ~tab:Nav.Keeper_chat m0 "alpha"
  in
  let m_chat_unfocused =
    { m_chat with drafts = Drafts.set_focus false m_chat.drafts }
  in
  let m_chat_ko, _ = step m_chat_unfocused (char_key "ㅎ") in
  Alcotest.(check bool)
    "Pillar 3 preserved: Korean input in unfocused Keeper_chat focuses composer"
    true
    (Drafts.is_focused m_chat_ko.drafts
     && String.equal (Drafts.current_draft m_chat_ko.drafts).text "ㅎ");

  (* 3. Delete_selected delegates to Pane_focus.is_keeper_config_active on Keepers pane 1. *)
  let m_kcfg_split =
    {
      m_k_view with
      nav = { m_k_view.nav with pane_index = 1 };
      fleet = { m_k_view.fleet with keeper_dive_tab = Nav.Keeper_config };
    }
  in
  let m_kcfg_d, _ = step m_kcfg_split (char_key "d") in
  Alcotest.(check bool)
    "[d] on Keepers split Keeper_config pane 1 never opens Keeper_purge_confirm"
    true (Option.is_none m_kcfg_d.nav.overlay)

let test_batch_f2_live_contextual_hotkeys_preserved () =
  let t0 = Clock.Mono.of_ns 5_000_000_000L in
  let m0 = populated_model ~with_attention:false () in
  let step m kev = Update.step ~now:t0 m (Msg.Key_event kev) in

  (* 1. [A] on Knowledge > Memory and Keepers > Keeper_memory delegates to Open_memory_recovery. *)
  let m_kmem =
    {
      m0 with
      nav =
        { m0.nav with workspace = Nav.Knowledge; overlay = None; inspector = None };
      knowledge = { m0.knowledge with active_tab = Nav.Knowledge_memory };
    }
  in
  let m_kmem_a, _ = step m_kmem (char_key ~shift:true "A") in
  Alcotest.(check bool)
    "[A] on Knowledge > Memory opens Nav.Memory_act_form" true
    (Option.equal Nav.equal_overlay m_kmem_a.nav.overlay
       (Some (Nav.Inline_action Nav.Memory_act_form)));

  let m_k_mem =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          pane_index = 1;
          overlay = None;
          inspector = None;
        };
      fleet = { m0.fleet with keeper_dive_tab = Nav.Keeper_memory };
    }
  in
  let m_k_mem_a, _ = step m_k_mem (char_key ~shift:true "A") in
  Alcotest.(check bool)
    "[A] on Keepers > Keeper_memory pane 1 opens Nav.Memory_act_form" true
    (Option.equal Nav.equal_overlay m_k_mem_a.nav.overlay
       (Some (Nav.Inline_action Nav.Memory_act_form)));

  (* 2. Ctrl+E on zoomed Knowledge > Wiki delegates to Keymap.Open_external_editor. *)
  let m0_wiki =
    {
      m0 with
      knowledge =
        m0.knowledge
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0
             {
               pages_total = 1;
               pages = [ mk_wiki_summary ~slug:"handbook" ~title:"Handbook" ];
               lint = empty_wiki_lint;
             };
    }
  in
  let m_wiki, _ =
    Nav_jump.jump_to_knowledge_wiki ~zoomed:true m0_wiki "handbook"
  in
  let _, wiki_cmds = step m_wiki (char_key ~ctrl:true "e") in
  Alcotest.(check bool) "Ctrl+E on zoomed Knowledge > Wiki emits Edit_wiki_page" true
    (List.exists
       (function
         | Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "handbook") -> true
         | _ -> false)
       (Cmd.flatten wiki_cmds));

  (* 3. [C] on Work > Inbox jumps to Keepers > Keeper_chat. *)
  let m_inbox =
    let base = populated_model ~with_attention:true () in
    {
      base with
      nav = { base.nav with workspace = Nav.Work; overlay = None; inspector = None };
      work =
        {
          base.work with
          active_tab = Nav.Work_inbox;
          inbox_subview = Work_store.Inbox_queue;
        };
    }
  in
  let m_inbox_c, _ = step m_inbox (char_key ~shift:true "C") in
  Alcotest.(check bool) "[C] on Work > Inbox jumps to Keepers > Keeper_chat"
    true
    (Nav.equal_workspace m_inbox_c.nav.workspace Nav.Keepers
     && Nav.equal_keeper_tab m_inbox_c.fleet.keeper_dive_tab Nav.Keeper_chat)

let test_r2_pr6_styled_lines_zoom_and_dispatch () =
  let is_tone expected (ln : Detail_text.styled_line) =
    match (expected, ln.tone) with
    | Detail_text.Line_plain, Detail_text.Line_plain
    | Detail_text.Line_selected, Detail_text.Line_selected
    | Detail_text.Line_section, Detail_text.Line_section
    | Detail_text.Line_ok, Detail_text.Line_ok
    | Detail_text.Line_warn, Detail_text.Line_warn
    | Detail_text.Line_error, Detail_text.Line_error
    | Detail_text.Line_accent, Detail_text.Line_accent ->
        true
    | ( Detail_text.Line_plain
      , ( Detail_text.Line_selected | Detail_text.Line_section
        | Detail_text.Line_ok | Detail_text.Line_warn | Detail_text.Line_error
        | Detail_text.Line_accent ) )
    | ( Detail_text.Line_selected
      , ( Detail_text.Line_plain | Detail_text.Line_section
        | Detail_text.Line_ok | Detail_text.Line_warn | Detail_text.Line_error
        | Detail_text.Line_accent ) )
    | ( Detail_text.Line_section
      , ( Detail_text.Line_plain | Detail_text.Line_selected
        | Detail_text.Line_ok | Detail_text.Line_warn | Detail_text.Line_error
        | Detail_text.Line_accent ) )
    | ( Detail_text.Line_ok
      , ( Detail_text.Line_plain | Detail_text.Line_selected
        | Detail_text.Line_section | Detail_text.Line_warn
        | Detail_text.Line_error | Detail_text.Line_accent ) )
    | ( Detail_text.Line_warn
      , ( Detail_text.Line_plain | Detail_text.Line_selected
        | Detail_text.Line_section | Detail_text.Line_ok | Detail_text.Line_error
        | Detail_text.Line_accent ) )
    | ( Detail_text.Line_error
      , ( Detail_text.Line_plain | Detail_text.Line_selected
        | Detail_text.Line_section | Detail_text.Line_ok | Detail_text.Line_warn
        | Detail_text.Line_accent ) )
    | ( Detail_text.Line_accent
      , ( Detail_text.Line_plain | Detail_text.Line_selected
        | Detail_text.Line_section | Detail_text.Line_ok | Detail_text.Line_warn
        | Detail_text.Line_error ) ) ->
        false
  in
  (* 1. keeper_logs_lines emits typed tones and prevents untrusted "──" spoofing *)
  let kc_logs =
    Keeper_context_store.empty
    |> Keeper_context_store.toggle_logs_subview ~keeper:"alpha"
    |> Keeper_context_store.apply_sandbox_logs ~observed_at:t0 ~keeper:"alpha"
         {
           Wire_keeper_metrics.keeper = "alpha";
           backend = Some "ssh";
           state = "ok";
           reason = None;
           tail = 50;
           instances =
             [
               {
                 instance_id = "inst-1";
                 instance_name = "sb-1";
                 running = Some true;
                 stdout = "── spoofed header\nplain line";
                 stderr = "── spoofed err";
                 error = Some "sandbox failed";
               };
             ];
         }
  in
  let ks_logs = Keeper_context_store.get_keeper ~keeper:"alpha" kc_logs in
  let log_lines = Keeper_detail_lines.keeper_logs_lines ~width:60 ~name:"alpha" ks_logs in
  Alcotest.(check bool) "keeper_logs_lines tags [stdout] as Line_ok" true
    (List.exists
       (fun (ln : Detail_text.styled_line) ->
         String.equal ln.text "  [stdout]" && is_tone Detail_text.Line_ok ln)
       log_lines);
  Alcotest.(check bool) "keeper_logs_lines tags [stderr] as Line_warn" true
    (List.exists
       (fun (ln : Detail_text.styled_line) ->
         String.equal ln.text "  [stderr]" && is_tone Detail_text.Line_warn ln)
       log_lines);
  Alcotest.(check bool) "keeper_logs_lines tags error as Line_error" true
    (List.exists
       (fun (ln : Detail_text.styled_line) ->
         String.equal ln.text "  error: sandbox failed"
         && is_tone Detail_text.Line_error ln)
       log_lines);
  Alcotest.(check bool) "untrusted stdout starting with ── stays Line_plain" true
    (List.exists
       (fun (ln : Detail_text.styled_line) ->
         String.equal ln.text "  ── spoofed header"
         && is_tone Detail_text.Line_plain ln)
       log_lines);
  (* 2. keeper_identity_lines keeps wrapped '>' output lines Line_plain *)
  let m0 = populated_model ~with_attention:true () in
  let kc_id =
    m0.keeper_context
    |> Keeper_context_store.start_github_login ~keeper:"alpha"
    |> Keeper_context_store.append_github_login_output ~keeper:"alpha"
         ~line:"prefix_words_wrap_here >spoofed_selection"
  in
  let m_id = { m0 with keeper_context = kc_id } in
  let id_lines = Keeper_identity_rows.keeper_identity_lines ~width:24 ~name:"alpha" m_id in
  let selected_lines =
    List.filter (is_tone Detail_text.Line_selected) id_lines
  in
  Alcotest.(check int) "exactly 1 selected identity row" 1
    (List.length selected_lines);
  Alcotest.(check bool) "wrapped > output line is not Line_selected" false
    (List.exists
       (fun (ln : Detail_text.styled_line) ->
         String.starts_with ~prefix:">spoofed" ln.text
         && is_tone Detail_text.Line_selected ln)
       id_lines);
  (* 3. uses_keeper_split stays true when zoomed=true but can_zoom_current_view=false *)
  let m_empty_zoomed =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Keepers; zoomed = true; overlay = None; inspector = None };
      fleet = { m0.fleet with keepers = Observed.known ~observed_at:t0 []; selected_keeper = None };
    }
  in
  Alcotest.(check bool) "can_zoom_current_view false on empty keepers" false
    (Model.can_zoom_current_view m_empty_zoomed);
  Alcotest.(check bool) "uses_keeper_split true when stale zoomed=true on empty keepers"
    true
    (Model.uses_keeper_split ~width:120 m_empty_zoomed);
  (* 4. Keeper_config idle J falls through to Teleport_blocked; Delete_selected triggers dry-run *)
  let m_cfg =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          pane_index = 1;
          zoomed = false;
          overlay = None;
          inspector = None;
        };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_config m0.fleet;
    }
  in
  let m_cfg_j, _ = step m_cfg (char_key ~shift:true "J") in
  Alcotest.(check bool) "Keeper_config idle J teleports instead of being shadowed"
    true
    (not (Nav.equal_workspace m_cfg_j.nav.workspace Nav.Keepers)
     || not
          (Nav.equal_keeper_tab m_cfg_j.fleet.keeper_dive_tab Nav.Keeper_config));
  let m_cfg_del, _ =
    Update_actions.execute_action ~now:t0 m_cfg Keymap.Delete_selected
  in
  Alcotest.(check bool) "Delete_selected on Keeper_config runs dry-run handler"
    true
    (Option.is_some m_cfg_del.toast);
  (* 5. Open_external on Keeper_trace pane 0 (roster focus) does not open File_inspector *)
  let m_trace_p0 =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          pane_index = 0;
          zoomed = false;
          overlay = None;
          inspector = None;
        };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace m0.fleet;
    }
  in
  let m_trace_open, _ =
    Update_actions.execute_action ~now:t0 m_trace_p0 Keymap.Open_external
  in
  Alcotest.(check bool) "Open_external on Keeper_trace pane 0 stays out of File_inspector"
    true
    (Option.is_none (Model.active_inspector m_trace_open));
  (* 6. Pop_back zoom exit via Nav_enter.unzoom_view clears transient json/vote state & restores pane *)
  let m_zoomed_pop =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
          pre_zoom_pane_index = Some 1;
          pane_index = 0;
          json_scroll_offset = 12;
          overlay = None;
          inspector = None;
        };
      infra = { m0.infra with show_raw_json = true };
      knowledge =
        {
          m0.knowledge with
          armed_vote = Some (Knowledge_state.Vote_post "post-1", `Up);
        };
    }
  in
  let m_unzoomed, _ =
    Update_actions.execute_action ~now:t0 m_zoomed_pop Keymap.Pop_back_or_close
  in
  Alcotest.(check bool) "Pop_back unzooms zoomed view" false m_unzoomed.nav.zoomed;
  Alcotest.(check int) "Pop_back zoom exit resets json_scroll_offset" 0
    m_unzoomed.nav.json_scroll_offset;
  Alcotest.(check bool) "Pop_back zoom exit resets show_raw_json" false
    m_unzoomed.infra.show_raw_json;
  Alcotest.(check bool) "Pop_back zoom exit clears armed_vote" true
    (Option.is_none m_unzoomed.knowledge.armed_vote);
  Alcotest.(check int) "Pop_back zoom exit restores pre_zoom_pane_index" 1
    m_unzoomed.nav.pane_index

let test_knowledge_multi_doc_tabs_keymap_and_isolation () =
  (* 1. Zero collisions across all scopes and RBAC allows doc-tab actions *)
  Alcotest.(check int) "Keymap.collisions () = 0 with doc-tab bindings" 0
    (List.length (Keymap.collisions ()));
  Alcotest.(check bool) "RBAC allows Cycle_doc_tab Prev" true
    (Rbac_policy.can_run_keymap_action Rbac.admin_session
       (Keymap.Cycle_doc_tab Keymap.Prev));
  Alcotest.(check bool) "RBAC allows Cycle_doc_tab Next" true
    (Rbac_policy.can_run_keymap_action Rbac.admin_session
       (Keymap.Cycle_doc_tab Keymap.Next));
  Alcotest.(check bool) "RBAC allows Close_doc_tab" true
    (Rbac_policy.can_run_keymap_action Rbac.admin_session
       Keymap.Close_doc_tab);
  (* 2. Wiki doc tabs: ( / ) cycle & fetch Get_wiki_page; w / Ctrl+W close *)
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  let wiki_idx : Wire_wiki.wiki_index =
    {
      pages_total = 3;
      pages =
        [
          mk_wiki_summary ~slug:"alpha-doc" ~title:"Alpha Doc";
          mk_wiki_summary ~slug:"beta-doc" ~title:"Beta Doc";
          mk_wiki_summary ~slug:"gamma-doc" ~title:"Gamma Doc";
        ];
      lint = empty_wiki_lint;
    }
  in
  let mk_art id title rev : Wire_artifacts.artifact_entry =
    {
      id;
      revision = rev;
      title;
      summary = "Summary " ^ id;
      author = "alpha";
      created_at_unix = 1700000000.0;
      body = { sha256 = "sha-" ^ id; bytes = 64; mime = "text/markdown" };
    }
  in
  let k_wiki =
    Knowledge_state.empty
    |> Knowledge_store.set_tab Nav.Knowledge_wiki
    |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0 wiki_idx
    |> Knowledge_documents_store.select_wiki_slug ~slug:"alpha-doc"
    |> Knowledge_documents_store.select_wiki_slug ~slug:"beta-doc"
  in
  let m_wiki =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Knowledge;
          pane_index = 0;
          zoomed = false;
          overlay = None;
          inspector = None;
        };
      knowledge = k_wiki;
    }
  in
  let m_prev, cmds_prev = step m_wiki (char_key "(") in
  Alcotest.(check (option string)) "'(' cycles active Wiki tab to alpha-doc"
    (Some "alpha-doc")
    (Option.map Knowledge_state.doc_tab_id
       (Knowledge_documents_store.active_doc_tab_for Nav.Knowledge_wiki m_prev.knowledge));
  Alcotest.(check bool) "'(' emits Get_wiki_page for alpha-doc" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "alpha-doc" }; _ } ->
             true
         | _ -> false)
       cmds_prev);
  let m_next, cmds_next = step m_prev (char_key ")") in
  Alcotest.(check (option string)) "')' cycles active Wiki tab back to beta-doc"
    (Some "beta-doc")
    (Option.map Knowledge_state.doc_tab_id
       (Knowledge_documents_store.active_doc_tab_for Nav.Knowledge_wiki m_next.knowledge));
  Alcotest.(check bool) "')' emits Get_wiki_page for beta-doc" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "beta-doc" }; _ } ->
             true
         | _ -> false)
       cmds_next);
  let m_close_w, cmds_close_w = step m_next (char_key "w") in
  Alcotest.(check (list string)) "'w' closes active Wiki tab beta-doc"
    [ "alpha-doc" ]
    (List.map Knowledge_state.doc_tab_id
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki
          m_close_w.knowledge));
  Alcotest.(check bool) "'w' fallback emits Get_wiki_page for alpha-doc" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "alpha-doc" }; _ } ->
             true
         | _ -> false)
       cmds_close_w);
  let m_close_ctrl_w, cmds_close_last =
    step m_close_w (char_key ~ctrl:true "w")
  in
  Alcotest.(check int) "'Ctrl+W' closes final Wiki tab" 0
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki
          m_close_ctrl_w.knowledge));
  Alcotest.(check int) "closing final Wiki tab emits 0 fetch cmds" 0
    (List.length (Cmd.flatten cmds_close_last));
  (* 3. Artifacts doc tabs: ( / Ctrl+W cycle, close, and emit Get_artifact_detail *)
  let k_art =
    Knowledge_state.empty
    |> Knowledge_store.set_tab Nav.Knowledge_artifacts
    |> Knowledge_documents_store.apply_artifacts ~observed_at:t0
         [ mk_art "art-1" "First Report" 1; mk_art "art-2" "Second Report" 2 ]
    |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:"art-1"
    |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:"art-2"
  in
  let m_art = { m_wiki with knowledge = k_art } in
  let m_art_prev, cmds_art_prev = step m_art (char_key "(") in
  Alcotest.(check (option string)) "'(' cycles Artifacts tab to art-1"
    (Some "art-1")
    (Option.map Knowledge_state.doc_tab_id
       (Knowledge_documents_store.active_doc_tab_for Nav.Knowledge_artifacts
          m_art_prev.knowledge));
  Alcotest.(check bool) "'(' emits Get_artifact_detail for art-1 rev 1" true
    (has_cmd
       (function
         | Cmd.Http_get
             {
               req = Cmd.Get_artifact_detail { id = "art-1"; revision = Some 1 };
               _;
             } ->
             true
         | _ -> false)
       cmds_art_prev);
  let m_art_closed, cmds_art_closed =
    step m_art_prev (char_key ~ctrl:true "w")
  in
  Alcotest.(check (list string)) "'Ctrl+W' closes art-1 and activates art-2"
    [ "art-2" ]
    (List.map Knowledge_state.doc_tab_id
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_artifacts
          m_art_closed.knowledge));
  Alcotest.(check bool) "'Ctrl+W' fallback emits Get_artifact_detail for art-2"
    true
    (has_cmd
       (function
         | Cmd.Http_get
             {
               req = Cmd.Get_artifact_detail { id = "art-2"; revision = Some 2 };
               _;
             } ->
             true
         | _ -> false)
       cmds_art_closed);
  (* 4. Scope isolation: Memory 'w' still cycles memory_diff_window *)
  let m_mem =
    {
      m_wiki with
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory m_wiki.knowledge;
    }
  in
  let m_mem_w, _ = step m_mem (char_key "w") in
  Alcotest.(check bool) "'w' on Knowledge_memory cycles memory_diff_window" true
    (Knowledge_state.equal_memory_diff_window
       m_mem_w.knowledge.memory_diff_window Knowledge_state.Window_7d);
  Alcotest.(check int) "'w' on Knowledge_memory preserves open Wiki tabs" 2
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki m_mem_w.knowledge));
  (* 5. Scope isolation: Composer-focused Ctrl+W kills word, never closes Wiki tab *)
  let m_comp =
    {
      m_wiki with
      drafts =
        m_wiki.drafts
        |> Drafts.set_focus true
        |> Drafts.set_current_text "hello world";
    }
  in
  let m_comp_w, _ = step m_comp (char_key ~ctrl:true "w") in
  Alcotest.(check int) "Composer Ctrl+W preserves Wiki doc tabs" 2
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki
          m_comp_w.knowledge));
  Alcotest.(check string) "Composer Ctrl+W kills last word" "hello "
    (Drafts.current_draft m_comp_w.drafts).text;
  (* 6. Scope isolation: filter, sidebar, overlay, and inspector block doc-tab keys *)
  let m_filter =
    { m_wiki with nav = { m_wiki.nav with filter_focused = true } }
  in
  let m_filter_w, _ = step m_filter (char_key ~ctrl:true "w") in
  Alcotest.(check int) "Filter focus blocks Ctrl+W tab close" 2
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki
          m_filter_w.knowledge));
  let m_sidebar = Nav_sidebar.enter_sidebar_focus m_wiki in
  let m_sidebar_w, _ = step m_sidebar (char_key "w") in
  Alcotest.(check int) "Sidebar focus blocks 'w' tab close" 2
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki
          m_sidebar_w.knowledge));
  let m_ov, _ = Nav_open.open_overlay m_wiki Nav.Help in
  let m_ov_w, _ = step m_ov (char_key "w") in
  Alcotest.(check int) "Overlay open blocks 'w' tab close" 2
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki m_ov_w.knowledge));
  let m_insp, _ =
    Nav_open.open_inspector m_wiki (Nav.Tool_inspector "masc_status")
  in
  let m_insp_w, _ = step m_insp (char_key "w") in
  Alcotest.(check int) "Inspector open blocks 'w' tab close" 2
    (List.length
       (Knowledge_documents_store.open_doc_tabs_for Nav.Knowledge_wiki
          m_insp_w.knowledge))

let suites =
  [ ( "keymap_consistency"
    , [ Alcotest.test_case
            "Part 2: Keymap Consistency (←/→ spatial panes, [/] sub-tabs, 7/8/9/0 overlays, safe Space)"
            `Quick test_part2_keymap_consistency_spatial_overlays_and_safe_space
      ; Alcotest.test_case
            "Keeper lifecycle keymap matrix (0 collisions, workspace scope & overlay isolation)"
            `Quick test_keeper_lifecycle_keymap_matrix
      ; Alcotest.test_case
            "P1 shortcut priority, Memory [d]/[D], Work [v], Wiki Ctrl+E, and activity wire classifier"
            `Quick test_p1_shortcut_and_classifier_regressions
      ; Alcotest.test_case
            "Typed toast_tag SSOT, shifted Korean IME replay, and Keeper_config Esc/d guards"
            `Quick test_batch_d_toast_tag_ime_and_keymap_ssot
      ; Alcotest.test_case
            "Live contextual hotkeys preserved after dead-code cleanup ([A], Ctrl+E, [C], [R])"
            `Quick test_batch_f2_live_contextual_hotkeys_preserved
      ; Alcotest.test_case
            "R2-PR6: typed styled_line anti-spoof, is_zoomed_active, Keeper_config J/d & Keeper_trace pane guard"
            `Quick test_r2_pr6_styled_lines_zoom_and_dispatch
      ; Alcotest.test_case
            "Knowledge multi-doc tabs: 0 collisions, ( / ) / w / Ctrl+W dispatch, fetches, and scope isolation"
            `Quick test_knowledge_multi_doc_tabs_keymap_and_isolation
      ] )
  ]
