open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* 7. Knowledge defaults & Config strict inline editing *)
let test_knowledge_and_config_store () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  Alcotest.(check bool) "Board defaults to signal_only=true" true
    m0.knowledge.board_signal_only;
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "abcsha";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields =
              [
                {
                  table = "turn";
                  key = "timeout_sec";
                  full_key = "turn.timeout_sec";
                  label = "Timeout (s)";
                  env = None;
                  description = Some "Turn timeout";
                  kind = Wire_config.Field_int { min = Some 1; max = Some 600 };
                  value = Wire_config.Val_int 30;
                  default_value = Some (Wire_config.Val_int 30);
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
  let cfg =
    Config_store.empty
    |> Config_store.set_focus_mode Config_store.All_incl_defaults
    |> Config_store.set_tab Nav.Settings_keepers_companies
    |> Config_store.apply_schema ~observed_at:t0 schema
  in
  let cfg_ed =
    match Config_store.begin_edit_selected cfg with
    | Ok c -> c
    | Error e -> Alcotest.fail e
  in
  (* Strict parse rejects non-integer and out-of-range *)
  let bad1 = Config_store.update_edit_buffer "not-an-int" cfg_ed in
  Alcotest.(check bool) "non-int rejected" true
    (Result.is_error (Config_store.commit_edit_field bad1));
  let bad2 = Config_store.update_edit_buffer "9999" cfg_ed in
  Alcotest.(check bool) "above max rejected" true
    (Result.is_error (Config_store.commit_edit_field bad2));
  (* Valid int stages cleanly and produces CAS patch request *)
  let good = Config_store.update_edit_buffer "120" cfg_ed in
  let staged =
    match Config_store.commit_edit_field good with
    | Ok c -> c
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int) "1 dirty field staged" 1 (Config_store.dirty_count staged);
  match Config_store.build_patch_request ~dry_run:true staged with
  | Error e -> Alcotest.fail e
  | Ok req ->
      Alcotest.(check bool) "dry_run flag true" true req.dry_run;
      Alcotest.(check (option string)) "expected_sha256 carried" (Some "abcsha")
        req.expected_sha256

(* An end the value must stay inside: the share of history kept stays below
   1.0 and a timeout stays above 0. The settings store refuses those values
   before the server does, both typed in and stepped onto. *)
let test_config_float_ends_the_value_stays_inside () =
  let field ~table ~key ~lower ~upper value : Wire_config.schema_field =
    {
      table;
      key;
      full_key = table ^ "." ^ key;
      label = key;
      env = None;
      description = None;
      kind = Wire_config.Field_float { lower; upper };
      value;
      default_value = None;
      provenance = Wire_config.Prov_default;
      value_state = Wire_config.Inherited;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let keep_ratio =
    field ~table:"turn" ~key:"history_keep_ratio"
      ~lower:(Some (Wire_config.Inclusive 0.0))
      ~upper:(Some (Wire_config.Exclusive 1.0))
      (Wire_config.Val_float 0.9)
  in
  let timeout =
    field ~table:"turn" ~key:"connect_timeout_sec"
      ~lower:(Some (Wire_config.Exclusive 0.0))
      ~upper:None Wire_config.Val_null
  in
  let schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "abcsha";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields = [ keep_ratio ];
          };
        ];
    }
  in
  let cfg =
    Config_store.empty
    |> Config_store.set_focus_mode Config_store.All_incl_defaults
    |> Config_store.set_tab Nav.Settings_keepers_companies
    |> Config_store.apply_schema ~observed_at:t0 schema
  in
  let refused ~delta f =
    Result.is_error (Config_store.step_field ~delta f cfg)
  in
  Alcotest.(check bool) "a step from 0.9 onto 1.0 is refused" true
    (refused ~delta:1 keep_ratio);
  Alcotest.(check bool) "a step below an unset timeout's 0 is refused" true
    (refused ~delta:(-1) timeout);
  Alcotest.(check bool) "a step up from it stages 0.1" true
    (match Config_store.step_field ~delta:1 timeout cfg with
    | Ok (stepped, true) -> (
        match
          Config_store.String_map.find_opt timeout.full_key
            stepped.dirty_fields
        with
        | Some (Wire_config.Set_float { value; _ }) ->
            Float.abs (value -. 0.1) < 1e-6
        | Some _ | None -> false)
    | Ok (_, false) | Error _ -> false);
  let typed raw =
    match Config_store.begin_edit_selected cfg with
    | Error e -> Alcotest.fail e
    | Ok editing ->
        Config_store.commit_edit_field
          (Config_store.update_edit_buffer raw editing)
  in
  Alcotest.(check bool) "1.0 typed in is refused" true
    (Result.is_error (typed "1.0"));
  Alcotest.(check bool) "0.99 typed in is staged" true
    (Result.is_ok (typed "0.99"))

(* The server sends a search key with its variable and not writable: the file
   has no key for it. A secret-looking key written into the file by hand has no
   variable and is writable. *)
let test_secret_says_where_to_change_it () =
  let refusals ~env ~writable =
    let field : Wire_config.schema_field =
      {
        table = "web_search";
        key = "brave_api_key";
        full_key = "BRAVE_SEARCH_API_KEY";
        label = "Brave";
        env;
        description = None;
        kind = Wire_config.Field_secret;
        value =
          Wire_config.Val_secret
            { configured = true; source = Wire_config.Secret_inline_redacted };
        default_value = None;
        provenance = Wire_config.Prov_default;
        value_state = Wire_config.Inherited;
        shipped_value = None;
        reload_scope = Wire_config.Hot_reload;
        secret = true;
        writable;
      }
    in
    let error = function
      | Ok _ -> Alcotest.fail "a secret was opened for editing"
      | Error said -> said
    in
    [ error (Config_store.begin_edit_field field Config_store.empty)
    ; error (Config_store.step_field ~delta:1 field Config_store.empty) ]
  in
  let says label expected ~env ~writable =
    Alcotest.(check (list string)) label [ expected; expected ]
      (refusals ~env ~writable)
  in
  says "one with a variable" "Set BRAVE_SEARCH_API_KEY for the server, then restart"
    ~env:(Some "BRAVE_SEARCH_API_KEY") ~writable:false;
  says "one written into the file"
    "Change this secret in the dashboard or the settings file" ~env:None
    ~writable:true;
  says "one with neither" "Field BRAVE_SEARCH_API_KEY is read-only" ~env:None
    ~writable:false

let test_round1_settings_and_overlay_transitions () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  (* P1-5: I -> Esc -> Ctrl+K -> Esc -> ? -> Esc *)
  let m_inc, _ = Update.step ~now:t0 m0 (Msg.Key_event (char_key "I")) in
  Alcotest.(check bool) "I opens Incidents" true
    (Option.equal Nav.equal_overlay m_inc.nav.overlay (Some Nav.Incidents));
  let m_after_inc, _ =
    Update.step ~now:t0 m_inc (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc closes Incidents to None" true
    (Option.is_none m_after_inc.nav.overlay);
  Alcotest.(check bool) "Unfocused_nav restored after Incidents Esc" true
    (List.exists
       (fun s -> match s with Keymap.Unfocused_nav -> true | _ -> false)
       (Pane_focus.focus_scope_chain m_after_inc));
  let m_pal, _ =
    Update.step ~now:t0 m_after_inc
      (Msg.Key_event (char_key ~ctrl:true "k"))
  in
  Alcotest.(check bool) "Ctrl+K opens Palette after Incidents Esc" true
    (Option.equal Nav.equal_overlay m_pal.nav.overlay (Some Nav.Palette));
  let m_after_pal, _ =
    Update.step ~now:t0 m_pal (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc closes Palette" true
    (Option.is_none m_after_pal.nav.overlay);
  let m_help, _ =
    Update.step ~now:t0 m_after_pal (Msg.Key_event (char_key "?"))
  in
  Alcotest.(check bool) "? opens Help after Esc" true
    (Option.equal Nav.equal_overlay m_help.nav.overlay (Some Nav.Help));
  let m_after_help, _ =
    Update.step ~now:t0 m_help (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc closes Help" true
    (Option.is_none m_after_help.nav.overlay);

  (* P1-4: Keeper Dive > Config must NOT leak Target_keeper into global Settings *)
  let m_kcfg =
    {
      m0 with
      config =
        Config_store.set_target (Wire_config.Target_keeper "code-reviewer")
          m0.config;
      nav = { m0.nav with workspace = Nav.Infra };
    }
  in
  let m_set, cmds_set =
    Update.step ~now:t0 m_kcfg (Msg.Key_event (char_key ","))
  in
  Alcotest.(check bool) "global Settings resets target to Target_runtime" true
    (Config_store.equal_config_target m_set.config.target
       Wire_config.Target_runtime);
  let fetches_runtime_schema =
    List.exists
      (function
        | Cmd.Http_get { req; _ } ->
            String.equal (Cmd.get_request_path req)
              (Wire_config.config_schema_path Wire_config.Target_runtime)
        | Cmd.Http_post _
        | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _
        | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _
        | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _
        | Cmd.Render_memory_diagram _ | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _ | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _
        | Cmd.Start_local_server
        | Cmd.Restart_tui
        | Cmd.Quit _ ->
            false)
      cmds_set
  in
  Alcotest.(check bool) "global Settings fetches runtime schema" true
    fetches_runtime_schema;
  (* Slash /config also resets target *)
  let m_slash_set, _ =
    Update.execute_slash ~now:t0 m_kcfg (Slash.Config None)
  in
  Alcotest.(check bool) "/config resets target to Target_runtime" true
    (Config_store.equal_config_target m_slash_set.config.target
       Wire_config.Target_runtime);

  (* P1-4: Settings tab cycling via ], [, Alt+], Alt+[ and the tab's number *)
  let on_tab what tab (m : Model.t) =
    Alcotest.(check bool) what true
      (Option.equal Nav.equal_overlay m.nav.overlay (Some (Nav.Settings tab)))
  in
  let m_s1, _ = Update.step ~now:t0 m_set (Msg.Key_event (char_key "]")) in
  on_tab "] goes to the next tab" Nav.Settings_keepers_companies m_s1;
  let m_s2, _ =
    Update.step ~now:t0 m_s1 (Msg.Key_event (char_key ~alt:true "]"))
  in
  on_tab "Alt+] goes to the next tab" Nav.Settings_sandbox_ssh m_s2;
  let m_s1_back, _ =
    Update.step ~now:t0 m_s2 (Msg.Key_event (char_key ~alt:true "["))
  in
  on_tab "Alt+[ goes back" Nav.Settings_keepers_companies m_s1_back;
  let by_number =
    List.mapi
      (fun i tab ->
        let number = Int.to_string (i + 1) in
        let m, _ =
          Update.step ~now:t0 m_s1_back (Msg.Key_event (char_key number))
        in
        on_tab (number ^ " opens its tab") tab m;
        m)
      Nav.all_settings_tabs
  in
  let m_last = List.nth by_number (List.length by_number - 1) in
  let m_s_wrap, _ = Update.step ~now:t0 m_last (Msg.Key_event (char_key "]")) in
  on_tab "] goes from the last tab to the first" Nav.Settings_general_ui
    m_s_wrap

let test_config_schema_meta_atomic_replace () =
  let f_msx : Wire_config.schema_field =
    {
      table = "machines.msx";
      key = "enabled";
      full_key = "machines.msx.enabled";
      label = "enabled";
      env = None;
      description = None;
      kind = Wire_config.Field_bool;
      value = Wire_config.Val_bool false;
      default_value = None;
      provenance = Wire_config.Prov_project;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let mk_schema target : Wire_config.config_schema =
    {
      target;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-msx";
      sections =
        [
          {
            id = "gen";
            category = Wire_config.Cat_general_ui;
            title = "General";
            fields = [ f_msx ];
          };
        ];
    }
  in
  let section_meta =
    [
      ( f_msx.full_key,
        {
          Wire_config.entity = Wire_config.Entity_section "machines";
          entity_title = "Machines";
        } );
    ]
  in
  let groups config =
    List.map
      (fun (s : Config_store.settings_tree_section) -> s.section_id)
      (Config_store.tree_sections config)
  in
  let schema_rt = mk_schema Wire_config.Target_runtime in
  let t1 =
    Config_store.apply_schema ~field_meta:section_meta ~observed_at:t0
      schema_rt Config_store.empty
  in
  Alcotest.(check (list string)) "the server names the group" [ "machines" ]
    (groups t1);
  let t2 =
    Config_store.apply_schema ~field_meta:[] ~observed_at:t0 schema_rt t1
  in
  Alcotest.(check (list string))
    "second same-target response clears the group instead of restoring it"
    [ "general_ui:machines" ] (groups t2);
  let schema_beta = mk_schema (Wire_config.Target_keeper "beta") in
  let t3 =
    Config_store.apply_schema ~field_meta:section_meta ~observed_at:t0
      schema_beta t2
  in
  Alcotest.(check bool)
    "late other-target response keeps the current target schema" true
    (match Observed.to_option t3.Config_store.schema with
    | Some s -> Config_store.equal_config_target s.target Wire_config.Target_runtime
    | None -> false);
  Alcotest.(check (list string))
    "late other-target response does not change current target groups"
    [ "general_ui:machines" ] (groups t3)

let test_config_focus_mode_visibility_and_counts () =
  let mk_f ~table ~key ~provenance ~value_state ?(shipped_value = None) () :
      Wire_config.schema_field =
    {
      table;
      key;
      full_key = table ^ "." ^ key;
      label = key;
      env = None;
      description = None;
      kind = Wire_config.Field_string;
      value = Wire_config.Val_string "v";
      default_value = None;
      provenance;
      value_state;
      shipped_value;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let f_opt =
    mk_f ~table:"turn" ~key:"opt_blank" ~provenance:Wire_config.Prov_default
      ~value_state:Wire_config.Optional_unset ()
  in
  let f_inh =
    mk_f ~table:"turn" ~key:"inh_key" ~provenance:Wire_config.Prov_default
      ~value_state:Wire_config.Inherited ()
  in
  let f_same =
    mk_f ~table:"turn" ~key:"same_key" ~provenance:Wire_config.Prov_project
      ~value_state:Wire_config.Written_as_shipped
      ~shipped_value:(Some (Wire_config.Val_string "v")) ()
  in
  let f_unlike =
    mk_f ~table:"turn" ~key:"unlike_key" ~provenance:Wire_config.Prov_project
      ~value_state:Wire_config.Written_unlike_shipped
      ~shipped_value:(Some (Wire_config.Val_string "shipped")) ()
  in
  let f_env =
    mk_f ~table:"turn" ~key:"env_key"
      ~provenance:Wire_config.Prov_env_override
      ~value_state:Wire_config.Inherited ()
  in
  let f_unshipped =
    mk_f ~table:"turn" ~key:"custom_key" ~provenance:Wire_config.Prov_project
      ~value_state:Wire_config.Written_unshipped ()
  in
  let f_voice =
    mk_f ~table:"voice" ~key:"voice_id" ~provenance:Wire_config.Prov_project
      ~value_state:Wire_config.Written_unshipped ()
  in
  let rt_schema : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-focus";
      sections =
        [
          {
            id = "keepers_autonomy";
            category = Wire_config.Cat_keepers_companies;
            title = "Keepers & Autonomy";
            fields = [ f_opt; f_inh; f_same; f_unshipped; f_env; f_unlike ];
          };
          {
            id = "economy_connectors";
            category = Wire_config.Cat_voice_integrations;
            title = "Voice & Integrations";
            fields = [ f_voice ];
          };
        ];
    }
  in
  let cfg_rt =
    Config_store.empty
    |> Config_store.set_tab Nav.Settings_keepers_companies
    |> Config_store.apply_schema ~observed_at:t0 rt_schema
  in
  Alcotest.(check bool) "default focus_mode is Changed_and_active" true
    (Config_store.equal_focus_mode cfg_rt.focus_mode
       Config_store.Changed_and_active);
  let vis = Config_store.is_field_visible_in_focus cfg_rt in
  Alcotest.(check bool) "runtime hides Optional_unset" false
    (vis f_opt);
  Alcotest.(check bool) "runtime hides Inherited" false
    (vis f_inh);
  Alcotest.(check bool) "runtime hides Written_as_shipped" false
    (vis f_same);
  Alcotest.(check bool) "runtime shows Written_unlike_shipped" true
    (vis f_unlike);
  Alcotest.(check bool) "runtime shows Prov_env_override" true
    (vis f_env);
  Alcotest.(check bool) "runtime shows Written_unshipped" true (vis f_unshipped);
  (* Dirty field overrides folding and sorts first *)
  let cfg_dirty =
    Config_store.stage_patch ~full_key:f_opt.full_key
      (Wire_config.Set_scalar
         { table = f_opt.table; key = f_opt.key; value = "set" })
      cfg_rt
  in
  Alcotest.(check bool) "dirty Optional_unset becomes visible" true
    (Config_store.is_field_visible_in_focus cfg_dirty f_opt);
  let turn_keys =
    Config_store.visible_fields cfg_dirty
    |> List.map (fun (f : Wire_config.schema_field) -> f.key)
  in
  Alcotest.(check (list string))
    "priority order: dirty -> unlike -> env -> unshipped"
    [ "opt_blank"; "unlike_key"; "env_key"; "custom_key" ]
    turn_keys;
  (* focus_counts & per-category changed_count *)
  let counts = Config_store.focus_counts cfg_rt in
  Alcotest.(check int) "total_count = 7" 7 counts.total_count;
  Alcotest.(check int) "visible_count = 4" 4 counts.visible_count;
  Alcotest.(check int) "hidden_count = 3" 3 counts.hidden_count;
  Alcotest.(check int) "changed_count = 2 (unlike + env)" 2 counts.changed_count;
  let tree_rows = Config_store.visible_tree_rows cfg_rt in
  let cat_changed target_cat =
    List.find_map
      (function
        | Config_store.Tree_category { category; changed_count; _ }
          when category = target_cat ->
            Some changed_count
        | Config_store.Tree_category _ | Config_store.Tree_section _ -> None)
      tree_rows
  in
  Alcotest.(check (option int)) "keepers changed_count = 2" (Some 2)
    (cat_changed Wire_config.Cat_keepers_companies);
  Alcotest.(check (option int)) "voice changed_count = 0" (Some 0)
    (cat_changed Wire_config.Cat_voice_integrations);
  (* Non-empty '/' search bypasses focus folding *)
  let cfg_search_opt = Config_store.set_search_query "opt_blank" cfg_rt in
  Alcotest.(check bool) "search reveals Optional_unset" true
    (Config_store.is_field_visible_in_focus cfg_search_opt f_opt);
  (* All_incl_defaults exposes all fields *)
  let cfg_all = Config_store.toggle_focus_mode cfg_rt in
  Alcotest.(check bool) "toggle_focus_mode switches to All_incl_defaults" true
    (Config_store.equal_focus_mode cfg_all.focus_mode
       Config_store.All_incl_defaults);
  Alcotest.(check bool) "All_incl_defaults shows Optional_unset" true
    (Config_store.is_field_visible_in_focus cfg_all f_opt);
  (* Target_keeper _ shows Written_unshipped / Prov_keeper and hides Inherited / Optional_unset *)
  let k_unshipped =
    mk_f ~table:"keeper" ~key:"instructions" ~provenance:Wire_config.Prov_keeper
      ~value_state:Wire_config.Written_unshipped ()
  in
  let k_inh =
    mk_f ~table:"keeper" ~key:"max_turns" ~provenance:Wire_config.Prov_default
      ~value_state:Wire_config.Inherited ()
  in
  let k_opt =
    mk_f ~table:"keeper" ~key:"extra_opt" ~provenance:Wire_config.Prov_default
      ~value_state:Wire_config.Optional_unset ()
  in
  let cfg_k =
    Config_store.empty
    |> Config_store.set_target (Wire_config.Target_keeper "alpha")
    |> Config_store.apply_schema ~observed_at:t0
         {
           target = Wire_config.Target_keeper "alpha";
           keeper = Some "alpha";
           file_exists = true;
           file_sha256 = "sha-k";
           sections =
             [
               {
                 id = "keepers_autonomy";
                 category = Wire_config.Cat_keepers_companies;
                 title = "Keeper";
                 fields = [ k_inh; k_opt; k_unshipped ];
               };
             ];
         }
  in
  Alcotest.(check (list string))
    "Target_keeper keeps Written_unshipped and hides Inherited/Optional_unset"
    [ "instructions" ]
    (Config_store.keeper_visible_fields cfg_k
    |> List.map (fun (f : Wire_config.schema_field) -> f.key));
  (* Alt+m toggles Settings focus mode in Update.step and does not collide with Keymap *)
  let overlay_chain =
    Keymap.scope_chain_of_focus (Nav.Overlay_focused (Nav.Settings Nav.Settings_keepers_companies))
  in
  let alt_m : Keymap.Input.key_event =
    {
      key = Keymap.Input.Char "m";
      mods = { ctrl = false; alt = true; shift = false };
    }
  in
  Alcotest.(check bool) "Alt+m is unbound in Keymap Overlay_focused chain" true
    (Option.is_none (Keymap.dispatch ~scope_chain:overlay_chain alt_m));
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m_set =
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.Settings Nav.Settings_keepers_companies);
        };
      config = cfg_rt;
    }
  in
  let m_toggled, _ = Update.step ~now:t0 m_set (Msg.Key_event alt_m) in
  Alcotest.(check bool) "Alt+m switches Settings to All_incl_defaults" true
    (Config_store.equal_focus_mode m_toggled.config.focus_mode
       Config_store.All_incl_defaults);
  let m_back, _ = Update.step ~now:t0 m_toggled (Msg.Key_event alt_m) in
  Alcotest.(check bool) "2nd Alt+m switches Settings back to Changed_and_active"
    true
    (Config_store.equal_focus_mode m_back.config.focus_mode
       Config_store.Changed_and_active);
  (* Staging/unstaging a lower-ranked field keeps selection on that field after re-sort *)
  let k_bool =
    {
      (mk_f ~table:"keeper" ~key:"paused" ~provenance:Wire_config.Prov_keeper
         ~value_state:Wire_config.Written_unshipped ())
      with
      kind = Wire_config.Field_bool;
      value = Wire_config.Val_bool false;
    }
  in
  let cfg_k_edit =
    Config_store.empty
    |> Config_store.set_target (Wire_config.Target_keeper "alpha")
    |> Config_store.apply_schema ~observed_at:t0
         {
           target = Wire_config.Target_keeper "alpha";
           keeper = Some "alpha";
           file_exists = true;
           file_sha256 = "sha-k-edit";
           sections =
             [
               {
                 id = "keepers_autonomy";
                 category = Wire_config.Cat_keepers_companies;
                 title = "Keeper";
                 fields = [ k_unshipped; k_bool ];
               };
             ];
         }
  in
  let cfg_k_sel1 = { cfg_k_edit with selected_field_index = 1 } in
  let cfg_k_staged =
    match Config_store.step_keeper_field ~delta:1 cfg_k_sel1 with
    | Ok (c, true) -> c
    | Ok (_, false) | Error _ -> Alcotest.fail "expected Field_bool stage"
  in
  Alcotest.(check int) "dirty promotion moves paused to index 0 and keeps cursor on it" 0
    cfg_k_staged.selected_field_index;
  Alcotest.(check (option string)) "cursor stays on keeper.paused after staging"
    (Some "keeper.paused")
    (Option.map (fun (f : Wire_config.schema_field) -> f.full_key)
       (Config_store.keeper_selected_field cfg_k_staged));
  let cfg_k_unstaged =
    match Config_store.step_keeper_field ~delta:(-1) cfg_k_staged with
    | Ok (c, true) -> c
    | Ok (_, false) | Error _ -> Alcotest.fail "expected Field_bool unstage"
  in
  Alcotest.(check int) "dirty_count returns to 0 after toggling paused back" 0
    (Config_store.dirty_count cfg_k_unstaged);
  Alcotest.(check int) "cursor follows keeper.paused back to index 1" 1
    cfg_k_unstaged.selected_field_index

let test_help_overlay_live_filter_and_esc () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:28 () in
  let m_set =
    {
      base with
      nav =
        {
          base.nav with
          overlay = Some (Nav.Settings Nav.Settings_general_ui);
        };
    }
  in
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
  let m_help, _ = step m_set (char_key "?") in
  Alcotest.(check bool) "? opens Help with empty filter" true
    (Option.equal Nav.equal_overlay m_help.nav.overlay (Some Nav.Help)
    && String.equal m_help.nav.help_filter_query ""
    && not m_help.nav.filter_focused);
  (* Direct printable typing filters without needing '/' first *)
  let m_j, _ = step m_help (char_key "j") in
  let m_jq, _ = step m_j (char_key "u") in
  Alcotest.(check string) "direct typing builds help_filter_query" "ju"
    m_jq.nav.help_filter_query;
  (* Arrow keys still scroll without mutating help_filter_query *)
  let m_sc, _ = step m_jq (key Keymap.Input.Down) in
  Alcotest.(check string) "Down preserves help_filter_query" "ju"
    m_sc.nav.help_filter_query;
  (* Backspace removes last char and resets scroll *)
  let m_bs, _ = step m_sc (key Keymap.Input.Backspace) in
  Alcotest.(check string) "Backspace trims help_filter_query" "j"
    m_bs.nav.help_filter_query;
  Alcotest.(check int) "Backspace resets help_scroll_offset" 0
    m_bs.nav.help_scroll_offset;
  (* First Esc clears active filter while keeping Help open *)
  let m_esc1, _ = step m_bs (key Keymap.Input.Escape) in
  Alcotest.(check bool) "first Esc clears filter and stays in Help" true
    (Option.equal Nav.equal_overlay m_esc1.nav.overlay (Some Nav.Help)
    && String.equal m_esc1.nav.help_filter_query "");
  (* '/' focuses filter box and subsequent '/' appends literally *)
  let m_sl1, _ = step m_esc1 (char_key "/") in
  Alcotest.(check bool) "'/' sets filter_focused in Help" true
    m_sl1.nav.filter_focused;
  let m_sl2, _ = step m_sl1 (char_key "/") in
  let m_sl3, _ = step m_sl2 (char_key "a") in
  Alcotest.(check string) "focused '/' filter captures '/a'" "/a"
    m_sl3.nav.help_filter_query;
  let m_sl_esc1, _ = step m_sl3 (key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc exits focused filter and clears query" true
    (Option.equal Nav.equal_overlay m_sl_esc1.nav.overlay (Some Nav.Help)
    && String.equal m_sl_esc1.nav.help_filter_query ""
    && not m_sl_esc1.nav.filter_focused);
  (* Korean printable character filters directly without IME-to-Latin replay *)
  let m_ko, _ = step m_sl_esc1 (char_key "설정") in
  Alcotest.(check string) "Korean input preserved in help_filter_query" "설정"
    m_ko.nav.help_filter_query;
  let m_ko_esc, _ = step m_ko (key Keymap.Input.Escape) in
  Alcotest.(check string) "Esc clears Korean filter" ""
    m_ko_esc.nav.help_filter_query;
  (* Second Esc with empty filter closes Help and restores Settings *)
  let m_closed, _ = step m_ko_esc (key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc with empty filter closes Help back to Settings" true
    (Option.equal Nav.equal_overlay m_closed.nav.overlay
       (Some (Nav.Settings Nav.Settings_general_ui)))

let press_config model event = fst (Update.step ~now:t0 model (Msg.Key_event event))

let type_keeper_name (m : Model.t) suffix =
  let typing = press_config m (char_key "n") in
  String.fold_left
    (fun model c -> press_config model (char_key (String.make 1 c))) typing suffix

let name_keeper m suffix =
  press_config (type_keeper_name m suffix) (key Keymap.Input.Enter)

let keeper_draft () =
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let tab = Nav.Settings_keepers_companies in
  let m = name_keeper
    { m with nav = { m.nav with overlay = Some (Nav.Settings tab) };
             config = Config_store.set_tab tab Config_store.empty } "alpha" in
  let stage key value =
    Config_store.stage_patch ~full_key:("keeper." ^ key)
      (Wire_config.Set_scalar { table = "keeper"; key; value })
  in
  let config =
    m.config |> stage "instructions" "자료를 대조합니다."
    |> stage "sandbox_profile" "docker" |> stage "sandbox_image" "base"
  in
  { m with config }

let send_config ~dry_run m =
  let event = if dry_run then char_key "d" else char_key ~ctrl:true "s" in
  let next, cmds = Update.step ~now:t0 m (Msg.Key_event event) in
  match List.filter_map (function
      | Cmd.Http_post { req = Cmd.Post_config_patch req; _ } -> Some req
      | _ -> None) cmds with
  | [ submission ] when Bool.equal submission.patch.dry_run dry_run -> next, submission
  | _ -> Alcotest.fail "expected one config request in the chosen mode"

let config_reply (m : Model.t) submission result =
  let reply = Msg.Reply_config_patch { submission; result } in
  Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })

let keeper_save ops : Cmd.config_submission =
  { preview_generation = 0;
    patch = { target = Wire_config.Target_keeper "alpha"; keeper_name = Some "alpha";
              expected_sha256 = Some "a"; dry_run = false; ops } }

let config_result ~dry_run name : Wire_config.patch_response =
  { applied = not dry_run; dry_run; target = "keepers/" ^ name ^ ".toml";
    changed = true; before_sha256 = "before"; new_sha256 = "after";
    snapshot_id = None; snapshot_path = None; reload_scope = Wire_config.Next_turn;
    diff_hunks = []; validation_warnings = [] }

let test_renamed_keeper_reply ~dry_run () =
  let sent, alpha = send_config ~dry_run (keeper_draft ()) in
  let renamed = name_keeper sent "b" in
  let waiting, beta = send_config ~dry_run renamed in
  let check_name = Alcotest.check (Alcotest.option Alcotest.string) in
  check_name "first request" (Some "alpha") alpha.patch.keeper_name;
  check_name "renamed request" (Some "alphab") beta.patch.keeper_name;
  Alcotest.(check int) "all creation settings carried forward" 3 (List.length beta.patch.ops);
  let late outcome =
    let next, commands = config_reply waiting alpha outcome in
    let _, retry = send_config ~dry_run:false next in
    check_name "still saving the renamed Keeper" beta.patch.keeper_name retry.patch.keeper_name;
    Alcotest.(check bool) "the next save keeps all submitted fields" true
      (retry.patch.ops = beta.patch.ops);
    Alcotest.(check bool) "no refetch for the new name" false
      (List.exists (function
          | Cmd.Http_get { req = Cmd.Get_config_schema _; _ } -> true
          | _ -> false) commands);
    Alcotest.(check bool) "the renamed request still awaits its own answer" true
      (if dry_run then next.config.dry_run_preview = Config_store.Dry_run_loading
       else match next.config.save_state with Config_store.Save_in_flight _ -> true | _ -> false);
    next
  in
  let response = config_result ~dry_run "alpha" in
  let after_old = late (Ok response) in
  let refusal = Error (Msg.Http_error { status = 409; body = ""; api_error = None }) in
  ignore (late refusal : Model.t);
  let refused, _ = config_reply waiting beta refusal in
  Alcotest.(check bool) "own refusal reaches the right draft" true
    (if dry_run then
       match refused.config.dry_run_preview with Config_store.Dry_run_failed _ -> true | _ -> false
     else match refused.config.save_state with Config_store.Save_failed _ -> true | _ -> false);
  let _, retry = send_config ~dry_run:false refused in
  Alcotest.(check bool) "own refusal preserves the changes to retry" true
    (retry.patch.ops = beta.patch.ops);
  let own = config_result ~dry_run "alphab" in
  let current, _ = config_reply after_old beta (Ok own) in
  if dry_run then (
    Alcotest.(check bool) "own preview available" true
      (current.config.dry_run_preview = Config_store.Dry_run_ready own);
    let renamed_again = name_keeper current "c" in
    Alcotest.(check bool) "already shown preview cleared on rename" true
      (renamed_again.config.dry_run_preview = Config_store.Dry_run_idle))
  else (
    Alcotest.(check int) "own save clears the submitted fields" 0
      (Config_store.dirty_count current.config);
    let elsewhere = Config_store.set_target Wire_config.Target_runtime renamed.config in
    let inactive, _ = config_reply { renamed with config = elsewhere } alpha (Ok response) in
    let restored = Config_store.set_target Wire_config.Target_keeper_create inactive.config in
    let _, save = send_config ~dry_run:false { renamed with config = restored } in
    Alcotest.(check bool) "switching targets keeps the renamed draft" true
      (save.patch = beta.patch))

let test_save_while_naming () =
  let sent, alpha = send_config ~dry_run:false (keeper_draft ()) in
  let saved = config_result ~dry_run:false "alpha" in
  let finish suffix event =
    let editing = type_keeper_name sent suffix in
    let acknowledged, _ = config_reply editing alpha (Ok saved) in
    press_config acknowledged (key event)
  in
  let renamed = finish "b" Keymap.Input.Enter in
  let _, next = send_config ~dry_run:false renamed in
  Alcotest.(check (option string)) "the next submission uses the edited name"
    (Some "alphab") next.patch.keeper_name;
  Alcotest.(check bool) "the new Keeper inherits the fields present when typing began"
    true (next.patch.ops = alpha.patch.ops);
  let keep_original (m : Model.t) =
    Alcotest.(check bool) "the name editor closed" false (Config_store.is_editing_field m.config);
    Alcotest.(check string) "the original name stays" "alpha" m.config.new_keeper_name;
    Alcotest.(check int) "the successful save remains acknowledged" 0
      (Config_store.dirty_count m.config);
    Alcotest.(check bool) "no second draft after cancelling or keeping the name" true
      (m.config.save_state = Config_store.Save_succeeded saved)
  in
  keep_original (finish "b" Keymap.Input.Escape);
  keep_original (finish "" Keymap.Input.Enter)

let test_repeated_preview () =
  let pending, first = send_config ~dry_run:true (keeper_draft ()) in
  let waiting, second = send_config ~dry_run:true pending in
  let body s = Cmd.post_request_body (Cmd.Post_config_patch s) in
  Alcotest.(check bool) "both requests send the same patch to the server" true
    (body first = body second && body first = Wire_config.encode_patch_request first.patch);
  let latest = config_result ~dry_run:true "alpha" in
  let earlier = { latest with new_sha256 = "earlier" } in
  let ready, _ = config_reply waiting second (Ok latest) in
  let config = Config_store.move_dry_run_scroll ~max_scroll:6 ~delta:2 ready.config in
  let reading = { ready with config } in
  let check outcome =
    let pending, _ = config_reply waiting first outcome in
    Alcotest.(check bool) "an earlier reply cannot finish the pending preview" true
      (pending.config.dry_run_preview = Config_store.Dry_run_loading);
    let kept, _ = config_reply reading first outcome in
    Alcotest.(check bool) "the latest preview stays on screen" true
      (kept.config.dry_run_preview = Config_store.Dry_run_ready latest);
    Alcotest.(check int) "the reader keeps their place" 2 kept.config.dry_run_scroll_offset
  in
  check (Ok earlier);
  check (Error (Msg.Http_error { status = 409; body = ""; api_error = None }))

let settings_file (m : Model.t) (target : Wire_config.config_target) file_sha256 =
  let keeper =
    match target with
    | Target_keeper name -> Some name
    | Target_runtime | Target_keeper_create -> None
  in
  let schema : Wire_config.config_schema =
    { target; keeper; file_exists = true; file_sha256; sections = [] }
  in
  let config =
    m.config |> Config_store.set_target target |> Config_store.apply_schema ~observed_at:t0 schema
  in
  { m with config }

let test_keeper_preview_after_role_change ~creating () =
  let draft = keeper_draft () in
  let draft =
    if creating then draft
    else
      let stored = settings_file draft (Wire_config.Target_keeper "alpha") "before" in
      let config =
        Config_store.stage_patch ~full_key:"keeper.instructions"
          (Wire_config.Set_scalar { table = "keeper"; key = "instructions"; value = "첫 역할" })
          stored.config
      in
      { stored with config }
  in
  let waiting, old = send_config ~dry_run:true draft in
  let role = Wire_config.Set_scalar
    { table = "keeper"; key = "instructions"; value = "서로 다른 값을 표시합니다." } in
  let config = Config_store.stage_patch ~full_key:"keeper.instructions" role waiting.config in
  let revised, current = send_config ~dry_run:true { waiting with config } in
  let response = config_result ~dry_run:true "alpha" in
  let late, _ = config_reply revised old (Ok response) in
  Alcotest.(check bool) "a preview of the previous role cannot take over" true
    (late.config.dry_run_preview = Config_store.Dry_run_loading);
  let ready, _ = config_reply late current (Ok response) in
  Alcotest.(check bool) "the revised role gets its own preview" true
    (ready.config.dry_run_preview = Config_store.Dry_run_ready response);
  let _, save = send_config ~dry_run:false ready in
  Alcotest.(check bool) "the save uses the revised role" true (List.mem role save.patch.ops)

let test_preview_file_revision () =
  let check target table key file =
    let loaded = settings_file (keeper_draft ()) target "before" in
    let edit = Wire_config.Set_scalar { table; key; value = "one" } in
    let config = Config_store.stage_patch ~full_key:(table ^ "." ^ key) edit loaded.config in
    let waiting, sent = send_config ~dry_run:true { loaded with config } in
    let response = { (config_result ~dry_run:true "alpha") with target = file } in
    let shown, _ = config_reply waiting sent (Ok response) in
    let same = settings_file shown target "before" in
    Alcotest.(check bool) "reading the same file keeps its preview" true
      (same.config.dry_run_preview = Config_store.Dry_run_ready response);
    let changed = settings_file same target "new-version" in
    Alcotest.(check bool) "a new file revision retires the old preview" true
      (changed.config.dry_run_preview = Config_store.Dry_run_idle);
    let pending, fresh = send_config ~dry_run:true changed in
    let delayed, _ = config_reply pending sent (Ok response) in
    Alcotest.(check bool) "the previous revision cannot answer for the new one" true
      (delayed.config.dry_run_preview = Config_store.Dry_run_loading);
    let current = { response with before_sha256 = "new-version" } in
    let ready, _ = config_reply delayed fresh (Ok current) in
    Alcotest.(check bool) "the matching preview settles" true
      (ready.config.dry_run_preview = Config_store.Dry_run_ready current);
    let _, save = send_config ~dry_run:false ready in
    Alcotest.(check bool) "the edit stays staged for the displayed file" true
      (save.patch.expected_sha256 = Some "new-version" && save.patch.ops = [edit])
  in
  check (Wire_config.Target_keeper "alpha") "keeper" "instructions" "keepers/alpha.toml";
  check Wire_config.Target_runtime "runtime" "default_route" "runtime.toml"

let suites =
  [ ( "domains"
    , [ Alcotest.test_case "knowledge defaults & config strict patch" `Quick
            test_knowledge_and_config_store
      ; Alcotest.test_case "a secret says where to change it" `Quick
          test_secret_says_where_to_change_it
      ; Alcotest.test_case "a float end the value stays inside" `Quick
            test_config_float_ends_the_value_stays_inside
      ; Alcotest.test_case "settings focus mode visibility, ordering & counts" `Quick
            test_config_focus_mode_visibility_and_counts
      ; Alcotest.test_case "help overlay live filter, scroll & two-step Esc" `Quick
            test_help_overlay_live_filter_and_esc
      ] )
  ; ( "settings"
    , [ Alcotest.test_case "renamed Keeper keeps its draft across an earlier save" `Quick
            (test_renamed_keeper_reply ~dry_run:false)
      ; Alcotest.test_case "renamed Keeper keeps its own preview" `Quick
            (test_renamed_keeper_reply ~dry_run:true)
      ; Alcotest.test_case "a save can finish while typing the next Keeper name" `Quick
            test_save_while_naming
      ; Alcotest.test_case "only the most recent identical preview can settle" `Quick
            test_repeated_preview
      ; Alcotest.test_case "new Keeper preview follows the edited role" `Quick
            (test_keeper_preview_after_role_change ~creating:true)
      ; Alcotest.test_case "existing Keeper preview follows the edited role" `Quick
            (test_keeper_preview_after_role_change ~creating:false)
      ; Alcotest.test_case "config preview follows its file revision" `Quick
            test_preview_file_revision
      ; Alcotest.test_case "round1 Settings tabs/target reset & I->Esc->Ctrl+K/?"
            `Quick test_round1_settings_and_overlay_transitions
      ; Alcotest.test_case
            "config schema+meta applied atomically (task-3789/#53658)" `Quick
            test_config_schema_meta_atomic_replace
      ; Alcotest.test_case
            "Settings tui.* enum SSOT, no-teleport arrows, preserved row & unified < / > artifact revisions"
            `Quick (fun () ->
              let m0 =
                let base = Model.initial ~auth_session:Rbac.admin_session () in
                {
                  base with
                  viewport = { cols = 140; rows = 40 };
                  breakpoint = Model.Wide;
                }
              in
              let raw_tui_field ?(kind = Wire_config.Field_string)
                  ?(writable = true) ?(secret = false) ~key value :
                  Wire_config.schema_field =
                {
                  table = "tui";
                  key;
                  full_key = "tui." ^ key;
                  label = "tui." ^ key;
                  env = None;
                  description = Some ("Declared runtime.toml key tui." ^ key);
                  kind;
                  value;
                  default_value = None;
                  provenance = Wire_config.Prov_project;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Restart_required;
                  secret;
                  writable;
                }
              in
              let server_schema : Wire_config.config_schema =
                {
                  target = Wire_config.Target_runtime;
                  keeper = None;
                  file_exists = true;
                  file_sha256 = "sha-tui-ssot";
                  sections =
                    [
                      {
                        id = "general_ui";
                        category = Wire_config.Cat_general_ui;
                        title = "General & UI";
                        fields =
                          [
                            raw_tui_field ~key:"theme"
                              (Wire_config.Val_string "midnight");
                            raw_tui_field ~key:"language"
                              (Wire_config.Val_string "ko");
                            raw_tui_field ~key:"board_sort"
                              (Wire_config.Val_string "recent");
                            raw_tui_field ~key:"hints_visible"
                              ~kind:Wire_config.Field_bool
                              (Wire_config.Val_bool true);
                            raw_tui_field ~key:"reduce_motion"
                              ~kind:Wire_config.Field_bool
                              (Wire_config.Val_bool false);
                            raw_tui_field ~key:"voice_send_on_stop"
                              ~kind:Wire_config.Field_bool
                              (Wire_config.Val_bool false);
                            raw_tui_field ~key:"audio_input_device"
                              (Wire_config.Val_string "default");
                            raw_tui_field ~key:"readonly_probe" ~writable:false
                              (Wire_config.Val_string "locked");
                            raw_tui_field ~key:"secret_token"
                              ~kind:Wire_config.Field_secret ~secret:true
                              (Wire_config.Val_secret
                                 {
                                   configured = true;
                                   source = Wire_config.Secret_inline_redacted;
                                 });
                          ];
                      };
                      {
                        id = "economy_connectors";
                        category = Wire_config.Cat_voice_integrations;
                        title = "Voice & Integrations";
                        fields =
                          [
                            {
                              table = "voice.demo";
                              key = "endpoint";
                              full_key = "voice.demo.endpoint";
                              label = "Endpoint";
                              env = None;
                              description = None;
                              kind = Wire_config.Field_string;
                              value =
                                Wire_config.Val_string "https://example.test";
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
              let cfg =
                Config_store.empty
                |> Config_store.set_tab Nav.Settings_general_ui
                |> Config_store.apply_schema ~observed_at:t0 server_schema
              in
              let fields = Config_store.inspector_fields cfg in
              let find_f fk =
                List.find
                  (fun (f : Wire_config.schema_field) ->
                    String.equal f.full_key fk)
                  fields
              in
              (* 1. SSOT normalization checks *)
              let f_theme = find_f "tui.theme" in
              Alcotest.(check bool) "tui.theme normalized to Field_enum + Hot_reload"
                true
                (f_theme.kind
                 = Wire_config.Field_enum
                     (List.map Theme.preset_name Theme.all_presets)
                 && f_theme.reload_scope = Wire_config.Hot_reload
                 && f_theme.description
                    <> Some "Declared runtime.toml key tui.theme");
              let f_lang = find_f "tui.language" in
              Alcotest.(check bool) "tui.language normalized to Field_enum + Hot_reload"
                true
                (f_lang.kind = Wire_config.Field_enum [ "ko"; "en" ]
                 && f_lang.reload_scope = Wire_config.Hot_reload);
              let f_bs = find_f "tui.board_sort" in
              Alcotest.(check bool) "tui.board_sort normalized to canonical Field_enum + Hot_reload"
                true
                (f_bs.kind
                 = Wire_config.Field_enum Config_store.valid_board_sort_values
                 && f_bs.reload_scope = Wire_config.Hot_reload);
              let f_retired = find_f "tui.voice_send_on_stop" in
              Alcotest.(check bool) "retired tui.voice_send_on_stop is NOT normalized"
                true
                (f_retired.reload_scope = Wire_config.Restart_required
                 && f_retired.description
                    = Some "Declared runtime.toml key tui.voice_send_on_stop");
              List.iter
                (fun fk ->
                  let f = find_f fk in
                  Alcotest.(check bool)
                    (fk ^ " normalized to Hot_reload")
                    true (f.reload_scope = Wire_config.Hot_reload))
                [
                  "tui.hints_visible";
                  "tui.reduce_motion";
                ];
              (* 2. Live apply via Right / Left / Enter on tui.theme, tui.language, tui.board_sort *)
              let m_set =
                {
                  m0 with
                  nav =
                    {
                      m0.nav with
                      overlay = Some (Nav.Settings Nav.Settings_general_ui);
                    };
                  config = cfg;
                }
              in
              let is_pref_post pred cmds =
                List.exists
                  (function
                    | Cmd.Http_post { req = Cmd.Post_tui_preference submission; _ } ->
                        pred submission.change
                    | _ -> false)
                  cmds
              in
              let m_r, cmds_r =
                Update.step ~now:t1 m_set
                  (Msg.Key_event (key Keymap.Input.Right))
              in
              Alcotest.(check bool) "Right cycles tui.theme Midnight -> Arcade_hi"
                true (Theme.equal_preset m_r.theme_preset Theme.Arcade_hi);
              Alcotest.(check int) "Right on tui.theme leaves dirty_count = 0" 0
                (Config_store.dirty_count m_r.config);
              Alcotest.(check bool) "Right emits Pref_theme arcade_hi" true
                (is_pref_post
                   (function
                     | Wire_config.Pref_theme (Some "arcade_hi") -> true
                     | _ -> false)
                   cmds_r);
              let m_ent, cmds_ent =
                Update.step ~now:t1 m_r (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check bool) "Enter cycles tui.theme Arcade_hi -> Paper_light"
                true (Theme.equal_preset m_ent.theme_preset Theme.Paper_light);
              Alcotest.(check int) "Enter on tui.theme leaves dirty_count = 0" 0
                (Config_store.dirty_count m_ent.config);
              Alcotest.(check bool) "Enter waits for the active save" false
                (is_pref_post (fun _ -> true) cmds_ent);
              let confirm (m : Model.t) cmds =
                let submission =
                  List.find_map (function
                    | Cmd.Http_post { req = Cmd.Post_tui_preference submission; _ } -> Some submission
                    | _ -> None) cmds |> Option.get
                in
                let result = Ok (Wire_config.Preference_unchanged
                  { revision = Runtime_commit_wire.config_source_revision_of_text "[tui]";
                    warnings = [] }) in
                Update.step ~now:t1 m
                  (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_tui_preference { submission; result } })
              in
              let m_ent, next = confirm m_ent cmds_r in
              Alcotest.(check bool) "Enter emits Pref_theme paper_light after the previous save" true
                (is_pref_post
                   (function
                     | Wire_config.Pref_theme (Some "paper_light") -> true
                     | _ -> false)
                   next);
              let m_ent, _ = confirm m_ent next in
              let m_l, cmds_l =
                Update.step ~now:t1 m_ent
                  (Msg.Key_event (key Keymap.Input.Left))
              in
              Alcotest.(check bool) "Left reverts tui.theme Paper_light -> Arcade_hi"
                true (Theme.equal_preset m_l.theme_preset Theme.Arcade_hi);
              Alcotest.(check bool) "Left emits Pref_theme arcade_hi" true
                (is_pref_post
                   (function
                     | Wire_config.Pref_theme (Some "arcade_hi") -> true
                     | _ -> false)
                   cmds_l);
              (* Esc closes immediately with zero discard warning because dirty_count = 0 *)
              let m_esc, _ =
                Update.step ~now:t1 m_l
                  (Msg.Key_event (key Keymap.Input.Escape))
              in
              Alcotest.(check bool) "Esc closes Settings immediately without false discard trap"
                true (Option.is_none m_esc.nav.overlay);
              (* Stepping starts from live theme even if schema had older value *)
              let m_stale_schema =
                {
                  m_set with
                  theme_preset = Theme.Paper_light;
                  config = cfg;
                }
              in
              let m_from_live, _ =
                Update.step ~now:t1 m_stale_schema
                  (Msg.Key_event (key Keymap.Input.Right))
              in
              Alcotest.(check bool) "Right steps from live Paper_light -> Mono (ignoring stale schema midnight)"
                true (Theme.equal_preset m_from_live.theme_preset Theme.Mono);
              (* tui.language live apply *)
              let m_lang0 =
                { m_set with config = { m_set.config with selected_field_index = 1 } }
              in
              let m_lang1, cmds_lang =
                Update.step ~now:t1 m_lang0
                  (Msg.Key_event (key Keymap.Input.Right))
              in
              Alcotest.(check bool) "Right switches tui.language ko -> en" true
                (Say.equal_lang m_lang1.lang Say.Lang_en);
              Alcotest.(check int) "tui.language leaves dirty_count = 0" 0
                (Config_store.dirty_count m_lang1.config);
              Alcotest.(check bool) "tui.language emits Pref_language Lang_en" true
                (is_pref_post
                   (function
                     | Wire_config.Pref_language Say.Lang_en -> true
                     | _ -> false)
                   cmds_lang);
              (* tui.board_sort live apply *)
              let m_bs0 =
                { m_set with config = { m_set.config with selected_field_index = 2 } }
              in
              let m_bs1, cmds_bs =
                Update.step ~now:t1 m_bs0
                  (Msg.Key_event (key Keymap.Input.Right))
              in
              Alcotest.(check string) "Right updates board_sort recent -> hot"
                "hot"
                (Wire_board.board_sort_to_string
                   m_bs1.knowledge.board_sort_by);
              Alcotest.(check int) "tui.board_sort leaves dirty_count = 0" 0
                (Config_store.dirty_count m_bs1.config);
              Alcotest.(check bool) "tui.board_sort emits Pref_board_sort hot"
                true
                (is_pref_post
                   (function
                     | Wire_config.Pref_board_sort "hot" -> true
                     | _ -> false)
                   cmds_bs);
              (* Space on tui.theme emits 0 HTTP POSTs (strict local-only invariant) *)
              let has_any_http_post cmds =
                List.exists
                  (function Cmd.Http_post _ -> true | _ -> false)
                  cmds
              in
              let m_sp_theme, cmds_sp_theme =
                Update.step ~now:t1 m_set (Msg.Key_event (char_key " "))
              in
              Alcotest.(check bool) "Space on tui.theme emits 0 HTTP POSTs"
                false (has_any_http_post cmds_sp_theme);
              Alcotest.(check bool) "Space on tui.theme does not mutate theme"
                true (Theme.equal_preset m_sp_theme.theme_preset m_set.theme_preset);
              (* Non-Post_tui_preference key (tui.hints_visible) stays dirty=1 for Ctrl+S,
                 and Space toggles Field_bool locally with 0 HTTP POSTs *)
              let m_hints0 =
                { m_set with config = { m_set.config with selected_field_index = 3 } }
              in
              let m_hints_sp, cmds_hints_sp =
                Update.step ~now:t1 m_hints0 (Msg.Key_event (char_key " "))
              in
              Alcotest.(check int) "Space on tui.hints_visible stages local bool dirty=1"
                1 (Config_store.dirty_count m_hints_sp.config);
              Alcotest.(check bool) "Space on tui.hints_visible emits 0 HTTP POSTs"
                false (has_any_http_post cmds_hints_sp);
              let m_hints1, cmds_hints =
                Update.step ~now:t1 m_hints0
                  (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check int) "tui.hints_visible stays dirty=1 for Ctrl+S save"
                1 (Config_store.dirty_count m_hints1.config);
              Alcotest.(check bool) "tui.hints_visible emits 0 Post_tui_preference"
                false (is_pref_post (fun _ -> true) cmds_hints);
              (* Board [S] cycle matches Settings valid_board_sort_values 1:1 *)
              let m_board0 =
                {
                  m0 with
                  nav = { m0.nav with workspace = Nav.Knowledge };
                  knowledge =
                    Knowledge_store.set_tab Nav.Knowledge_board m0.knowledge;
                }
              in
              let rec collect_sorts n acc m =
                if n <= 0 then List.rev acc
                else
                  let m_next, _ =
                    Update.step ~now:t1 m (Msg.Key_event (char_key "S"))
                  in
                  collect_sorts (n - 1)
                    (Wire_board.board_sort_to_string
                       m_next.knowledge.board_sort_by
                    :: acc)
                    m_next
              in
              let cycled = collect_sorts 5 [] m_board0 in
              Alcotest.(check (list string))
                "Board [S] cycles canonical 5-value board_sort SSOT"
                [ "hot"; "trending"; "updated"; "discussed"; "recent" ] cycled;
              (* Fallback mode: CLI --theme / --lang with Unreported schema & preferences
                 preserves Unreported preferences on sync and steps from live CLI values;
                 non-canonical hyphenated prefs.theme canonicalizes cleanly. *)
              let m_cli_fb =
                {
                  m0 with
                  theme_preset = Theme.Paper_light;
                  cli_theme_override = true;
                  lang = Say.Lang_en;
                  cli_lang_override = true;
                  nav =
                    {
                      m0.nav with
                      overlay = Some (Nav.Settings Nav.Settings_general_ui);
                    };
                  config = Config_store.empty;
                }
              in
              let cfg_synced =
                Config_store.sync_live_tui_values
                  ~theme_preset:Theme.Paper_light ~lang:Say.Lang_en
                  Config_store.empty
              in
              Alcotest.(check bool)
                "sync_live_tui_values keeps Unreported preferences Unreported"
                false (Observed.is_value cfg_synced.preferences);
              let m_fb_theme, _ =
                Update.step ~now:t1 m_cli_fb
                  (Msg.Key_event (key Keymap.Input.Right))
              in
              Alcotest.(check bool)
                "Fallback mode Right steps CLI Paper_light -> Mono" true
                (Theme.equal_preset m_fb_theme.theme_preset Theme.Mono);
              let m_fb_lang0 =
                {
                  m_fb_theme with
                  config = { m_fb_theme.config with selected_field_index = 1 };
                }
              in
              let m_fb_lang1, _ =
                Update.step ~now:t1 m_fb_lang0
                  (Msg.Key_event (key Keymap.Input.Right))
              in
              Alcotest.(check bool)
                "Fallback mode Right steps CLI Lang_en -> Lang_ko" true
                (Say.equal_lang m_fb_lang1.lang Say.Lang_ko);
              let cfg_hyphen =
                Config_store.apply_preferences ~observed_at:t0
                  {
                    Wire_config.theme = Some "paper-light";
                    language = Some Say.Lang_ko;
                    board_sort = None;
                    reduce_motion = Some false;
                    hints_visible = Some true;
                    coalesce_queued_input = None;
                    send_on_stop = None;
                    audio_input_device = None;
                    pele_timeout_s = None;
                  }
                  Config_store.empty
              in
              let fb_theme_val =
                match Config_store.selected_field cfg_hyphen with
                | Some { value = Wire_config.Val_string s; _ } -> s
                | _ -> ""
              in
              Alcotest.(check string)
                "Fallback mode canonicalizes hyphenated 'paper-light' -> 'paper_light'"
                "paper_light" fb_theme_val;
              (* 3. Pane_inspector Left NEVER teleports to Pane_tree on string / read-only / secret *)
              List.iter
                (fun (lbl, idx) ->
                  let m_i =
                    {
                      m_set with
                      config =
                        {
                          m_set.config with
                          settings_pane = Config_store.Pane_inspector;
                          selected_field_index = idx;
                        };
                    }
                  in
                  let m_after, _ =
                    Update.step ~now:t1 m_i
                      (Msg.Key_event (key Keymap.Input.Left))
                  in
                  Alcotest.(check bool)
                    (lbl ^ ": Left stays in Pane_inspector")
                    true
                    (Config_store.equal_settings_pane
                       m_after.config.settings_pane Config_store.Pane_inspector))
                [
                  ("Field_string", 9);
                  ("read-only", 10);
                  ("secret", 11);
                ];
              (* 4. Tab Tree<->Inspector & enter_inspector on same section preserve row index;
                    switching to a DIFFERENT section resets to 0. *)
              let m_row2 =
                {
                  m_set with
                  config = { m_set.config with selected_field_index = 2 };
                }
              in
              let m_t1, _ =
                Update.step ~now:t1 m_row2
                  (Msg.Key_event (key Keymap.Input.Tab))
              in
              Alcotest.(check bool) "Tab moves to Pane_tree" true
                (Config_store.equal_settings_pane m_t1.config.settings_pane
                   Config_store.Pane_tree);
              let m_t2, _ =
                Update.step ~now:t1 m_t1
                  (Msg.Key_event (key Keymap.Input.Tab))
              in
              Alcotest.(check int) "Tab back preserves selected_field_index = 2"
                2 m_t2.config.selected_field_index;
              let m_t3, _ =
                Update.step ~now:t1 m_t2
                  (Msg.Key_event (key Keymap.Input.Tab))
              in
              let m_reenter, _ =
                Update.step ~now:t1 m_t3
                  (Msg.Key_event (key Keymap.Input.Enter))
              in
              Alcotest.(check bool) "Enter on same tree section enters Pane_inspector"
                true
                (Config_store.equal_settings_pane
                   m_reenter.config.settings_pane Config_store.Pane_inspector);
              Alcotest.(check int) "enter_inspector on same section preserves row 2"
                2 m_reenter.config.selected_field_index;
              let m_tree_again, _ =
                Update.step ~now:t1 m_reenter
                  (Msg.Key_event (key Keymap.Input.Tab))
              in
              let m_diff_sec, _ =
                Update.step ~now:t1 m_tree_again
                  (Msg.Key_event (key Keymap.Input.Down))
              in
              Alcotest.(check int) "moving to a different tree row resets selected_field_index to 0"
                0 m_diff_sec.config.selected_field_index;
              (* 5. Unified < / > (Step_context_item) steps Published Artifact revisions
                    on Knowledge > Artifacts split and zoomed detail (with { / } alias preserved) *)
              let art_entry : Wire_artifacts.artifact_entry =
                {
                  id = "art-rev-1";
                  revision = 2;
                  title = "Rev Test Artifact";
                  summary = "Artifact revision summary";
                  author = "alpha-builder";
                  created_at_unix = 1_795_254_000.0;
                  body =
                    {
                      sha256 = String.make 64 'a';
                      bytes = 128;
                      mime = "text/markdown";
                    };
                }
              in
              let mk_rev revision title sha_ch bytes created_at_unix :
                  Wire_artifacts.artifact_revision_summary =
                {
                  revision;
                  title;
                  summary = title;
                  format = `Markdown;
                  author = "alpha-builder";
                  created_at_unix = Some created_at_unix;
                  sha256 = String.make 64 sha_ch;
                  bytes;
                  mime_type = "text/markdown";
                  preview = None;
                  task_id = None;
                  goal_id = None;
                }
              in
              let art_detail : Wire_artifacts.published_artifact_detail =
                {
                  artifact = art_entry;
                  content = "# Rev 2";
                  sharing = Some { access = Wire_artifacts.Private; version = 0 };
                  revisions =
                    [
                      mk_rev 1 "Rev 1" '1' 64 1_795_253_900.0;
                      mk_rev 2 "Rev 2" 'a' 128 1_795_254_000.0;
                      mk_rev 3 "Rev 3" '3' 192 1_795_254_200.0;
                    ];
                }
              in
              let k_art =
                Knowledge_state.empty
                |> Knowledge_store.set_tab Nav.Knowledge_artifacts
                |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art_entry ]
                |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0
                     art_detail
              in
              let has_rev_get want_rev cmds =
                List.exists
                  (function
                    | Cmd.Http_get
                        {
                          req =
                            Cmd.Get_artifact_detail
                              { id = "art-rev-1"; revision = Some r };
                          _;
                        } ->
                        Int.equal r want_rev
                    | _ -> false)
                  cmds
              in
              let m_art =
                {
                  m0 with
                  nav = { m0.nav with workspace = Nav.Knowledge };
                  knowledge = k_art;
                }
              in
              let _, cmds_lt =
                Update.step ~now:t1 m_art (Msg.Key_event (char_key "<"))
              in
              Alcotest.(check bool) "Knowledge > Artifacts '<' steps to revision 1"
                true (has_rev_get 1 cmds_lt);
              let _, cmds_gt =
                Update.step ~now:t1 m_art (Msg.Key_event (char_key ">"))
              in
              Alcotest.(check bool) "Knowledge > Artifacts '>' steps to revision 3"
                true (has_rev_get 3 cmds_gt);
              let other = { art_entry with id = "other-publication" } in
              let waiting =
                let knowledge =
                  k_art
                  |> Knowledge_documents_store.apply_artifacts ~observed_at:t0
                       [ art_entry; other ]
                  |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t1
                       art_detail
                  |> Knowledge_documents_store.select_artifact_by_id ~id_or_sha:other.id
                in
                { m_art with knowledge }
              in
              let next, steps =
                Update.step ~now:t2 waiting (Msg.Key_event (char_key "<"))
              in
              Alcotest.(check bool) "another publication cannot step the last body's history"
                false (has_rev_get 1 steps);
              Alcotest.(check bool) "a revision from the previous selection is not pending"
                true (Option.is_none next.knowledge.pending_artifact_revision);
              (match View_freshness.mode waiting with
              | View_freshness.Synced_snapshot { observed_at; _ } ->
                  Alcotest.(check bool) "only the list has answered for the new selection"
                    true (Option.equal Clock.Mono.equal (Some t0) observed_at)
              | View_freshness.Live_sse _ | View_freshness.Snapshot_only _ ->
                  Alcotest.fail "expected the artifact list observation");
              let _, cmds_lbrace =
                Update.step ~now:t1 m_art (Msg.Key_event (char_key "{"))
              in
              Alcotest.(check bool) "Knowledge > Artifacts '{' alias still steps to revision 1"
                true (has_rev_get 1 cmds_lbrace);
              let _, cmds_rbrace =
                Update.step ~now:t1 m_art (Msg.Key_event (char_key "}"))
              in
              Alcotest.(check bool) "Knowledge > Artifacts '}' alias still steps to revision 3"
                true (has_rev_get 3 cmds_rbrace);
              let m_zoomed =
                { m_art with nav = { m_art.nav with zoomed = true } }
              in
              let _, cmds_zoom_lt =
                Update.step ~now:t1 m_zoomed (Msg.Key_event (char_key "<"))
              in
              Alcotest.(check bool) "Zoomed Artifacts '<' steps to revision 1" true
                (has_rev_get 1 cmds_zoom_lt);
              let _, cmds_zoom_gt =
                Update.step ~now:t1 m_zoomed (Msg.Key_event (char_key ">"))
              in
              Alcotest.(check bool) "Zoomed Artifacts '>' steps to revision 3" true
                (has_rev_get 3 cmds_zoom_gt))
      ; Alcotest.test_case
            "R6: cross-target config patch/error does not clobber active target dirty fields"
            `Quick
            (fun () ->
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let cfg_alpha =
                Config_store.empty
                |> Config_store.set_target (Wire_config.Target_keeper "alpha")
                |> Config_store.stage_patch ~full_key:"keeper.model"
                     (Wire_config.Set_scalar
                        { table = "keeper"; key = "model"; value = "m1" })
              in
              let cfg_beta =
                cfg_alpha
                |> Config_store.set_target (Wire_config.Target_keeper "beta")
                |> Config_store.stage_patch ~full_key:"keeper.model"
                     (Wire_config.Set_scalar
                        { table = "keeper"; key = "model"; value = "m2" })
              in
              let m1 = { m0 with config = cfg_beta } in
              let resp : Wire_config.patch_response =
                {
                  applied = true;
                  dry_run = false;
                  target = "keeper:alpha";
                  changed = true;
                  before_sha256 = "a";
                  new_sha256 = "b";
                  snapshot_id = Some "snap-1";
                  snapshot_path = None;
                  reload_scope = Wire_config.Next_turn;
                  diff_hunks = [];
                  validation_warnings = [];
                }
              in
              let m2, cmds2 =
                config_reply m1
                  (keeper_save
                     [ Wire_config.Set_scalar
                         { table = "keeper"; key = "model"; value = "m1" } ])
                  (Ok resp)
              in
              Alcotest.(check int)
                "beta dirty_fields preserved after alpha save" 1
                (Config_store.dirty_count m2.config);
              Alcotest.(check bool)
                "no schema refetch issued for beta after alpha save" false
                (List.exists
                   (function
                     | Cmd.Http_get { req = Cmd.Get_config_schema _; _ } -> true
                     | _ -> false)
                   cmds2);
              let m3, _ =
                Update.step ~now:t2 m2
                  (Msg.Http_reply
                     {
                       epoch = m2.epoch;
                       reply =
                         Msg.Reply_config_schema
                           {
                             target = Wire_config.Target_keeper "alpha";
                             meta = [];
                             result =
                               Error
                                 (Msg.Http_error
                                    { status = 500; body = "boom"; api_error = None });
                           };
                     })
              in
              Alcotest.(check bool)
                "stale alpha schema error does not fail beta schema slot" false
                (match m3.config.schema with Observed.Failed _ -> true | _ -> false))
      ; Alcotest.test_case
            "an edit made while a settings save is out stays staged" `Quick
            (fun () ->
              let set key value =
                Wire_config.Set_scalar { table = "keeper"; key; value }
              in
              let stage key value =
                Config_store.stage_patch ~full_key:("keeper." ^ key) (set key value)
              in
              let toggle ?(value_state = Wire_config.Written_unlike_shipped) key config =
                let field : Wire_config.schema_field =
                  {
                    table = "keeper";
                    key;
                    full_key = "keeper." ^ key;
                    label = key;
                    env = None;
                    description = None;
                    kind = Wire_config.Field_bool;
                    value = Wire_config.Val_bool false;
                    default_value = Some (Wire_config.Val_bool false);
                    provenance = Wire_config.Prov_default;
                    value_state;
                    shipped_value = None;
                    reload_scope = Wire_config.Hot_reload;
                    secret = false;
                    writable = true;
                  }
                in
                match Config_store.step_field ~delta:1 field config with
                | Ok (next, _) -> next
                | Error reason -> Alcotest.fail reason
              in
              let flag key value =
                Wire_config.Set_bool { table = "keeper"; key; value }
              in
              let inherited = toggle ~value_state:Wire_config.Inherited "loud" in
              let sent = [ flag "enabled" true; flag "loud" true; set "group" "g1"; set "model" "m1" ] in
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let config =
                Config_store.empty
                |> Config_store.set_target (Wire_config.Target_keeper "alpha")
                |> toggle "enabled" |> inherited |> stage "group" "g1" |> stage "model" "m1"
                |> Config_store.mark_save_in_flight
                |> toggle "enabled" |> inherited |> stage "model" "m2" |> stage "voice" "v1"
                |> toggle "mute" |> toggle "mute"
              in
              let resp : Wire_config.patch_response =
                {
                  applied = true;
                  dry_run = false;
                  target = "keeper:alpha";
                  changed = true;
                  before_sha256 = "a";
                  new_sha256 = "b";
                  snapshot_id = None;
                  snapshot_path = None;
                  reload_scope = Wire_config.Next_turn;
                  diff_hunks = [];
                  validation_warnings = [];
                }
              in
              let saved, _ =
                config_reply { m0 with config } (keeper_save sent) (Ok resp)
              in
              let staged (config : Config_store.t) =
                List.map fst (Config_store.String_map.bindings config.dirty_fields)
              in
              let later =
                [ "keeper.enabled"; "keeper.loud"; "keeper.model"; "keeper.voice" ]
              in
              Alcotest.(check (list string)) "the saved edit is gone, the later ones stay"
                later (staged saved.config);
              let edit key =
                Config_store.String_map.find_opt key saved.config.dirty_fields
              in
              Alcotest.(check bool) "a written field put back is staged as it was" true
                (edit "keeper.enabled" = Some (flag "enabled" false));
              Alcotest.(check bool) "an inherited field put back is removed again" true
                (edit "keeper.loud"
                 = Some (Wire_config.Remove_key { table = "keeper"; key = "loud" }));
              let returned =
                saved.config
                |> Config_store.set_target (Wire_config.Target_keeper "beta")
                |> Config_store.set_target (Wire_config.Target_keeper "alpha")
              in
              Alcotest.(check (list string)) "they are still there after another target"
                later (staged returned))
      ; Alcotest.test_case
            "Runtime Prompts & Params focus sort, fallback, search, and Alt+M toggle"
            `Quick (fun () ->
              let mk_prompt ?(source = Prompts_graphql_t.FILE) ?saved key :
                  Wire_prompts.prompt_item =
                let text_of (held_back_reason, default_moved) :
                    Wire_prompts.saved_text =
                  {
                    node_id = "text-" ^ key;
                    key;
                    value = "ovr-" ^ key;
                    held_back_reason;
                    default_moved;
                    revision = "r-" ^ key;
                  }
                in
                {
                  node_id = "prompt-" ^ key;
                  key;
                  category = "keeper";
                  operator_surface = "tui";
                  description = "desc-" ^ key;
                  effective = "body-" ^ key;
                  source;
                  saved = Option.map text_of saved;
                  revision = "r-" ^ key;
                  template_variables = [];
                }
              in
              let in_force = (None, false) in
              let in_force_over_another_default = (None, true) in
              let held_back = (Some "it cannot render", true) in
              let prompt_keys rt =
                List.map
                  (fun (p : Wire_prompts.prompt_item) -> p.key)
                  (Runtime_prompts_store.filtered_prompts rt)
              in
              let prompts_cat : Wire_prompts.prompts_catalog =
                {
                  prompts =
                    [
                      mk_prompt "def.a";
                      mk_prompt ~source:Prompts_graphql_t.OVERRIDE ~saved:in_force "ovr.a";
                      mk_prompt ~saved:held_back "def.b";
                      mk_prompt ~source:Prompts_graphql_t.OVERRIDE
                        ~saved:in_force_over_another_default "drift.a";
                      mk_prompt ~source:Prompts_graphql_t.MISSING "miss.a";
                      mk_prompt ~source:Prompts_graphql_t.MISSING ~saved:in_force "miss.b";
                      mk_prompt ~source:Prompts_graphql_t.OVERRIDE ~saved:in_force "ovr.b";
                    ];
                  held_back = [];
                }
              in
              let rt_base =
                Runtime_state.empty
                |> Runtime_state.set_tab Nav.Runtime_tools_usage
                |> Runtime_state.set_tools_subview
                     Runtime_state.Tools_prompts_presets
              in
              Alcotest.(check bool)
                "default pp_customized_only is true" true
                rt_base.pp_customized_only;
              let rt_p =
                rt_base
                |> Runtime_prompts_store.apply_prompts_catalog ~observed_at:t0
                     prompts_cat
              in
              Alcotest.(check (list string))
                "Sec_prompts focused mode stably sorts [MISS] -> [DRIFT] -> [OVR] and hides [DEF]"
                [ "miss.a"; "miss.b"; "drift.a"; "ovr.a"; "ovr.b" ]
                (prompt_keys rt_p);
              Alcotest.(check int)
                "Sec_prompts pp_hidden_default_count counts hidden defaults" 2
                (Runtime_prompts_store.pp_hidden_default_count rt_p);
              let rt_p_all = Runtime_prompts_store.toggle_pp_customized_only rt_p in
              Alcotest.(check bool)
                "toggle_pp_customized_only switches to false" false
                rt_p_all.pp_customized_only;
              Alcotest.(check (list string))
                "Sec_prompts all mode keeps stable urgency sort including [DEF]"
                [
                  "miss.a";
                  "miss.b";
                  "drift.a";
                  "ovr.a";
                  "ovr.b";
                  "def.a";
                  "def.b";
                ]
                (prompt_keys rt_p_all);
              Alcotest.(check int)
                "Sec_prompts pp_hidden_default_count is 0 when showing all" 0
                (Runtime_prompts_store.pp_hidden_default_count rt_p_all);
              let rt_p_search =
                rt_p |> Runtime_store.set_filter "  def.  "
              in
              Alcotest.(check (list string))
                "Sec_prompts non-empty filter searches untouched defaults even when pp_customized_only=true"
                [ "def.a"; "def.b" ]
                (prompt_keys rt_p_search);
              Alcotest.(check int)
                "Sec_prompts pp_hidden_default_count is 0 during active search" 0
                (Runtime_prompts_store.pp_hidden_default_count rt_p_search);
              let rt_p_clean =
                rt_base
                |> Runtime_prompts_store.apply_prompts_catalog ~observed_at:t0
                     {
                       prompts = [ mk_prompt "def.only1"; mk_prompt "def.only2" ];
                       held_back = [];
                     }
              in
              Alcotest.(check (list string))
                "Sec_prompts falls back to all defaults when 0 urgent prompts exist"
                [ "def.only1"; "def.only2" ]
                (prompt_keys rt_p_clean);
              Alcotest.(check int)
                "Sec_prompts fallback reports 0 hidden defaults" 0
                (Runtime_prompts_store.pp_hidden_default_count rt_p_clean);
              let rt_p_def_sel =
                {
                  rt_p_all with
                  pp_selected_index = 6;
                  pp_scroll_offset = 4;
                  detail_scroll_offset = 12;
                }
              in
              let rt_p_clamped =
                Runtime_prompts_store.toggle_pp_customized_only rt_p_def_sel
              in
              Alcotest.(check int)
                "hiding selected default clamps pp_selected_index" 4
                rt_p_clamped.pp_selected_index;
              Alcotest.(check int)
                "hiding selected default clamps pp_scroll_offset" 4
                rt_p_clamped.pp_scroll_offset;
              Alcotest.(check int)
                "hiding selected default resets detail_scroll_offset" 0
                rt_p_clamped.detail_scroll_offset;
              Alcotest.(check int)
                "Sec_presets reports 0 hidden defaults" 0
                (Runtime_prompts_store.pp_hidden_default_count
                   (Runtime_state.set_prompts_presets_section
                      Runtime_state.Sec_presets rt_p));
              Alcotest.(check int)
                "Sec_async_requests reports 0 hidden defaults" 0
                (Runtime_prompts_store.pp_hidden_default_count
                   (Runtime_state.set_prompts_presets_section
                      Runtime_state.Sec_async_requests rt_p));
              let alt_m : Keymap.Input.key_event =
                {
                  key = Keymap.Input.Char "m";
                  mods = { ctrl = false; alt = true; shift = false };
                }
              in
              let runtime_chain =
                Keymap.scope_chain_of_focus (Nav.Workspace_focused Nav.Runtime)
              in
              Alcotest.(check bool)
                "Alt+M is unbound in Keymap Workspace_focused Runtime chain"
                true
                (Option.is_none
                   (Keymap.dispatch ~scope_chain:runtime_chain alt_m));
              let m0 = Model.initial ~auth_session:Rbac.admin_session () in
              let m_prompts =
                {
                  m0 with
                  nav = { m0.nav with workspace = Nav.Runtime; pane_index = 0 };
                  runtime =
                    { rt_p with pp_selected_index = 3; pp_scroll_offset = 1 };
                }
              in
              let m_p1, _ =
                Update.step ~now:t0 m_prompts (Msg.Key_event alt_m)
              in
              Alcotest.(check bool) "Alt+M toggles Sec_prompts to show all"
                false m_p1.runtime.pp_customized_only;
              Alcotest.(check (option string))
                "Alt+M preserves selected prompt key when showing all"
                (Some "ovr.a")
                (Option.map
                   (fun (p : Wire_prompts.prompt_item) -> p.key)
                   (Runtime_prompts_store.selected_prompt_item m_p1.runtime));
              let m_p2, _ = Update.step ~now:t0 m_p1 (Msg.Key_event alt_m) in
              Alcotest.(check bool)
                "2nd Alt+M toggles Sec_prompts back to focused" true
                m_p2.runtime.pp_customized_only;
              Alcotest.(check (option string))
                "2nd Alt+M preserves selected prompt key"
                (Some "ovr.a")
                (Option.map
                   (fun (p : Wire_prompts.prompt_item) -> p.key)
                   (Runtime_prompts_store.selected_prompt_item m_p2.runtime));
              let m_presets =
                {
                  m_prompts with
                  runtime =
                    Runtime_state.set_prompts_presets_section
                      Runtime_state.Sec_presets m_prompts.runtime;
                }
              in
              let m_presets1, _ =
                Update.step ~now:t0 m_presets (Msg.Key_event alt_m)
              in
              Alcotest.(check bool)
                "Alt+M is a no-op on Sec_presets" true
                m_presets1.runtime.pp_customized_only;
              let m_filter_focused =
                {
                  m_prompts with
                  nav = { m_prompts.nav with filter_focused = true };
                }
              in
              let m_filter_after, _ =
                Update.step ~now:t0 m_filter_focused (Msg.Key_event alt_m)
              in
              Alcotest.(check bool)
                "Alt+M is intercepted when filter_focused=true" true
                m_filter_after.runtime.pp_customized_only;
              let m_modal, _ =
                Nav_forms.open_inline_modal m_prompts Nav.Preset_create_form
              in
              let m_modal_after, _ =
                Update.step ~now:t0 m_modal (Msg.Key_event alt_m)
              in
              Alcotest.(check bool)
                "Alt+M is intercepted when an inline modal is open" true
                m_modal_after.runtime.pp_customized_only)
      ] )
  ]
