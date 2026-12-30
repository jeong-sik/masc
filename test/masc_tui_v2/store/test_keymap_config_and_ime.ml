open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture

(* ---------- Pillar 1: Editable Keeper_config & Settings Pane_inspector ←/→ ---------- *)

let mk_keeper_rich_schema ~keeper : Wire_config.config_schema =
  let mk_f ~table ~key ~label ~kind ~value ?(writable = true) ?(secret = false)
      ?(description = None) () : Wire_config.schema_field =
    {
      table;
      key;
      full_key = table ^ "." ^ key;
      label;
      env = None;
      description;
      kind;
      value;
      default_value = Some value;
      provenance = Wire_config.Prov_keeper;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret;
      writable;
    }
  in
  let extra_fields =
    List.init 10 (fun i ->
        mk_f ~table:"safety"
          ~key:(Printf.sprintf "limit_%02d" i)
          ~label:(Printf.sprintf "Limit %02d" i)
          ~kind:(Wire_config.Field_int { min = Some 1; max = Some 99 })
          ~value:(Wire_config.Val_int (10 + i))
          ~description:(Some (Printf.sprintf "Safety ceiling number %d" i))
          ())
  in
  {
    target = Wire_config.Target_keeper keeper;
    keeper = Some keeper;
    file_exists = true;
    file_sha256 = "sha-keeper-rich";
    sections =
      [
        {
          id = "identity";
          category = Wire_config.Cat_keepers_companies;
          title = "Identity";
          fields =
            [
              mk_f ~table:"keeper" ~key:"activation_mode"
                ~label:"Activation Mode"
                ~kind:(Wire_config.Field_enum [ "manual"; "on_demand"; "autonomous" ])
                ~value:(Wire_config.Val_string "on_demand")
                ~description:(Some "Turn wake policy") ();
              mk_f ~table:"keeper" ~key:"paused" ~label:"Paused"
                ~kind:Wire_config.Field_bool ~value:(Wire_config.Val_bool false)
                ();
              mk_f ~table:"keeper" ~key:"max_turns" ~label:"Max Turns"
                ~kind:(Wire_config.Field_int { min = Some 1; max = Some 5 })
                ~value:(Wire_config.Val_int 3) ();
              mk_f ~table:"keeper" ~key:"instructions" ~label:"Instructions"
                ~kind:Wire_config.Field_string
                ~value:(Wire_config.Val_string "Initial instructions") ();
            ];
        };
        {
          id = "voice";
          category = Wire_config.Cat_voice_integrations;
          title = "Voice";
          fields =
            [
              mk_f ~table:"runtime" ~key:"temperature" ~label:"Temperature"
                ~kind:
                  (Wire_config.Field_float
                     {
                       lower = Some (Wire_config.Inclusive 0.0);
                       upper = Some (Wire_config.Inclusive 1.0);
                     })
                ~value:(Wire_config.Val_float 0.5) ();
              mk_f ~table:"runtime" ~key:"tags" ~label:"Tags"
                ~kind:Wire_config.Field_string_list
                ~value:(Wire_config.Val_string_list [ "ops"; "prod" ]) ();
              mk_f ~table:"runtime" ~key:"api_secret" ~label:"API Secret"
                ~kind:Wire_config.Field_secret
                ~value:
                  (Wire_config.Val_secret
                     {
                       configured = true;
                       source = Wire_config.Secret_inline_redacted;
                     })
                ~writable:false ~secret:true ();
              mk_f ~table:"runtime" ~key:"readonly_id" ~label:"Readonly ID"
                ~kind:Wire_config.Field_string
                ~value:(Wire_config.Val_string "ro-42") ~writable:false ();
            ];
        };
        {
          id = "safety";
          category = Wire_config.Cat_sandbox_ssh;
          title = "Safety Limits";
          fields = extra_fields;
        };
      ];
  }

let test_pillar1_keeper_config_and_settings_lr () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let rich_schema = mk_keeper_rich_schema ~keeper:"alpha" in
  let rich_cfg =
    Config_store.empty
    |> Config_store.set_target (Wire_config.Target_keeper "alpha")
    |> Config_store.set_tab Nav.Settings_sandbox_ssh
       (* Deliberately mismatch active_tab to prove keeper_visible_fields NEVER filters by active_tab *)
    |> Config_store.apply_schema ~observed_at:t0 rich_schema
  in
  let check_patch label ~dry_run op cmds =
    let posted =
      cmds
      |> List.filter_map (function Cmd.Http_post { req; _ } -> Some req | _ -> None)
    in
    let expected : Wire_config.patch_request =
      { target = Wire_config.Target_keeper "alpha"; keeper_name = Some "alpha";
        expected_sha256 = Some rich_schema.file_sha256; dry_run; ops = [op] }
    in
    Alcotest.(check bool) label true
      (match posted with
       | [ Cmd.Post_config_patch { patch; _ } ] -> patch = expected
       | _ -> false)
  in
  let verify_keeper_config_context ~label m0 =
    Alcotest.(check bool) (label ^ ": is_keeper_config_active = true") true
      (Pane_focus.is_keeper_config_active m0);
    let fields = List.concat_map (fun (section : Wire_config.schema_section) -> section.fields) rich_schema.sections in
    let last = List.length fields - 1 in
    let m_dn =
      List.init (List.length fields + 1) (fun _ -> mk_key Keymap.Input.Down) |> step_keys m0 |> fst
    in
    Alcotest.(check int) (label ^ ": ArrowDown reaches the final schema field and stops")
      last m_dn.config.selected_field_index;
    let m_home, _ = step m_dn (mk_key Keymap.Input.Home) in
    Alcotest.(check int) (label ^ ": Home selects the first field") 0
      m_home.config.selected_field_index;
    let m_end, _ = step m_home (mk_key Keymap.Input.End) in
    Alcotest.(check int) (label ^ ": End selects the final schema field") last
      m_end.config.selected_field_index;
    (* 2. ←/→ NEVER switches tab; cycles Field_enum and unstages back to original *)
    let m_enum_r, _ = step m_home (mk_key Keymap.Input.Right) in
    Alcotest.(check bool) (label ^ ": Right stays on Keeper_config (not hijacked)")
      true (Pane_focus.is_keeper_config_active m_enum_r);
    Alcotest.(check int) (label ^ ": Right on enum stages 1 patch") 1
      (Config_store.dirty_count m_enum_r.config);
    let _, mode_save = step m_enum_r (char_key ~ctrl:true "s") in
    check_patch (label ^ ": Ctrl+S saves the selected Keeper's activation mode") ~dry_run:false
      (Wire_config.Set_scalar { table = "keeper"; key = "activation_mode"; value = "autonomous" })
      mode_save;
    let m_enum_l, _ = step m_enum_r (mk_key Keymap.Input.Left) in
    Alcotest.(check int) (label ^ ": Left back to original unstages to 0") 0
      (Config_store.dirty_count m_enum_l.config);
    (* Left from the original mode selects manual. *)
    let m_enum_wrap, _ = step m_enum_l (mk_key Keymap.Input.Left) in
    Alcotest.(check int) (label ^ ": Left stages the previous mode") 1
      (Config_store.dirty_count m_enum_wrap.config);
    (* 3. Field_bool: Right/Space toggles and unstages back *)
    let m_bool, _ = step m_home (mk_key Keymap.Input.Down) in
    let m_bool_t, _ = step m_bool (char_key " ") in
    Alcotest.(check int) (label ^ ": Space toggles Field_bool (dirty=1)") 1
      (Config_store.dirty_count m_bool_t.config);
    let m_bool_t2, _ = step m_bool_t (mk_key Keymap.Input.Left) in
    Alcotest.(check int) (label ^ ": Left toggles Field_bool back (dirty=0)") 0
      (Config_store.dirty_count m_bool_t2.config);
    (* 4. Field_int clamped to [1; 5] *)
    let m_int, _ = step_keys m_home [ mk_key Keymap.Input.Down; mk_key Keymap.Input.Down ] in
    let m_int_hi, _ =
      step_keys m_int (List.init 6 (fun _ -> mk_key Keymap.Input.Right))
    in
    Alcotest.(check bool) (label ^ ": Field_int clamps at max=5") true
      (match
         Config_store.String_map.find_opt "keeper.max_turns"
           m_int_hi.config.dirty_fields
       with
       | Some (Wire_config.Set_int { value = 5; _ }) -> true
       | _ -> false);
    (* 5. Field_float steps by 0.1 clamped to [0.0; 1.0] *)
    let m_flt, _ =
      step_keys m_home (List.init 4 (fun _ -> mk_key Keymap.Input.Down))
    in
    let m_flt1, _ = step m_flt (mk_key Keymap.Input.Right) in
    Alcotest.(check bool) (label ^ ": Field_float steps +0.1 -> 0.6") true
      (match
         Config_store.String_map.find_opt "runtime.temperature"
           m_flt1.config.dirty_fields
       with
       | Some (Wire_config.Set_float { value; _ }) ->
           Float.abs (value -. 0.6) < 0.001
       | _ -> false);
    (* 6. Field_string: Right shows toast, Enter opens inline edit + Paste + Enter commits + Esc cancels *)
    let m_str, _ =
      step_keys m_home (List.init 3 (fun _ -> mk_key Keymap.Input.Down))
    in
    let m_str_r, _ = step m_str (mk_key Keymap.Input.Right) in
    Alcotest.(check int) (label ^ ": Right on string leaves dirty=0") 0
      (Config_store.dirty_count m_str_r.config);
    let m_edit, _ = step m_str (mk_key Keymap.Input.Enter) in
    Alcotest.(check bool) (label ^ ": Enter opens inline edit") true
      (Config_store.is_editing_field m_edit.config
       && Pane_focus.is_text_capture_active m_edit);
    let m_edit_p, _ = Update.step ~now:t0 m_edit (Msg.Paste_text "-v2") in
    let m_edit_c, _ = step m_edit_p (mk_key Keymap.Input.Enter) in
    Alcotest.(check bool) (label ^ ": Enter commits inline edit") true
      ((not (Config_store.is_editing_field m_edit_c.config))
       && Config_store.dirty_count m_edit_c.config = 1);
    (* Space on non-bool emits ZERO POSTs (safe local-only); explicit 'd' emits dry-run Post_config_patch *)
    let _, cmds_space_kc = step m_edit_c (char_key " ") in
    Alcotest.(check bool) (label ^ ": Space emits ZERO Post_config_patch") false
      (has_cmd
         (function
           | Cmd.Http_post _ -> true
           | _ -> false)
         cmds_space_kc);
    let edited_instructions =
      Wire_config.Set_scalar { table = "keeper"; key = "instructions"; value = "Initial instructions-v2" }
    in
    let _, cmds_dry = step m_edit_c (char_key "d") in
    check_patch (label ^ ": preview carries the staged edit and observed revision") ~dry_run:true edited_instructions cmds_dry;
    let _, cmds_save = step m_edit_c (char_key ~ctrl:true "s") in
    check_patch (label ^ ": Ctrl+S commits the staged edit and observed revision") ~dry_run:false edited_instructions cmds_save;
    let m_del, _ = step m_str (mk_key Keymap.Input.Delete) in
    Alcotest.(check bool) (label ^ ": Delete stages Remove_key") true
      (match
         Config_store.String_map.find_opt "keeper.instructions"
           m_del.config.dirty_fields
       with
       | Some (Wire_config.Remove_key _) -> true
       | _ -> false);
    let _, cmds_remove = step m_del (char_key ~ctrl:true "s") in
    check_patch (label ^ ": Ctrl+S sends the staged removal") ~dry_run:false
      (Wire_config.Remove_key { table = "keeper"; key = "instructions" }) cmds_remove;
    let m_sec, _ =
      step_keys m_home (List.init 6 (fun _ -> mk_key Keymap.Input.Down))
    in
    let m_sec_r, _ = step m_sec (mk_key Keymap.Input.Right) in
    Alcotest.(check int) (label ^ ": Secret field refuses Right step") 0
      (Config_store.dirty_count m_sec_r.config);
    (* The Keeper search and the fleet search have separate state. *)
    let m_f1, _ = step m_home (char_key "/") in
    let m_f2, _ = type_str m_f1 "limit_09" in
    let m_f3, _ = step m_f2 (mk_key Keymap.Input.Enter) in
    Alcotest.(check string) (label ^ ": '/' sets config.search_query") "limit_09"
      m_f3.config.search_query;
    Alcotest.(check string) (label ^ ": '/' leaves fleet.filter_query untouched") ""
      m_f3.fleet.filter_query;
    Alcotest.(check int) (label ^ ": filtered keeper_visible_fields = 1") 1
      (List.length (Config_store.keeper_visible_fields ~lang:m_f3.lang m_f3.config));
    let m_f_edit, _ = step m_f3 (mk_key Keymap.Input.Enter) in
    (* Mouse wheel while editing cancels editing_field_key cleanly *)
    let m_wheel, _ =
      Update.step ~now:t0 m_f_edit
        (Msg.Mouse_event
           (Keymap.Input.Wheel
              { dir = Keymap.Input.Wheel_down; col = 50; row = 12 }))
    in
    Alcotest.(check bool) (label ^ ": Mouse wheel cancels editing_field_key")
      false (Config_store.is_editing_field m_wheel.config);
    let m_esc1, _ = step m_f_edit (mk_key Keymap.Input.Escape) in
    Alcotest.(check bool) (label ^ ": Esc #1 cancels inline edit") true
      ((not (Config_store.is_editing_field m_esc1.config))
       && String.equal m_esc1.config.search_query "limit_09");
    let m_esc2, _ = step m_esc1 (mk_key Keymap.Input.Escape) in
    Alcotest.(check string) (label ^ ": Esc #2 clears config search_query") ""
      m_esc2.config.search_query;
    Alcotest.(check bool) (label ^ ": Esc #2 stays in Keeper_config") true
      (Pane_focus.is_keeper_config_active m_esc2);
    (* Dry-run diff preview J/K scrolls dry_run_scroll_offset in Keeper_config *)
    let kc_dry_hunk : Wire_config.diff_hunk =
      {
        header = "@@ -1,1 +1,20 @@";
        old_start = 1;
        old_count = 1;
        new_start = 1;
        new_count = 20;
        lines =
          List.init 20 (fun i ->
              Printf.sprintf "+kc_diff_row_%02d = %d" i i);
      }
    in
    let preview : Wire_config.patch_response =
      {
        applied = false;
        dry_run = true;
        target = "keepers/alpha.toml";
        changed = true;
        before_sha256 = "sha-old";
        new_sha256 = "sha-new";
        snapshot_id = None;
        snapshot_path = None;
        reload_scope = Wire_config.Hot_reload;
        diff_hunks = [ kc_dry_hunk ];
        validation_warnings = [];
      }
    in
    let scroll_preview response =
      let config =
        Config_store.apply_patch_response ~dry_run:true ~ops:[] response m_home.config
      in
      fst (step { m_home with config } (char_key ~shift:true "J"))
    in
    let m_kc_j = scroll_preview preview in
    Alcotest.(check bool) (label ^ ": Keeper_config Shift+J scrolls dry-run diff")
      true (m_kc_j.config.dry_run_scroll_offset > 0);
    let m_kc_k, _ = step m_kc_j (char_key ~shift:true "K") in
    Alcotest.(check int) (label ^ ": Keeper_config Shift+K decrements dry-run diff")
      0 m_kc_k.config.dry_run_scroll_offset;
    let cannot_scroll reason response =
      Alcotest.(check int) (label ^ reason) 0 (scroll_preview response).config.dry_run_scroll_offset
    in
    cannot_scroll " leaves a different Keeper's file alone"
      { preview with target = "keepers/beta.toml" };
    cannot_scroll " ignores the request key as a file label"
      { preview with target = "keeper:alpha" };
    cannot_scroll " does not scroll a save receipt"
      { preview with applied = true; dry_run = false };
    (* '[' / ']' switches keeper dive tabs *)
    let m_tab_next, _ = step m_home (char_key "]") in
    Alcotest.(check bool) (label ^ ": ']' leaves Keeper_config to next tab") false
      (Pane_focus.is_keeper_config_active m_tab_next);
    (* 'e' opens Settings overlay targeting Target_keeper alpha *)
    let m_set, _ = step m_home (char_key "e") in
    Alcotest.(check bool) (label ^ ": 'e' opens Settings overlay on Target_keeper")
      true
      ((match m_set.nav.overlay with
        | Some (Nav.Settings _) -> true
        | Some
            ( Nav.Palette
            | Nav.Account
            | Nav.Incidents
            | Nav.Queue_context _
            | Nav.Inline_action _
            | Nav.Ask_answer
            | Nav.Help
            | Nav.System_gate _ )
        | None ->
            false)
       && m_set.config.target = Wire_config.Target_keeper "alpha");
    (* Dangling edit & target guard: e -> n (Target_keeper_create + editing):
       Ctrl+K while editing is guarded so active text entry is not abandoned;
       Esc cancels editing, then Ctrl+K -> Esc restores Target_keeper alpha! *)
    let m_leak_n, _ = step m_set (char_key "n") in
    Alcotest.(check bool) (label ^ ": e -> n enters Target_keeper_create editing")
      true
      (m_leak_n.config.target = Wire_config.Target_keeper_create
       && Config_store.is_editing_field m_leak_n.config);
    let m_leak_guarded, _ = step m_leak_n (char_key ~ctrl:true "k") in
    Alcotest.(check bool)
      (label ^ ": Ctrl+K while editing Settings does not abandon active edit")
      true (Config_store.is_editing_field m_leak_guarded.config);
    let m_leak_cancel, _ = step m_leak_guarded (mk_key Keymap.Input.Escape) in
    Alcotest.(check bool) (label ^ ": Esc cancels active editing_field_key")
      false (Config_store.is_editing_field m_leak_cancel.config);
    (* Remove any cached schema so an unnecessary refetch cannot be hidden
       by a cache hit when Settings already targets the selected Keeper. *)
    let close_settings (m : Model.t) =
      let m = { m with config = { m.config with schema = Observed.absent } } in
      let closed, cmds = step m (mk_key Keymap.Input.Escape) in
      let target = Wire_config.Target_keeper "alpha" in
      Alcotest.(check bool) (label ^ " returns to the selected Keeper") true
        (Option.is_none closed.nav.overlay && Option.is_none closed.nav.return_overlay
         && Config_store.equal_config_target closed.config.target target);
      cmds
      |> List.filter_map (function
        | Cmd.Http_get { epoch; req = Cmd.Get_config_schema requested } ->
            Some (Epoch.equal epoch closed.epoch && Config_store.equal_config_target requested target)
        | _ -> None)
    in
    Alcotest.(check (list bool)) (label ^ " keeps the current schema request unchanged")
      [] (close_settings m_set);
    Alcotest.(check (list bool)) (label ^ " requests the restored Keeper schema in this epoch")
      [true] (close_settings m_leak_cancel);
    let m_leak_pal, _ = step m_leak_cancel (char_key ~ctrl:true "k") in
    Alcotest.(check bool) (label ^ ": Ctrl+K after Esc opens Palette cleanly")
      true (Option.equal Nav.equal_overlay m_leak_pal.nav.overlay (Some Nav.Palette));
    let m_leak_esc, _ = step m_leak_pal (mk_key Keymap.Input.Escape) in
    Alcotest.(check bool)
      (label ^ ": e -> n -> Esc -> Ctrl+K -> Esc restores Target_keeper alpha & editing=false")
      true
      (m_leak_esc.config.target = Wire_config.Target_keeper "alpha"
       && not (Config_store.is_editing_field m_leak_esc.config))
  in
  let m_dive =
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
      config = rich_cfg;
    }
  in
  verify_keeper_config_context ~label:"Keepers_zoom" m_dive;
  (* The first key enters the choices from outside the list when the
     Keeper has no group or its group file has disappeared. *)
  let choose_group value key expected =
    let group : Wire_config.schema_field =
      { table = "keeper"; key = "group"; full_key = "keeper.group"; label = "Group";
        env = None; description = None; writable = true; secret = false;
        kind = Wire_config.Field_enum [ "editors"; "readers"; "writers" ];
        value; default_value = Some Wire_config.Val_null;
        provenance = Wire_config.Prov_keeper; value_state = Wire_config.Written_unshipped;
        shipped_value = None; reload_scope = Wire_config.Next_turn }
    in
    let identity : Wire_config.schema_section =
      { id = "identity"; category = Wire_config.Cat_keepers_companies;
        title = "Identity"; fields = [ group ] }
    in
    let config =
      Config_store.apply_schema ~observed_at:t0
        { rich_schema with sections = [ identity ] } rich_cfg
    in
    let selected, _ = step { m_dive with config } (mk_key key) in
    let _, cmds = step selected (char_key ~ctrl:true "s") in
    check_patch "save the chosen group" ~dry_run:false
      (Wire_config.Set_scalar { table = "keeper"; key = "group"; value = expected }) cmds
  in
  choose_group Wire_config.Val_null Keymap.Input.Right "editors";
  choose_group (Wire_config.Val_string "former") Keymap.Input.Enter "editors";
  choose_group Wire_config.Val_null Keymap.Input.Left "writers";
  let m_split =
    (* Move fleet selection from index 0 (ops/gamma) to index 1 (platform/alpha) *)
    let m_kp0 = { base with nav = { base.nav with workspace = Nav.Keepers } } in
    let m_kp_alpha, _ = step m_kp0 (mk_key Keymap.Input.Down) in
    {
      m_kp_alpha with
      nav = { m_kp_alpha.nav with workspace = Nav.Keepers; pane_index = 1 };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_config m_kp_alpha.fleet;
      config = rich_cfg;
    }
  in
  verify_keeper_config_context ~label:"Split_pane1" m_split;
  (* Zoomed Keepers (z) Keeper_config: '['/']' keeps zoom active and cycles keeper tabs (not fleet_mode) *)
  let m_zoom, _ = step m_split (char_key "z") in
  Alcotest.(check bool) "Zoomed Keepers Keeper_config is active & zoomed" true
    (m_zoom.nav.zoomed && Pane_focus.is_keeper_config_active m_zoom);
  let m_zoom_next, _ = step m_zoom (char_key "]") in
  Alcotest.(check bool)
    "Zoomed Keeper_config ']' keeps zoom active & cycles keeper_dive_tab (not fleet_mode)"
    true
    (m_zoom_next.nav.zoomed
     && (not (Nav.equal_keeper_tab m_zoom_next.fleet.keeper_dive_tab Nav.Keeper_config))
     && m_zoom_next.fleet.fleet_mode = m_zoom.fleet.fleet_mode);
  let m_zoom_back, _ = step m_zoom_next (char_key "[") in
  Alcotest.(check bool) "Zoomed Keepers '[' returns to Keeper_config while zoomed"
    true (m_zoom_back.nav.zoomed && Pane_focus.is_keeper_config_active m_zoom_back);
  (* Settings Pane_inspector ←/→ on BOTH wide (140 cols) and narrow (68 cols),
     INCLUDING when tui.theme & tui.language exist in server runtime.toml schema! *)
  let runtime_schema_with_tui : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-rt-tui";
      sections =
        [
          {
            id = "tui";
            category = Wire_config.Cat_general_ui;
            title = "General & UI";
            fields =
              [
                {
                  table = "tui";
                  key = "theme";
                  full_key = "tui.theme";
                  label = "Theme";
                  env = None;
                  description = Some "TUI theme preset";
                  kind =
                    Wire_config.Field_enum
                      [ "midnight"; "arcade_hi"; "paper_light"; "mono" ];
                  value = Wire_config.Val_string "midnight";
                  default_value = Some (Wire_config.Val_string "midnight");
                  provenance = Wire_config.Prov_global;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Hot_reload;
                  secret = false;
                  writable = true;
                };
                {
                  table = "tui";
                  key = "language";
                  full_key = "tui.language";
                  label = "Language";
                  env = None;
                  description = Some "UI Language";
                  kind = Wire_config.Field_enum [ "ko"; "en" ];
                  value = Wire_config.Val_string "en";
                  default_value = Some (Wire_config.Val_string "en");
                  provenance = Wire_config.Prov_global;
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
  let m_set_wide0, _ = step base (char_key ~ctrl:true ",") in
  let m_set_wide =
    {
      m_set_wide0 with
      config =
        Config_store.apply_schema ~observed_at:t0 runtime_schema_with_tui
          m_set_wide0.config;
    }
  in
  Alcotest.(check bool) "Settings wide opens on Pane_inspector" true
    (m_set_wide.config.settings_pane = Config_store.Pane_inspector);
  let m_set_tree, _ = step m_set_wide (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "Settings wide Tab toggles Pane_inspector -> Pane_tree"
    true (m_set_tree.config.settings_pane = Config_store.Pane_tree);
  let m_set_insp, _ = step m_set_tree (mk_key Keymap.Input.Tab) in
  Alcotest.(check bool) "Settings wide 2nd Tab -> Pane_inspector" true
    (m_set_insp.config.settings_pane = Config_store.Pane_inspector);
  let theme_before = m_set_insp.theme_preset in
  let m_set_r, cmds_pref = step m_set_insp (mk_key Keymap.Input.Right) in
  Alcotest.(check bool) "Settings wide Right steps schema-backed tui.theme live"
    true (m_set_r.theme_preset <> theme_before);
  Alcotest.(check int)
    "Settings wide Right keeps the immediate preference out of the Ctrl+S patch" 0
    (Config_store.dirty_count m_set_r.config);
  Alcotest.(check bool) "Settings wide Right emits Post_tui_preference" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_tui_preference _; _ } -> true
         | _ -> false)
       cmds_pref);
  let m_set_l, cmds_revert = step m_set_r (mk_key Keymap.Input.Left) in
  Alcotest.(check int)
    "Settings wide Left back to original keeps tui.theme clean (dirty=0)" 0
    (Config_store.dirty_count m_set_l.config);
  Alcotest.(check bool)
    "Settings wide Left back to original reverts live theme_preset" true
    (m_set_l.theme_preset = theme_before);
  Alcotest.(check bool)
    "Settings wide Left queues the revert behind the first POST"
    false
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_tui_preference _; _ } -> true
         | _ -> false)
       cmds_revert);
  let first = List.find_map (function
    | Cmd.Http_post { req = Cmd.Post_tui_preference submission; _ } -> Some submission
    | _ -> None) cmds_pref |> Option.get in
  let result = Ok (Wire_config.Preference_unchanged
    { revision = Runtime_commit_wire.config_source_revision_of_text "saved"; warnings = [] }) in
  let _, sent = Update.step ~now:Clock.Mono.zero m_set_l (Msg.Http_reply
    { epoch = m_set_l.epoch; reply = Msg.Reply_tui_preference { submission = first; result } }) in
  Alcotest.(check bool) "Settings sends the exact revert once the first POST settles" true
    (has_cmd (function
       | Cmd.Http_post { req = Cmd.Post_tui_preference submission; _ } ->
           submission.change = Wire_config.Pref_theme (Some (Theme.preset_name theme_before))
           && submission.id <> first.id
       | _ -> false) sent);
  (* Narrow Settings (68 cols): 1-pane inspector ←/→ steps enum directly *)
  let base_narrow = populated_model ~cols:68 ~rows:28 ~lang:Say.Lang_en () in
  let m_sn, _ = step base_narrow (char_key ~ctrl:true ",") in
  let m_sn_r, cmds_sn = step m_sn (mk_key Keymap.Input.Right) in
  Alcotest.(check bool) "Settings narrow Right steps tui.theme live" true
    (m_sn_r.theme_preset <> m_sn.theme_preset
     && has_cmd
          (function
            | Cmd.Http_post { req = Cmd.Post_tui_preference _; _ } -> true
            | _ -> false)
          cmds_sn);
  (* Wide Settings Left on non-steppable string field STAYS in Pane_inspector (never teleports to Pane_tree) *)
  let m_set_str =
    {
      m_set_insp with
      config =
        rich_cfg
        |> Config_store.set_tab Nav.Settings_keepers_companies
        |> Config_store.set_pane Config_store.Pane_inspector
        |> fun c -> { c with selected_field_index = 3 };
    }
  in
  let m_set_stay, _ = step m_set_str (mk_key Keymap.Input.Left) in
  Alcotest.(check bool)
    "Settings wide Left on Field_string stays in Pane_inspector (no teleport)"
    true (m_set_stay.config.settings_pane = Config_store.Pane_inspector);
  (* Settings dry-run diff J/K scrolls dry_run_scroll_offset cleanly for diff_hunks & exact diff_r.h *)
  let set_dry_hunk : Wire_config.diff_hunk =
    {
      header = "@@ -1,1 +1,40 @@";
      old_start = 1;
      old_count = 1;
      new_start = 1;
      new_count = 40;
      lines =
        List.init 40 (fun i -> Printf.sprintf "+SET_DRY_LINE_%02d = true" i);
    }
  in
  let m_set_dry =
    {
      m_set_insp with
      config =
        {
          m_set_insp.config with
          dry_run_preview =
            Config_store.Dry_run_ready
              {
                applied = false;
                dry_run = true;
                target = "runtime";
                changed = true;
                before_sha256 = "sha-old";
                new_sha256 = "sha-new";
                snapshot_id = None;
                snapshot_path = None;
                reload_scope = Wire_config.Hot_reload;
                diff_hunks = [ set_dry_hunk ];
                validation_warnings = [];
              };
        };
    }
  in
  let m_set_j_end =
    List.init 45 (fun _ -> char_key ~shift:true "J") |> step_keys m_set_dry |> fst
  in
  Alcotest.(check bool) "Settings Shift+J scrolls diff_hunks > 0" true
    (m_set_j_end.config.dry_run_scroll_offset > 0);
  let m_set_k1, _ = step m_set_j_end (char_key ~shift:true "K") in
  Alcotest.(check int)
    "Settings Shift+K from bottom immediately decrements by 1 (zero sticky K)"
    (m_set_j_end.config.dry_run_scroll_offset - 1)
    m_set_k1.config.dry_run_scroll_offset

(* ---------- Pillar 3: Centered-Rectangle Keeper Chat UX & Korean IME Guard ---------- *)

let test_pillar3_keeper_chat_korean_ime () =
  let base = populated_model ~cols:140 ~rows:40 ~lang:Say.Lang_ko () in
  (* 3. Korean typing while unfocused in Keepers > Chat Focus Mode auto-focuses composer & inserts char (NEVER opens modals!) *)
  let m_unfocused =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      drafts = Drafts.set_focus false base.drafts;
    }
  in
  let m_ko1, cmds_ko1 = step m_unfocused (char_key "ㅇ") in
  Alcotest.(check bool)
    "Korean jamo 'ㅇ' unfocused in Keeper_chat auto-focuses composer" true
    (Drafts.is_focused m_ko1.drafts);
  Alcotest.(check string)
    "Korean jamo 'ㅇ' inserted directly into composer draft" "ㅇ"
    (Drafts.current_draft m_ko1.drafts).text;
  Alcotest.(check bool)
    "Korean jamo 'ㅇ' NEVER opens any modal/overlay" true
    (Option.is_none m_ko1.nav.overlay && Option.is_none m_ko1.inline_modal);
  Alcotest.(check bool)
    "Korean jamo 'ㅇ' NEVER triggers fast deny/approve HTTP post" false
    (has_cmd (function Cmd.Http_post _ -> true | _ -> false) cmds_ko1);
  let m_ko2, _ = step m_unfocused (char_key "안") in
  Alcotest.(check string)
    "Korean syllable '안' unfocused in Keeper_chat auto-focuses & inserts '안'"
    "안" (Drafts.current_draft m_ko2.drafts).text;
  Alcotest.(check bool)
    "Korean syllable '안' NEVER opens any modal/overlay" true
    (Option.is_none m_ko2.nav.overlay && Option.is_none m_ko2.inline_modal);
  (* 4. Micro breakpoint (<80x24) blocks unfocused Korean auto-focus in Keeper_chat *)
  let m_micro_ko =
    let m0 = populated_model ~cols:70 ~rows:22 ~lang:Say.Lang_ko () in
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      drafts = Drafts.set_focus false m0.drafts;
    }
  in
  let m_micro_after, _ = step m_micro_ko (char_key "안") in
  Alcotest.(check bool) "Micro breakpoint blocks unfocused Korean auto-focus"
    false (Drafts.is_focused m_micro_after.drafts);
  Alcotest.(check string) "Micro breakpoint leaves draft empty on Korean key" ""
    (Drafts.current_draft m_micro_after.drafts).text;
  (* 5. Dive 'c' quick-chat marks chat_histories loading (no empty flash) *)
  let m_dive_c0 =
    let fresh_fleet =
      Fleet_state.empty
      |> Fleet_roster.apply_keepers ~observed_at:t0
           [
             mk_keeper ~name:"fresh" ~company:"platform"
               ~health:Wire_keepers_roster.Keeper_healthy;
           ]
    in
    {
      base with
      fleet =
        fresh_fleet
        |> Fleet_roster.select_keeper "fresh"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let m_dive_c1, _ = step m_dive_c0 (char_key "c") in
  Alcotest.(check bool)
    "Dive 'c' quick-chat switches to Keeper_chat and marks chat_histories Loading"
    true
    (match
       Fleet_state.String_map.find_opt "fresh" m_dive_c1.fleet.chat_histories
     with
     | Some (Observed.Loading _) -> true
     | _ -> false)

let suites =
  [ ( "keeper_config_and_ime"
    , [ Alcotest.test_case
            "Pillar 1: Keeper_config editing (Dive+Split) & Settings Pane_inspector ←/→"
            `Quick test_pillar1_keeper_config_and_settings_lr
      ; Alcotest.test_case
            "Pillar 3: Keeper chat Korean IME guard"
            `Quick test_pillar3_keeper_chat_korean_ime
      ] )
  ]
