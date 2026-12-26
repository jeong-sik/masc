open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let has_quit cmds =
  List.exists
    (function
      | Cmd.Quit _ -> true
      | Cmd.Batch _
      | Cmd.Http_get _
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
      | Cmd.Restart_tui ->
          false)
    (Cmd.flatten cmds)

(* 6. Keymap actions & all 27 Slash commands *)
let test_keymap_and_slash_commands () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  (* 1..6 switch workspaces *)
  let m_work, _ = Update.step ~now:t0 m0 (Msg.Key_event (char_key "2")) in
  Alcotest.(check bool) "'2' switches to Work" true
    (Nav.equal_workspace m_work.nav.workspace Nav.Work);
  (* ] and [ cycle sub-tabs *)
  let m_tab2, _ = Update.step ~now:t0 m_work (Msg.Key_event (char_key "]")) in
  Alcotest.(check bool) "']' advances Work tab" true
    (Nav.equal_work_tab m_tab2.work.active_tab Nav.Work_tasks);
  let m_tab1, _ = Update.step ~now:t0 m_tab2 (Msg.Key_event (char_key "[")) in
  Alcotest.(check bool) "'[' goes back to Pipeline" true
    (Nav.equal_work_tab m_tab1.work.active_tab Nav.Work_pipeline);
  (* Switching into Infra > Code then Infra > Activity & Logs emits Sync_streams *)
  let m_infra, _ = Update.step ~now:t0 m_tab1 (Msg.Key_event (char_key "6")) in
  let m_infra2, _ = Update.step ~now:t0 m_infra (Msg.Key_event (char_key "]")) in
  let m_infra3, _ = Update.step ~now:t0 m_infra2 (Msg.Key_event (char_key "]")) in
  Alcotest.(check bool) "Infra 3rd tab is Infra_code" true
    (Nav.equal_infra_tab m_infra3.infra.active_tab Nav.Infra_code);
  let m_logs, cmds_logs =
    Update.step ~now:t0 m_infra3 (Msg.Key_event (char_key "]"))
  in
  Alcotest.(check bool) "Infra > Logs emits Sync_streams" true
    (has_sync_streams cmds_logs);
  (* Ctrl+K opens Palette, Esc closes it *)
  let m_pal, _ =
    Update.step ~now:t0 m_logs (Msg.Key_event (char_key ~ctrl:true "k"))
  in
  Alcotest.(check bool) "Ctrl+K opens Palette" true
    (Option.equal Nav.equal_overlay m_pal.nav.overlay (Some Nav.Palette));
  let m_closed, cmds_esc =
    Update.step ~now:t0 m_pal (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc closes Palette" true
    (Option.is_none m_closed.nav.overlay);
  Alcotest.(check bool) "Esc never quits" false (has_quit cmds_esc);
  (* ',' opens Settings *)
  let m_set, _ = Update.step ~now:t0 m_closed (Msg.Key_event (char_key ",")) in
  Alcotest.(check bool) "',' opens Settings" true
    (Option.equal Nav.equal_overlay m_set.nav.overlay
       (Some (Nav.Settings Nav.Settings_general_ui)));
  let m_set_closed, _ =
    Update.step ~now:t0 m_set (Msg.Key_event (key Keymap.Input.Escape))
  in
  (* 'I' opens Incidents *)
  let m_inc, _ =
    Update.step ~now:t0 m_set_closed (Msg.Key_event (char_key ~shift:true "I"))
  in
  Alcotest.(check bool) "'I' opens Incidents" true
    (Option.equal Nav.equal_overlay m_inc.nav.overlay (Some Nav.Incidents));
  let m_inc_closed, _ =
    Update.step ~now:t0 m_inc (Msg.Key_event (key Keymap.Input.Escape))
  in
  (* Enter dives into Keeper and Esc pops back *)
  let m_k, _ =
    Update.step ~now:t0 m_inc_closed
      (Msg.Http_reply
         {
           epoch = m_inc_closed.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  let m_k4, _ = Update.step ~now:t0 m_k (Msg.Key_event (char_key "4")) in
  let m_dive, _ =
    Update.step ~now:t0 m_k4 (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter on Keepers enters Focus Mode (zoomed=true, inspector=None)" true
    (m_dive.nav.zoomed && Option.is_none (Model.active_inspector m_dive));
  let m_popped, _ =
    Update.step ~now:t0 m_dive (Msg.Key_event (key Keymap.Input.Escape))
  in
  Alcotest.(check bool) "Esc exits Keepers Focus Mode" true
    ((not m_popped.nav.zoomed) && Option.is_none (Model.active_inspector m_popped));
  (* Slash commands: exercise all 27 *)
  let slash_cases =
    [
      "/pulse";
      "/work";
      "/knowledge";
      "/keepers";
      "/runtime";
      "/infra";
      "/keeper alpha";
      "/model";
      "/config timeout";
      "/incidents";
      "/jump";
      "/voice";
      "/btw quick check";
      "/wake alpha";
      "/up alpha";
      "/boot alpha";
      "/resume alpha";
      "/pause alpha";
      "/down alpha";
      "/queue";
      "/context";
      "/tools full";
      "/clear";
      "/theme mono";
      "/lang en";
      "/help";
      "/restart";
      "/quit";
    ]
  in
  List.iter
    (fun raw ->
      match Slash.parse raw with
      | Error _ -> Alcotest.fail ("failed to parse slash command: " ^ raw)
      | Ok parsed ->
          let m_after, cmds = Update.execute_slash ~now:t1 m_popped parsed in
          if String.equal raw "/quit" then
            Alcotest.(check bool) "/quit emits Quit" true (has_quit cmds);
          if String.equal raw "/lang en" then
            Alcotest.(check bool) "/lang en sets Lang_en" true
              (Say.equal_lang m_after.lang Say.Lang_en);
          if String.equal raw "/theme mono" then
            Alcotest.(check bool) "/theme mono sets Mono" true
              (Theme.equal_preset m_after.theme_preset Theme.Mono);
          if String.equal raw "/tools full" then
            Alcotest.(check bool) "/tools full sets Tools_full" true
              (Slash.equal_tools_mode m_after.fleet.chat_tools_mode
                 Slash.Tools_full))
    slash_cases

(* /theme without an argument moves to the next preset in Theme.all_presets and
   wraps from the last one to the first. [Update_action_reads.next_theme_preset] is a
   hand-written match, so this keeps it in step with the list the pickers use. *)
let test_theme_slash_cycles_all_presets () =
  let presets = Theme.all_presets in
  let next_in_list =
    match presets with [] -> [] | first :: rest -> rest @ [ first ]
  in
  List.iter2
    (fun preset expected ->
      let m = Model.initial ~auth_session:Rbac.admin_session ~theme_preset:preset () in
      let m_after, _ = Update.execute_slash ~now:t1 m (Slash.Theme None) in
      Alcotest.(check string)
        ("/theme from " ^ Theme.preset_name preset)
        (Theme.preset_name expected)
        (Theme.preset_name m_after.theme_preset))
    presets next_in_list

let test_music_command () =
  let rejected raw ~names =
    match Slash.parse raw with
    | Error (Slash.Invalid_argument { command; _ }) ->
        Alcotest.(check string) (raw ^ " names " ^ names) names command
    | Ok _ | Error _ -> Alcotest.fail (raw ^ " must be rejected")
  in
  (match Slash.parse "/music" with
   | Ok (Slash.Music Slash.Music_workbench) -> ()
   | Ok _ | Error _ -> Alcotest.fail "/music opens the workbench");
  (match Slash.parse "/music midi /tmp/a b.mid" with
   | Ok (Slash.Music (Slash.Music_import_midi path)) ->
       Alcotest.(check string) "the path keeps its spaces" "/tmp/a b.mid" path
   | Ok _ | Error _ -> Alcotest.fail "/music midi PATH imports the file");
  (match Slash.parse "/music open /tmp/옛 곡.gp5" with
   | Ok (Slash.Music (Slash.Music_open_file path)) ->
       Alcotest.(check string) "Studio receives the whole path" "/tmp/옛 곡.gp5" path
   | Ok _ | Error _ -> Alcotest.fail "/music open PATH opens the file");
  rejected "/music open" ~names:"/music open";
  rejected "/music midi" ~names:"/music midi";
  rejected "/music play" ~names:"/music";
  Alcotest.(check bool) "the registry lists /music" true
    (List.exists
       (fun (spec : Slash.spec) ->
         String.equal spec.name "/music"
         && Slash.equal_command_id spec.id Slash.Cmd_music)
       Slash.all);
  (* English UI: the description of /model holds the letters of "music" in
     order, and "/musi" also matches /pulse there. Enter has to pick /music. *)
  let m = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
  let focused : Model.t = { m with drafts = Drafts.set_focus true m.drafts } in
  let typed text =
    String.fold_left
      (fun acc ch ->
        fst (Update.step ~now:t0 acc (Msg.Key_event (char_key (String.make 1 ch)))))
      focused text
  in
  let enter_requests (model : Model.t) =
    let _, cmds =
      Update.step ~now:t0 model (Msg.Key_event (key Keymap.Input.Enter))
    in
    Cmd.flatten cmds
  in
  let requests_workbench model =
    List.exists
      (function
        | Cmd.Open_terminal_program Cmd.Music_workbench -> true
        | _ -> false)
      (enter_requests model)
  in
  Alcotest.(check bool) "Enter on a typed /music requests the workbench" true
    (requests_workbench (typed "/music"));
  let typed_music = typed "/music" in
  let mid_word : Model.t =
    { typed_music with drafts = Drafts.edit (Move Left) typed_music.drafts }
  in
  Alcotest.(check bool)
    "Enter with the cursor inside /music still requests the workbench" true
    (requests_workbench mid_word);
  let with_midi : Model.t =
    {
      focused with
      drafts = Drafts.set_current_text "/music midi /tmp/a.mid" focused.drafts;
    }
  in
  let requests_import model =
    List.exists
      (function
        | Cmd.Open_terminal_program (Cmd.Music_import_midi "/tmp/a.mid") -> true
        | _ -> false)
      (enter_requests model)
  in
  Alcotest.(check bool) "Enter on /music midi PATH requests the import" true
    (requests_import with_midi);
  (* With the cursor on the command word the popup lists commands. Tab and
     Enter on it still keep the path after the word. *)
  let cursor_on_word text ~cursor : Model.t =
    {
      focused with
      drafts = Drafts.set_current_text_and_cursor ~text ~cursor focused.drafts;
    }
  in
  Alcotest.(check bool)
    "Enter with the cursor on the /music word keeps the MIDI path" true
    (requests_import (cursor_on_word "/music midi /tmp/a.mid" ~cursor:6));
  let tabbed, _ =
    Update.step ~now:t0
      (cursor_on_word "/mus midi /tmp/a.mid" ~cursor:4)
      (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check string) "Tab on the /mus word keeps the MIDI path"
    "/music midi /tmp/a.mid" (Drafts.current_draft tabbed.drafts).text;
  (* After "/m" the popup ranks /model first, but the draft spells /music. *)
  Alcotest.(check bool) "Enter after /m in a typed /music requests the workbench"
    true
    (requests_workbench (cursor_on_word "/music" ~cursor:2))

let test_studio_effects_reach_model_toast () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40
      ~lang:Say.Lang_en ()
  in
  let m_studio, _ =
    Nav_open.navigate_menu_target m0 (Nav.Menu_knowledge Nav.Knowledge_studio)
  in
  let step_key_ev (m : Model.t) ev =
    fst (Update.step ~now:t0 m (Msg.Key_event ev))
  in
  let step_colon_cmd (m : Model.t) cmd =
    let m = step_key_ev m (char_key ":") in
    let m =
      String.fold_left
        (fun acc ch -> step_key_ev acc (char_key (String.make 1 ch)))
        m cmd
    in
    step_key_ev m (key Keymap.Input.Enter)
  in
  let has_toast_level expected (m : Model.t) =
    match m.toast with
    | None -> false
    | Some (t : Model.toast) -> (
        match t.level, expected with
        | Model.Toast_info, Model.Toast_info
        | Model.Toast_success, Model.Toast_success
        | Model.Toast_warning, Model.Toast_warning
        | Model.Toast_error, Model.Toast_error ->
            true
        | Model.Toast_info,
          (Model.Toast_success | Model.Toast_warning | Model.Toast_error)
        | Model.Toast_success,
          (Model.Toast_info | Model.Toast_warning | Model.Toast_error)
        | Model.Toast_warning,
          (Model.Toast_info | Model.Toast_success | Model.Toast_error)
        | Model.Toast_error,
          (Model.Toast_info | Model.Toast_success | Model.Toast_warning) ->
            false)
  in
  let m_perform = step_key_ev { m_studio with toast = None } (char_key "i") in
  Alcotest.(check bool) "i enters Mode_perform" true
    (match m_perform.studio.mode with
     | Tui_studio.Mode_perform -> true
     | Tui_studio.Mode_normal | Tui_studio.Mode_command _ -> false);
  Alcotest.(check bool) "i sets an info toast" true
    (Option.is_some m_perform.toast
     && has_toast_level Model.Toast_info m_perform);
  let m_esc =
    step_key_ev { m_perform with toast = None } (key Keymap.Input.Escape)
  in
  Alcotest.(check bool) "Esc returns to Mode_normal" true
    (match m_esc.studio.mode with
     | Tui_studio.Mode_normal -> true
     | Tui_studio.Mode_perform | Tui_studio.Mode_command _ -> false);
  Alcotest.(check bool) "Esc MIDI all-notes-off emits no toast" true
    (Option.is_none m_esc.toast);
  let m_bpm = step_colon_cmd m_esc "bpm 999" in
  Alcotest.(check int) ":bpm 999 clamps BPM to 300" 300 m_bpm.studio.bpm;
  Alcotest.(check bool) ":bpm 999 sets an info toast" true
    (Option.is_some m_bpm.toast && has_toast_level Model.Toast_info m_bpm);
  let m_commit = step_colon_cmd { m_bpm with toast = None } "commit take1" in
  Alcotest.(check (list string)) ":commit take1 records take1" [ "take1" ]
    m_commit.studio.committed_takes;
  Alcotest.(check bool) ":commit take1 sets a success toast" true
    (Option.is_some m_commit.toast
     && has_toast_level Model.Toast_success m_commit);
  let m_empty = step_colon_cmd { m_commit with toast = None } "commit " in
  Alcotest.(check (list string)) "empty :commit leaves committed_takes unchanged"
    [ "take1" ] m_empty.studio.committed_takes;
  Alcotest.(check bool) "empty :commit sets an info toast" true
    (Option.is_some m_empty.toast && has_toast_level Model.Toast_info m_empty);
  let m_dup = step_colon_cmd { m_empty with toast = None } "commit take1" in
  Alcotest.(check (list string))
    "duplicate :commit leaves committed_takes unchanged" [ "take1" ]
    m_dup.studio.committed_takes;
  Alcotest.(check bool) "duplicate :commit sets an info toast" true
    (Option.is_some m_dup.toast && has_toast_level Model.Toast_info m_dup)

(* The slash popup ranks commands by the text before the cursor. Enter on it
   used to submit the bare highlighted command, so "/down alpha" with the
   cursor on "down" stopped the targeted keeper instead of alpha. *)
let test_slash_popup_keeps_draft_arguments () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
  let ws : Wire_common.workspace_identity =
    {
      base_path = "/tmp/popup";
      masc_root = "/tmp/popup/.masc";
      workspace_sha256 = Some "abc";
      instance_id = Some "inst-1";
    }
  in
  (* beta is the targeted keeper; the drafts name alpha. *)
  let m : Model.t =
    {
      m0 with
      server_identity = { m0.server_identity with workspace = Some ws };
      drafts = Drafts.set_active_keeper "beta" m0.drafts;
    }
  in
  let draft text ~cursor : Model.t =
    {
      m with
      drafts =
        m.drafts |> Drafts.set_focus true
        |> Drafts.set_current_text_and_cursor ~text ~cursor;
    }
  in
  let keeper_requests cmds =
    List.filter_map
      (function
        | Cmd.Http_post { req = Cmd.Post_keeper_lifecycle { keeper; op; _ }; _ } ->
            Some (keeper, `Lifecycle op)
        | Cmd.Http_post { req = Cmd.Post_keeper_directive { keeper; _ }; _ } ->
            Some (keeper, `Directive)
        | _ -> None)
      (Cmd.flatten cmds)
  in
  let text = "/tools\tfu" in
  let completed, _ =
    Update.step ~now:t0 (draft text ~cursor:(String.length text))
      (Msg.Key_event (key Keymap.Input.Tab))
  in
  Alcotest.(check string) "Tab completes a pasted tab-separated argument"
    "/tools full" (Drafts.current_draft completed.drafts).text;
  let at_word = draft "/down alpha" ~cursor:5 in
  (match Composer_popup.resolve at_word with
   | Composer_popup.Composer_popup_slash _ -> ()
   | Composer_popup.Composer_popup_none | Composer_popup.Composer_popup_mention _ ->
       Alcotest.fail "the cursor on the command word opens the command popup");
  let _, down_cmds =
    Update.step ~now:t0 at_word (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter stops alpha, the keeper the draft names" true
    (keeper_requests down_cmds
     = [ ("alpha", `Lifecycle Wire_keeper_lifecycle.Keeper_shutdown) ]);
  (* After "/c" the popup ranks /ctl first. The draft spells /config, so Enter
     opens Settings with the query instead of sending "/ctl pause" to beta. *)
  let config_m, config_cmds =
    Update.step ~now:t0
      (draft "/config pause" ~cursor:2)
      (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check int) "Enter after /c in /config pause sends no keeper request"
    0
    (List.length (keeper_requests config_cmds));
  Alcotest.(check bool) "Enter after /c in /config pause opens Settings" true
    (match config_m.nav.overlay with Some (Nav.Settings _) -> true | _ -> false);
  (* A highlight the user moved names another command for the arguments.
     Enter writes it in and leaves sending to the next Enter. *)
  let moved, _ =
    Update.step ~now:t0 at_word (Msg.Key_event (key Keymap.Input.Down))
  in
  let second_name =
    match Composer_popup.resolve moved with
    | Composer_popup.Composer_popup_slash { items; selected = Some selected; _ } -> (
        match List.nth_opt items selected with
        | Some { kind = Composer_popup.Popup_slash_cmd spec; _ } -> spec.name
        | Some _ | None -> Alcotest.fail "Down highlights a command")
    | Composer_popup.Composer_popup_slash { selected = None; _ }
    | Composer_popup.Composer_popup_none | Composer_popup.Composer_popup_mention _ ->
        Alcotest.fail "the command popup stays open after Down"
  in
  let completed, _ =
    Update.step ~now:t0 moved (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check string) "Enter on a moved highlight writes it before the arguments"
    (second_name ^ " alpha") (Drafts.current_draft completed.drafts).text

let test_slash_popup_navigation_stays_with_its_query () =
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en ()
  in
  let workspace : Wire_common.workspace_identity =
    { base_path = "/tmp/popup"; masc_root = "/tmp/popup/.masc";
      workspace_sha256 = Some "abc"; instance_id = Some "inst-1" }
  in
  let fleet =
    Fleet_roster.apply_keepers ~observed_at:t0
      [ sample_keeper "alpha"; sample_keeper "alpha-dev"; sample_keeper "beta" ]
      base.fleet
    |> Fleet_roster.select_keeper "beta"
  in
  let draft text cursor : Model.t =
    { base with
      server_identity = { base.server_identity with workspace = Some workspace };
      fleet;
      drafts =
        base.drafts |> Drafts.set_active_keeper "beta" |> Drafts.set_focus true
        |> Drafts.set_current_text_and_cursor ~text ~cursor }
  in
  let press model input =
    Update.step ~now:t0 model (Msg.Key_event (key input))
  in
  let next model input = fst (press model input) in
  let lifecycle cmds =
    List.filter_map
      (function
        | Cmd.Http_post { req = Cmd.Post_keeper_lifecycle { keeper; op; _ }; _ } ->
            Some (keeper, op)
        | _ -> None)
      (Cmd.flatten cmds)
  in
  List.iter
    (fun (text, cursor, expected) ->
      let _, cmds = press (draft text cursor) Keymap.Input.Enter in
      Alcotest.(check bool) "an untouched highlight keeps the typed Keeper"
        true (lifecycle cmds = [ (expected, Wire_keeper_lifecycle.Keeper_shutdown) ]))
    [ ("/down\talpha-dev", 8, "alpha-dev");
      ("/down  alpha-new", 9, "alpha-new") ];
  let bare_keeper, _ = press (draft "/keeper\t" 8) Keymap.Input.Enter in
  Alcotest.(check bool) "Enter opens the Keeper palette for a bare command"
    true (Option.equal Nav.equal_overlay bare_keeper.nav.overlay (Some Nav.Palette));
  let wake_choice = next (draft "/wake " 6) Keymap.Input.Down in
  let _, picked_cmds = press wake_choice Keymap.Input.Enter in
  Alcotest.(check bool) "Enter accepts an intentional Keeper choice in the same menu" true
    (match lifecycle picked_cmds with
     | [ (keeper, Wire_keeper_lifecycle.Keeper_wakeup) ] -> not (String.equal keeper "beta")
     | _ -> false);
  let _, wake_cmds =
    press (next wake_choice Keymap.Input.Left) Keymap.Input.Enter
  in
  Alcotest.(check bool) "Left to the command then Enter only wakes the current Keeper" true
    (lifecycle wake_cmds = [ ("beta", Wire_keeper_lifecycle.Keeper_wakeup) ]);
  let down =
    draft "/down alpha" 11
    |> fun model -> next model Keymap.Input.Down
    |> fun model -> next model Keymap.Input.Left
  in
  let _, down_cmds = press down Keymap.Input.Enter in
  Alcotest.(check bool) "Changing the argument query restores the exact typed Keeper" true
    (lifecycle down_cmds = [ ("alpha", Wire_keeper_lifecycle.Keeper_shutdown) ]);
  let chosen = next (draft "/down alpha" 11) Keymap.Input.Down in
  let refresh_roster (model : Model.t) keepers =
    fst
      (Update.step ~now:t0 model
         (Msg.Http_reply
            { epoch = model.epoch;
              reply = roster_reply (Ok (roster_of keepers)) }))
  in
  let shifted = refresh_roster chosen [ sample_keeper "alpha-dev"; sample_keeper "beta" ] in
  let _, shifted_cmds = press shifted Keymap.Input.Enter in
  Alcotest.(check bool) "Roster refresh preserves the same choice at a different index" true
    (lifecycle shifted_cmds = [ ("alpha-dev", Wire_keeper_lifecycle.Keeper_shutdown) ]);
  let missing = refresh_roster chosen [ sample_keeper "alpha"; sample_keeper "beta" ] in
  let tabbed, tab_cmds = press missing Keymap.Input.Tab in
  Alcotest.(check string) "Tab preserves the draft when its choice disappears" "/down alpha"
    (Drafts.current_draft tabbed.drafts).text;
  Alcotest.(check int) "Tab emits no lifecycle request for a vanished choice" 0
    (List.length (lifecycle tab_cmds));
  let submitted, missing_cmds = press tabbed Keymap.Input.Enter in
  Alcotest.(check int) "Enter emits no lifecycle request for a vanished choice" 0
    (List.length (lifecycle missing_cmds));
  let _, reselected_cmds =
    press (next submitted Keymap.Input.Down) Keymap.Input.Enter
  in
  Alcotest.(check bool) "Fresh selection lets Enter submit the visible candidate" true
    (lifecycle reselected_cmds = [ ("alpha", Wire_keeper_lifecycle.Keeper_shutdown) ]);
  List.iter
    (fun (input, cursor) ->
      let edited = next (draft "/music" 3) input in
      Alcotest.(check int) "Home or End inside the word moves the caret" cursor
        (Drafts.current_draft edited.drafts).cursor;
      let _, cmds = press edited Keymap.Input.Enter in
      Alcotest.(check bool) "Enter still opens the written /music command" true
        (List.exists
           (function Cmd.Open_terminal_program Cmd.Music_workbench -> true | _ -> false)
           (Cmd.flatten cmds));
      Alcotest.(check int) "The command emits no Keeper lifecycle action" 0
        (List.length (lifecycle cmds)))
    [ (Keymap.Input.Home, 0); (Keymap.Input.End, 6) ]

let test_alphatex_fences () =
  let check label expected text =
    Alcotest.(check (list string)) label expected (Masc_tui_ui.Markdown_source.alphatex_code_blocks text)
  in
  check "text without a fence" [] "no fence here";
  check "a closed block between prose" [ "\\title \"a\"" ]
    "intro\n```alphatex\n\\title \"a\"\n```\noutro";
  check "a block keeps its lines" [ "\\title \"T\"\n.\n\\tempo 120" ]
    "```alphatex\n\\title \"T\"\n.\n\\tempo 120\n```";
  check "tilde fence, atex tag and any case" [ "x"; "y" ]
    "~~~ATeX\nx\n~~~\n```AlphaTex title=demo\ny\n```";
  check "an indented fence" [ "x" ] "  ```alphatex\nx\n  ```";
  check "reading order" [ "one"; "two" ]
    "```alphatex\none\n```\n```alphatex\ntwo\n```";
  check "a block that never closes" [] "```alphatex\ncut off";
  check "an unclosed block after a closed one" [ "kept" ]
    "```alphatex\nkept\n```\n```alphatex\ncut off";
  check "another language" [] "```ocaml\nlet x = 1\n```";
  check "a tag that only starts with alphatex" [] "```alphatexx\nx\n```";
  check "an alphaTex fence inside a tilde fence" []
    "~~~markdown\n```alphatex\nx\n```\n~~~";
  check "a four-backtick alphaTex fence" [ "x" ]
    "````alphatex\nx\n````";
  check "a three-backtick alphaTex example inside a four-backtick markdown fence" []
    "````markdown\n```alphatex\nx\n```\n````";
  check "tab-delimited info string" [ "x" ]
    "```alphatex\trhythm\nx\n```";
  check "four-space indented code block is not a fence" []
    "    ```alphatex\n    x\n    ```";
  check "blockquoted alphaTex fence" [ "x" ]
    "> ```alphatex\n> x\n> ```"

let test_hidden_score_command () =
  let rejected raw =
    match Slash.parse raw with
    | Error (Slash.Invalid_argument { command; _ }) ->
        Alcotest.(check string) (raw ^ " names /score") "/score" command
    | Ok _ | Error _ -> Alcotest.fail (raw ^ " must be rejected")
  in
  (match Slash.parse "/score" with
   | Ok (Slash.Score 1) -> ()
   | Ok _ | Error _ -> Alcotest.fail "/score opens the newest block");
  (match Slash.parse "/score 3" with
   | Ok (Slash.Score 3) -> ()
   | Ok _ | Error _ -> Alcotest.fail "/score N opens the N-th newest block");
  List.iter rejected
    [ "/score 0"; "/score -1"; "/score 0x10"; "/score 1_0"; "/score 1 2"; "/score newest" ];
  Alcotest.(check bool) "the registry does not list /score" false
    (List.exists
       (fun (spec : Slash.spec) -> String.equal spec.name "/score")
       Slash.all);
  Alcotest.(check int) "a typed /score matches no listed command" 0
    (List.length (Slash.filter ~query:"/score" ~lang:Say.Lang_en));
  let message id content : Wire_chat_history.chat_message =
    {
      id;
      role = Wire_chat_history.Role_assistant;
      content;
      ts_unix = 100.0;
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
    }
  in
  let page : Wire_chat_history.chat_history_page =
    {
      messages =
        [
          message "m1" "first\n```alphatex\none\n```";
          message "m2" "no score here";
          message "m3" "```alphatex\ntwo\n```\nand\n```atex\nthree\n```";
        ];
      has_more = false;
      next_cursor = None;
    }
  in
  (* English UI: "score" matches six listed commands there, so only the
     Slash.filter guard keeps the popup from running one of them. *)
  let base = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
  let viewing : Model.t =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
          pane_index = 0;
        };
      fleet =
        Fleet_state.empty
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha" page;
    }
  in
  let run (m : Model.t) raw =
    match Slash.parse raw with
    | Ok parsed -> Update.execute_slash ~now:t0 m parsed
    | Error _ -> Alcotest.fail ("failed to parse " ^ raw)
  in
  let requested cmds =
    List.filter_map
      (function
        | Cmd.Open_terminal_program (Cmd.Score_view { sources; index }) ->
            Some (sources, index)
        | _ -> None)
      (Cmd.flatten cmds)
  in
  let newest_first = [ "three"; "two"; "one" ] in
  Alcotest.(check (list (pair (list string) int)))
    "/score opens the newest block" [ (newest_first, 1) ]
    (requested (snd (run viewing "/score")));
  Alcotest.(check (list (pair (list string) int)))
    "/score 3 opens the third newest" [ (newest_first, 3) ]
    (requested (snd (run viewing "/score 3")));
  let warned (m : Model.t) =
    match m.toast with
    | Some { level = Model.Toast_warning; _ } -> true
    | _ -> false
  in
  let past_end, past_end_cmds = run viewing "/score 4" in
  Alcotest.(check int) "/score past the last block requests nothing" 0
    (List.length (Cmd.flatten past_end_cmds));
  Alcotest.(check bool) "/score past the last block warns" true (warned past_end);
  let nowhere, nowhere_cmds = run base "/score" in
  Alcotest.(check int) "/score without an open conversation requests nothing" 0
    (List.length (Cmd.flatten nowhere_cmds));
  Alcotest.(check bool) "/score without an open conversation warns" true
    (warned nowhere);
  let focused : Model.t =
    { viewing with drafts = Drafts.set_focus true viewing.drafts }
  in
  let typed text =
    String.fold_left
      (fun acc ch ->
        fst (Update.step ~now:t0 acc (Msg.Key_event (char_key (String.make 1 ch)))))
      focused text
  in
  (match Composer_popup.resolve (typed "/score") with
   | Composer_popup.Composer_popup_none -> ()
   | Composer_popup.Composer_popup_slash _ | Composer_popup.Composer_popup_mention _ ->
       Alcotest.fail "a typed /score must not open a popup of listed commands");
  let _, enter_cmds =
    Update.step ~now:t0 (typed "/score") (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check (list (pair (list string) int)))
    "Enter on a typed /score opens the viewer" [ (newest_first, 1) ]
    (requested enter_cmds)

let suites =
  [ ( "slash_commands"
    , [ Alcotest.test_case "keymap actions & all 27 slash commands" `Quick
            test_keymap_and_slash_commands
      ; Alcotest.test_case "/theme without argument cycles all presets and wraps"
            `Quick test_theme_slash_cycles_all_presets
      ; Alcotest.test_case "listed /music parses and Enter requests the workbench or the import" `Quick
            test_music_command
      ; Alcotest.test_case "slash popup Enter submits the draft it spells; Tab keeps arguments" `Quick
            test_slash_popup_keeps_draft_arguments
      ; Alcotest.test_case "slash popup navigation stays with its query" `Quick
            test_slash_popup_navigation_stays_with_its_query
      ; Alcotest.test_case "closed alphaTex blocks of a message" `Quick
            test_alphatex_fences
      ; Alcotest.test_case "unlisted /score opens the newest alphaTex blocks" `Quick
            test_hidden_score_command
      ; Alcotest.test_case
            "Studio key effects reach model.toast and validate :commit" `Quick
            test_studio_effects_reach_model_toast
      ] )
  ]
