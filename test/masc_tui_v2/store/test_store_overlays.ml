open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_ux_batch2_modals_settings_overlays () =
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
  let has_cmd pred cmds = List.exists pred cmds in
  let m_base = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:34 () in
  let k_alpha = grouped_keeper ~group:"org-a" "alpha" in
  let k_beta = grouped_keeper ~group:"org-a" "beta" in
  let m_fleet =
    {
      m_base with
      fleet =
        Fleet_roster.apply_keepers ~observed_at:t0 [ k_alpha; k_beta ]
          m_base.fleet;
    }
  in

  (* UX-10: Ack_toast_only never closes an open inline modal; Ack_close_modal_and_refresh closes + refreshes; Reply_memory_act Error sets Toast_error *)
  let m_modal, _ = Nav_forms.open_inline_modal m_fleet Nav.Repo_add_form in
  let m_after_bg, _ =
    Update.step ~now:t0 m_modal
      (Msg.Http_reply
         {
           epoch = m_modal.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "Copied";
                 ack_scope = Msg.Ack_toast_only;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool) "UX-10 Ack_toast_only preserves open inline modal" true
    (Option.is_some m_after_bg.inline_modal
    && Option.is_some m_after_bg.nav.overlay);
  let m_submitting =
    {
      m_after_bg with
      inline_modal =
        Option.map
          (fun (md : Model.inline_modal_state) -> { md with submitting = true })
          m_after_bg.inline_modal;
    }
  in
  let m_after_submit, cmds_submit =
    Update.step ~now:t0 m_submitting
      (Msg.Http_reply
         {
           epoch = m_submitting.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "Repo added";
                 ack_scope = Msg.Ack_close_modal_and_refresh;
                 for_modal = Some Nav.Repo_add_form;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool) "UX-10 Ack_close_modal_and_refresh closes modal" true
    (Option.is_none m_after_submit.inline_modal
    && Option.is_none m_after_submit.nav.overlay);
  Alcotest.(check bool) "UX-10 Ack_close_modal_and_refresh refreshes current view"
    true (cmds_submit <> []);
  let keeper = "alpha" in
  let submission_id, awaiting = Model.next_modal_submission_id m_fleet in
  let pending_memory_acts = Knowledge_state.String_map.singleton keeper submission_id in
  let awaiting = { awaiting with knowledge = { awaiting.knowledge with pending_memory_acts } } in
  let m_mem_err, _ =
    Update.step ~now:t0 awaiting
      (Msg.Http_reply
         {
           epoch = m_fleet.epoch;
           reply =
             Msg.Reply_memory_act
               {
                 keeper;
                 submission_id;
                 result =
                   Error
                     (Msg.Http_error
                        { status = 500; body = "boom"; api_error = None });
               };
         })
  in
  Alcotest.(check bool) "UX-10 Reply_memory_act error shows Toast_error" true
    (match m_mem_err.toast with
    | Some { level = Model.Toast_error; _ } -> true
    | Some _ | None -> false);

  (* UX-11: Inline modal cursor movement, mid-string insert, Delete, Ctrl+U, Ctrl+W *)
  let m_m0, _ = Nav_forms.open_inline_modal m_fleet Nav.Repo_add_form in
  let m_m1, _ = step m_m0 (char_key "a") in
  let m_m2, _ = step m_m1 (char_key "c") in
  let m_m3, _ = step m_m2 (key Keymap.Input.Left) in
  let m_m4, _ = step m_m3 (char_key "b") in
  let cur_val m =
    match m.Model.inline_modal with
    | Some mdl -> Modal_form.modal_active_field_value mdl
    | None -> ""
  in
  Alcotest.(check string) "UX-11 inline modal Left + insert edits mid-string"
    "abc" (cur_val m_m4);
  let m_m5, _ = step m_m4 (key Keymap.Input.Home) in
  let m_m6, _ = step m_m5 (key Keymap.Input.Delete) in
  Alcotest.(check string) "UX-11 inline modal Home + Delete removes first char"
    "bc" (cur_val m_m6);
  let m_m7, _ = step m_m6 (key Keymap.Input.End) in
  let m_m8, _ = step m_m7 (char_key ~ctrl:true "u") in
  Alcotest.(check string) "UX-11 inline modal End + Ctrl+U clears field" ""
    (cur_val m_m8);

  (* UX-12: Settings 2-step Esc confirm on dirty_count > 0, per-target dirty preservation, Ack_editor_saved clears dirty *)
  let m_set0, _ = Nav_open.open_global_settings m_fleet in
  let dirty_cfg =
    Config_store.stage_patch ~full_key:"runtime.timeout"
      (Wire_config.Set_int { table = "runtime"; key = "timeout"; value = 99 })
      m_set0.config
  in
  let m_set_dirty = { m_set0 with config = dirty_cfg } in
  let m_esc1, _ = step m_set_dirty (key Keymap.Input.Escape) in
  Alcotest.(check bool) "UX-12 first Esc arms discard confirm & keeps Settings open"
    true
    (m_esc1.config.discard_confirm_armed
    && Option.is_some m_esc1.nav.overlay
    && Config_store.dirty_count m_esc1.config = 1);
  let m_esc2, _ = step m_esc1 (key Keymap.Input.Escape) in
  Alcotest.(check bool) "UX-12 second Esc discards dirty & closes Settings" true
    ((not m_esc2.config.discard_confirm_armed)
    && Option.is_none m_esc2.nav.overlay
    && Config_store.dirty_count m_esc2.config = 0);
  let cfg_sw =
    dirty_cfg
    |> Config_store.set_target (Wire_config.Target_keeper "alpha")
    |> Config_store.set_target Wire_config.Target_runtime
  in
  Alcotest.(check int) "UX-12 set_target preserves per-target dirty_fields" 1
    (Config_store.dirty_count cfg_sw);
  let m_ed_saved, _ =
    Update.step ~now:t0 m_set_dirty
      (Msg.Http_reply
         {
           epoch = m_set_dirty.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "Saved in $EDITOR";
                 ack_scope = Msg.Ack_editor_saved;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  Alcotest.(check int) "UX-12 Ack_editor_saved clears stale dirty_fields" 0
    (Config_store.dirty_count m_ed_saved.config);

  (* UX-13: Leading @mention switches keeper, @none opens Palette_keepers, multiline Up/Down, no __default__ ghost count *)
  let m_comp_none =
    {
      m_base with
      drafts =
        m_base.drafts |> Drafts.set_focus true |> Drafts.set_current_text "hello";
    }
  in
  let m_no_keeper, _ = step m_comp_none (key Keymap.Input.Enter) in
  Alcotest.(check bool) "UX-13 submit with no target keeper opens Palette_keepers"
    true
    (Option.equal Nav.equal_overlay m_no_keeper.nav.overlay (Some Nav.Palette)
    && Model.equal_palette_mode m_no_keeper.palette.mode Model.Palette_keepers);
  let m_mention =
    {
      m_fleet with
      drafts =
        m_fleet.drafts
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_focus true
        |> Drafts.set_current_text "@be";
    }
  in
  let m_mention_done =
    match Composer_popup.resolve m_mention with
    | Composer_popup.Composer_popup_mention { items = cand :: _; _ } ->
        Composer_popup.apply cand m_mention
    | _ -> m_mention
  in
  Alcotest.(check (option string))
    "UX-13 leading @mention switches active_keeper to beta" (Some "beta")
    m_mention_done.drafts.active_keeper;
  let d_ml =
    Drafts.empty
    |> Drafts.set_active_keeper "alpha"
    |> Drafts.set_current_text "line1\nline2"
    |> Drafts.edit (Move Line_up)
  in
  Alcotest.(check bool) "UX-13 multiline Up moves cursor to line 1" true
    ((Drafts.current_draft d_ml).cursor <= 5);
  let d_ghost =
    Drafts.empty
    |> Drafts.set_current_text "pre-keeper"
    |> Drafts.set_active_keeper "alpha"
  in
  Alcotest.(check int) "UX-13 other_keepers_draft_count excludes __default__" 0
    (Drafts.other_keepers_draft_count d_ghost);
  let m_mention_send =
    {
      m_fleet with
      drafts =
        m_fleet.drafts
        |> Drafts.set_active_keeper "beta"
        |> Drafts.set_current_text "beta draft 한글"
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_focus true
        |> Drafts.set_current_text "@beta hi";
    }
  in
  let m_mention_sent, _ = step m_mention_send (key Keymap.Input.Enter) in
  Alcotest.(check bool) "UX-13 @beta hi queues body hi for beta" true
    (List.exists
       (fun (tx : Drafts.pending_message) ->
         String.equal tx.keeper "beta" && String.equal tx.body "hi")
       m_mention_sent.drafts.pending_txs);
  Alcotest.(check string) "UX-13 @beta hi keeps beta's earlier unsent draft"
    "beta draft 한글"
    (Drafts.draft_for ~keeper:"beta" m_mention_sent.drafts).text;
  Alcotest.(check string) "UX-13 @beta hi clears alpha's composer text" ""
    (Drafts.draft_for ~keeper:"alpha" m_mention_sent.drafts).text;
  (* Mentioning the Keeper whose composer holds the text: the sent text must not
     come back into the composer. *)
  let m_self_mention =
    {
      m_fleet with
      drafts =
        m_fleet.drafts
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_focus true
        |> Drafts.set_current_text "@alpha hi";
    }
  in
  let m_self_sent, _ = step m_self_mention (key Keymap.Input.Enter) in
  Alcotest.(check bool) "UX-13 @alpha hi from alpha queues body hi for alpha" true
    (List.exists
       (fun (tx : Drafts.pending_message) ->
         String.equal tx.keeper "alpha" && String.equal tx.body "hi")
       m_self_sent.drafts.pending_txs);
  Alcotest.(check string) "UX-13 @alpha hi from alpha empties alpha's composer" ""
    (Drafts.draft_for ~keeper:"alpha" m_self_sent.drafts).text;
  (* Nested mention: beta's earlier draft goes back into beta's own slot, not
     into gamma's, and the message reaches gamma. *)
  let k_gamma = grouped_keeper ~group:"org-a" "gamma" in
  let m_fleet3 =
    {
      m_fleet with
      fleet =
        Fleet_roster.apply_keepers ~observed_at:t0 [ k_alpha; k_beta; k_gamma ]
          m_fleet.fleet;
    }
  in
  let m_nested_mention =
    {
      m_fleet3 with
      drafts =
        m_fleet3.drafts
        |> Drafts.set_active_keeper "beta"
        |> Drafts.set_current_text "beta draft"
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_focus true
        |> Drafts.set_current_text "@beta @gamma hi";
    }
  in
  let m_nested_sent, _ = step m_nested_mention (key Keymap.Input.Enter) in
  Alcotest.(check bool) "UX-13 @beta @gamma hi queues body hi for gamma" true
    (List.exists
       (fun (tx : Drafts.pending_message) ->
         String.equal tx.keeper "gamma" && String.equal tx.body "hi")
       m_nested_sent.drafts.pending_txs);
  Alcotest.(check string)
    "UX-13 @beta @gamma hi keeps beta's earlier draft in beta's slot"
    "beta draft"
    (Drafts.draft_for ~keeper:"beta" m_nested_sent.drafts).text;
  Alcotest.(check string) "UX-13 @beta @gamma hi leaves gamma's slot empty" ""
    (Drafts.draft_for ~keeper:"gamma" m_nested_sent.drafts).text;

  (* UX-14: Inline modal field help lookup populated *)
  Alcotest.(check bool) "UX-14 modal_field_help returns help for memory_act" true
    (Option.is_some (Modal_form.modal_field_help ~key:"memory_act"));

  (* UX-15: /btw scroll, copy y, and Enter-close when answered *)
  let long_reply =
    String.concat "\n" (List.init 40 (fun i -> Printf.sprintf "line %d" i))
  in
  let m_btw0, _ = Nav_forms.open_inline_modal m_fleet Nav.Btw_query in
  let m_btw_ans =
    {
      m_btw0 with
      drafts =
        {
          m_btw0.drafts with
          btw =
            Drafts.Btw_answered
              { keeper = "alpha"; prompt = "status?"; reply = long_reply };
        };
    }
  in
  let m_btw_sc, _ = step m_btw_ans (char_key "j") in
  Alcotest.(check bool) "UX-15 /btw j scrolls dialog_scroll_offset > 0" true
    (m_btw_sc.nav.dialog_scroll_offset > 0);
  let _, cmds_btw_copy = step m_btw_sc (char_key "y") in
  Alcotest.(check bool) "UX-15 /btw y emits Copy_clipboard with reply" true
    (has_cmd
       (function Cmd.Copy_clipboard s -> String.equal s long_reply | _ -> false)
       cmds_btw_copy);
  let m_btw_closed, _ = step m_btw_sc (key Keymap.Input.Enter) in
  Alcotest.(check bool) "UX-15 /btw Enter closes answered modal" true
    (Option.is_none m_btw_closed.nav.overlay
    && Option.is_none m_btw_closed.inline_modal);

  (* UX-16: Queue_context Drawer_schedules fetches Get_schedules; Drawer_context fetches Get_efficiency & scrolls *)
  let m_sched, cmds_sched =
    Nav_open.open_overlay m_fleet (Nav.Queue_context Nav.Drawer_schedules)
  in
  ignore m_sched;
  Alcotest.(check bool) "UX-16 Drawer_schedules emits Get_schedules" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_schedules _; _ } -> true | _ -> false)
       cmds_sched);
  let m_ctx_short, cmds_ctx =
    Nav_open.open_overlay
      { m_fleet with viewport = { cols = 100; rows = 14 } }
      (Nav.Queue_context Nav.Drawer_context)
  in
  Alcotest.(check bool) "UX-16 Drawer_context emits Get_efficiency" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_efficiency; _ } -> true | _ -> false)
       cmds_ctx);
  let m_ctx_sc, _ = step m_ctx_short (char_key "j") in
  Alcotest.(check bool) "UX-16 Drawer_context scrolls on j when short" true
    (m_ctx_sc.nav.queue_scroll_offset > 0);

  (* UX-17: ? inside Settings opens Help with return_overlay and Esc restores Settings *)
  let m_help_from_set, _ = step m_set0 (char_key "?") in
  Alcotest.(check bool) "UX-17 ? inside Settings opens Help & saves return_overlay"
    true
    (Option.equal Nav.equal_overlay m_help_from_set.nav.overlay (Some Nav.Help)
    && Option.is_some m_help_from_set.nav.return_overlay);
  let m_back_set, _ = step m_help_from_set (key Keymap.Input.Escape) in
  Alcotest.(check bool) "UX-17 Esc from Help restores Settings overlay" true
    (match m_back_set.nav.overlay with
    | Some (Nav.Settings _) -> Option.is_none m_back_set.nav.return_overlay
    | _ -> false);

  (* UX-18: UTF-8 Korean fuzzy_score has no byte-level false positives & overflow reported *)
  Alcotest.(check bool)
    "UX-18 UTF-8 fuzzy_score rejects unrelated Korean sharing UTF-8 lead bytes"
    true
    (Option.is_none (Palette_search.fuzzy_score ~query:"가나다" "마바사아자차카타파하"));
  Alcotest.(check bool) "UX-18 UTF-8 fuzzy_score matches Korean subsequence" true
    (Option.is_some (Palette_search.fuzzy_score ~query:"가다" "가나다라"));
  let _, overflow = Palette_search.palette_entries_with_overflow m_fleet in
  Alcotest.(check bool) "UX-18 palette_entries_with_overflow reports capped workspaces"
    true (overflow <> []);

  (* UX-19: Incidents 2-step clear_all, Media_viewer [r] retry, Toast_error 7s protection *)
  let inc0, _ =
    Incidents.push ~occurred_at_unix:100.0 ~source:Health.Source_client_http
      ~summary:(Say.literal "err") ~detail:"detail" ~status:Health.Resolved
      m_fleet.incidents
  in
  let m_inc, _ =
    Nav_open.open_overlay { m_fleet with incidents = inc0 } Nav.Incidents
  in
  let m_inc_c1, _ = step m_inc (char_key "c") in
  Alcotest.(check bool) "UX-19 Incidents first c arms confirm without clearing"
    true
    (m_inc_c1.incidents.clear_confirm_armed
    && Incidents.count m_inc_c1.incidents = 1);
  let m_inc_c2, _ = step m_inc_c1 (char_key "c") in
  Alcotest.(check int) "UX-19 Incidents second c clears all entries" 0
    (Incidents.count m_inc_c2.incidents);
  let m_mv_empty, _ =
    Nav_open.open_overlay m_fleet (Nav.System_gate Nav.Media_viewer)
  in
  let m_mv_r, _ = step m_mv_empty (char_key "r") in
  Alcotest.(check bool) "UX-19 Media_viewer [r] without artifact emits warning toast"
    true
    (match m_mv_r.toast with
    | Some { level = Model.Toast_warning; _ } -> true
    | Some _ | None -> false);
  let m_err_t =
    Model.with_toast ~now:t0 ~level:Model.Toast_error (Say.literal "fatal")
      m_fleet
  in
  let m_info_try =
    Model.with_toast ~now:(Clock.Mono.after_s t0 1.0) ~level:Model.Toast_info
      (Say.literal "noisy") m_err_t
  in
  Alcotest.(check bool) "UX-19 unexpired Toast_error is not overwritten by Toast_info"
    true
    (match m_info_try.toast with
    | Some { level = Model.Toast_error; message; _ } ->
        String.equal (Say.resolve Say.Lang_en message) "fatal"
    | Some _ | None -> false);

  (* Config_store UTF-8 mid-cursor editing & Ctrl+W *)
  let cfg_ins =
    {
      m_fleet.config with
      editing_field_key = Some "server.note";
      editing_buffer = "한글 메모";
      editing_cursor = 10;
    }
    |> Config_store.edit_field (Move Left)
    |> Config_store.edit_field (Insert "X")
  in
  Alcotest.(check string) "PR54557 Config_store UTF-8 Left+insert places X at char boundary"
    "한글 X메모" cfg_ins.editing_buffer;
  let cfg_kw = Config_store.edit_field Kill_word cfg_ins in
  Alcotest.(check string) "PR54557 Config_store Ctrl+W deletes word before cursor cleanly"
    "한글 메모" cfg_kw.editing_buffer;

  (* Wiki modal opener initializes modal_edit_cursor to UTF-8 title byte length and clears return_overlay *)
  let m_stale_cursor =
    {
      m_fleet with
      nav =
        {
          m_fleet.nav with
          modal_edit_cursor = 1;
          return_overlay = Some Nav.Help;
        };
    }
  in
  let sample_wiki_detail : Wire_wiki.wiki_page_detail =
    {
      page = "한글페이지";
      slug = "한글페이지";
      file = "ko-page.md";
      frontmatter =
        {
          title = "한글 위키";
          summary = "요약";
          source = Wire_wiki.Source_research;
          author = "alpha";
          created = "2026-11-24";
          updated = "2026-11-24";
          revision = 1;
          tags = [];
        };
      sha256 = "sha256-ko";
      body_markdown = "본문";
      outgoing_links = [];
      embeds = [];
      backlinks = [];
      lint_findings = [];
    }
  in
  let m_wiki_modal =
    Wiki_edit_modal.open_wiki_edit_modal_for_detail sample_wiki_detail m_stale_cursor
  in
  Alcotest.(check int)
    "PR54557 open_wiki_edit_modal_for_detail initializes modal_edit_cursor to field 0 byte length"
    (match m_wiki_modal.inline_modal with
    | Some modal -> String.length (Modal_form.modal_active_field_value modal)
    | None -> -1)
    m_wiki_modal.nav.modal_edit_cursor;
  Alcotest.(check bool)
    "PR54557 open_wiki_edit_modal_for_detail clears return_overlay" true
    (Option.is_none m_wiki_modal.nav.return_overlay);

  (* Harness overrule opener initializes modal_edit_cursor and clears return_overlay *)
  let hh_valid_sample : Wire_verification.harness_health =
    {
      generated_at = 1000.0;
      scope_note = "test";
      last_signal_at = None;
      calibration =
        {
          total_verdicts = 1;
          approve_count = 0;
          reject_count = 1;
          labeled_count = 0;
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
            timestamp = 1000.0;
            task_id = "tk-sample";
            task_title = "Sample";
            agent_name = "alpha";
            decision = Wire_verification.Harness_reject;
            reason = "";
            evaluator_runtime = "claude";
            review_request_id = Some "review-first";
            notes_hash =
              "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
          };
        ];
      unreadable_verdicts_count = 0;
    }
  in
  let m_harness_base =
    {
      m_stale_cursor with
      nav = { m_stale_cursor.nav with workspace = Nav.Work };
      work =
        m_stale_cursor.work
        |> Work_store.apply_harness_health ~observed_at:t0 hh_valid_sample
        |> Work_store.set_tab Nav.Work_harness;
    }
  in
  let m_overrule, _ = step m_harness_base (char_key "n") in
  Alcotest.(check int)
    "PR54557 harness overrule opener initializes modal_edit_cursor"
    (match m_overrule.inline_modal with
    | Some modal -> String.length (Modal_form.modal_active_field_value modal)
    | None -> -1)
    m_overrule.nav.modal_edit_cursor;
  Alcotest.(check bool)
    "PR54557 harness overrule opener clears return_overlay" true
    (Option.is_none m_overrule.nav.return_overlay);

  let first = List.hd hh_valid_sample.recent_verdicts in
  let second =
    { first with task_id = "tk-new"; notes_hash = String.make 64 'f'
    ; review_request_id = Some "review-second" }
  in
  let apply_verdicts (m : Model.t) recent_verdicts =
    let reply = Msg.Reply_harness_health (Ok { hh_valid_sample with recent_verdicts }) in
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let overrule_overlay m =
    let next, _ = step m (char_key "n") in
    next.nav.overlay
  in
  let targets m hash =
    Option.equal Nav.equal_overlay
      (Some (Nav.Inline_action (Nav.Harness_overrule hash)))
      (overrule_overlay m)
  in
  let shifted = apply_verdicts m_harness_base [ second; first ] in
  Alcotest.(check bool) "new verdict keeps the selected overrule target"
    true (targets shifted first.notes_hash);
  let by_request =
    { shifted with work = Work_store.set_filter "review-first" shifted.work }
  in
  Alcotest.(check bool) "finding a request keeps its own submission selected"
    true (Work_store.filtered_harness_verdicts by_request.work = [ first ]
          && targets by_request first.notes_hash);
  let replaced = { first with review_request_id = Some "review-replacement" } in
  Alcotest.(check bool) "a different request at the same time does not inherit selection"
    true (Option.is_none (overrule_overlay (apply_verdicts shifted [ replaced ])));
  let removed = apply_verdicts shifted [ second ] in
  Alcotest.(check bool) "removed verdict clears the overrule target"
    true (Option.is_none (overrule_overlay removed));
  let moved, _ = step removed (key Keymap.Input.Down) in
  Alcotest.(check bool) "explicit selection can target the remaining verdict"
    true (targets moved second.notes_hash);
  let filtered =
    { shifted with work = Work_store.set_filter second.task_id shifted.work }
  in
  Alcotest.(check bool) "filtering away the verdict clears the overrule target"
    true (Option.is_none (overrule_overlay filtered));
  (* #54796 review: a pane clamp (delta 0) on the list pane keeps an empty
     selection empty; only an explicit move picks a row. *)
  let on_list (m : Model.t) = { m with nav = { m.nav with pane_index = 0; zoomed = false } } in
  List.iter
    (fun (label, (m : Model.t)) ->
      let clamped = Nav_clamp.clamp_for_pane (on_list m) in
      Alcotest.(check bool) (label ^ ": pane clamp keeps the selection empty") true
        (Option.is_none (Work_store.selected_harness_verdict clamped.work)
         && Option.is_none (overrule_overlay clamped)))
    [ ("removed", removed); ("filtered", filtered) ];
  let moved_up, _ = step (Nav_clamp.clamp_for_pane (on_list removed)) (key Keymap.Input.Up) in
  Alcotest.(check bool) "an explicit Up after the clamp still picks a row" true
    (targets moved_up second.notes_hash)

let test_ux_batch3_work_keepers_chat_mouse () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in

  (* UX-20: Keepers collapsed company header re-expands via Space and Enter *)
  let k_a = { (sample_keeper "alpha-1") with company = "org-a"; group = Some "org-a" } in
  let k_b = { (sample_keeper "beta-1") with company = "org-b"; group = Some "org-b" } in
  let fleet0 = Fleet_roster.apply_keepers ~observed_at:t0 [ k_a; k_b ] m0.fleet in
  let m_k =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Keepers };
      fleet = fleet0;
    }
  in
  let m_col, _ = Update.execute_action ~now:t0 m_k Keymap.Toggle_expand in
  Alcotest.(check (option string)) "UX-20 Space collapses org-a and anchors header"
    (Some "org-a") m_col.fleet.selected_collapsed_company;
  let m_exp_enter, _ = Update.execute_action ~now:t0 m_col Keymap.Dive_selected in
  Alcotest.(check (option string)) "UX-20 Enter on collapsed org-a re-expands it"
    None m_exp_enter.fleet.selected_collapsed_company;
  Alcotest.(check (option string)) "UX-20 re-expanded org-a selects alpha-1"
    (Some "alpha-1") m_exp_enter.fleet.selected_keeper;
  let m_col2, _ = Update.execute_action ~now:t0 m_exp_enter Keymap.Toggle_expand in
  let m_exp_space, _ = Update.execute_action ~now:t0 m_col2 Keymap.Toggle_expand in
  Alcotest.(check (option string)) "UX-20 Space on collapsed org-a re-expands it"
    None m_exp_space.fleet.selected_collapsed_company;

  (* UX-21: Work_inbox Ask choices use uppercase A..D; lowercase b toggles sidebar;
     sidebar focus blocks Fast_approve_top (Y) / Fast_deny_top (N). *)
  let sample_ask : Wire_approvals.ask_row =
    {
      ask_id = "ask-1";
      keeper = "alpha-1";
      asked_at = 1700000000.0;
      context = None;
      questions =
        [
          {
            question_id = "q-1";
            header = "Confirm";
            prompt = "Proceed?";
            mode = Wire_approvals.Ask_single;
            allow_free_text = false;
            free_text_hint = None;
            choices =
              [
                { choice_id = "c1"; label = "Opt1"; description = Some "first" };
                { choice_id = "c2"; label = "Opt2"; description = Some "second" };
              ];
          };
        ];
      resolution = Wire_approvals.Ask_open;
      viewer_can_answer = true;
    }
  in
  let sample_apr : Wire_approvals.held_tool_approval =
    {
      approval_id = "apr-1";
      tool_call_id = "tc-1";
      keeper = "alpha-1";
      tool = "git_push";
      args_preview = "{}";
      question = "Push?";
      because = None;
      asked_at = 1700000000.0;
      timeout_sec = Some 60.0;
      viewer_can_answer = true;
    }
  in
  let m_ask =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Work;
          pane_index = 1;
          sidebar_open = Some true;
        };
      work =
        m0.work
        |> Work_store.set_tab Nav.Work_inbox
        |> Work_store.apply_asks ~observed_at:t0 [ sample_ask ]
        |> Work_store.apply_tool_approvals ~observed_at:t0 [ sample_apr ];
      attention =
        Attention.rebuild ~asks:[ sample_ask ] ~tool_approvals:[ sample_apr ]
          ~gate_pending:[] ~goals:[] m0.attention
        |> Attention.select_triage_index 1;
    }
  in
  let m_b, cmds_b = step m_ask (char_key ~alt:true "b") in
  Alcotest.(check bool) "UX-21 Alt+b from Ask focuses docked sidebar without submitting Ask choice 2"
    true (Sidebar_layout.sidebar_has_focus m_b);
  Alcotest.(check int) "UX-21 Alt+b emits no Ask HTTP submission" 0
    (List.length cmds_b);
  let m_b2, cmds_b2 = step m_b (char_key "b") in
  Alcotest.(check bool) "UX-21 bare b while sidebar focused collapses sidebar instead of submitting Ask choice 2"
    false (Sidebar_layout.sidebar_visible m_b2);
  Alcotest.(check int) "UX-21 bare b from focused sidebar emits 0 Ask HTTP submissions"
    0 (List.length cmds_b2);
  let _, cmds_a = step m_ask (char_key "b") in
  Alcotest.(check bool) "UX-21 bare b on focused Inbox Ask submits choice 2" true
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_ask_answer { ask_id = "ask-1"; _ }; _ } ->
             true
         | _ -> false)
       cmds_a);
  let m_sb =
    { m_ask with nav = { m_ask.nav with sidebar_focused = true } }
  in
  Alcotest.(check bool) "UX-21 sidebar focus takes precedence over Ask_choice_focused"
    true
    (match Pane_focus.active_focus_scope m_sb with
    | Nav.Workspace_focused Nav.Work -> true
    | Nav.Global | Nav.Workspace_focused _ | Nav.Inspector_focused _
    | Nav.Composer_focused | Nav.Ask_choice_focused | Nav.Approval_strip_focused
    | Nav.Overlay_focused _ ->
        false);
  let _, cmds_y = step m_sb (char_key "Y") in
  Alcotest.(check int) "UX-21 sidebar focus blocks Y Fast_approve_top" 0
    (List.length cmds_y);
  let _, cmds_n = step m_sb (char_key "N") in
  Alcotest.(check int) "UX-21 sidebar focus blocks N Fast_deny_top" 0
    (List.length cmds_n);

  (* UX-22: Work_candle_scorecard has 2 focusable panes and pane 1 scrolls ledger_scroll_offset *)
  let sample_candle : Wire_candle.candle_ledger =
    {
      ledger_state = Wire_candle.Ledger_present;
      total_events = 40;
      balance_error = None;
      policy_configuration = Wire_candle.Configuration_enabled;
      pricing_mode = "fixed";
      half_life = Wire_candle.Half_life_off;
      issued_milli = "50000";
      burned_milli = "8000";
      circulating_milli = "42000";
      total_supply_milli = "42000";
      active_keepers = 1;
      diagnostics =
        {
          unattributed_count = 0;
          backlog_fenced_count = 0;
          zero_linked_tasks_goals = 0;
          held_windows_count = 0;
        };
      balances =
        [
          {
            keeper = "alpha-1";
            balance_milli = 42000;
            decayed_milli = "0";
            last_event_unix = Some 1700000000.0;
            owned_items = [];
          };
        ];
      recent_events =
        List.init 40 (fun i : Wire_candle.candle_event ->
            {
              seq = i + 1;
              at_unix = 1700000000.0 +. float_of_int i;
              kind =
                Wire_candle.Candle_granted
                  {
                    keeper = "alpha-1";
                    amount_milli = 1000;
                    reason = Printf.sprintf "event %d" i;
                  };
            });
    }
  in
  let m_candle =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      work =
        m0.work
        |> Work_store.set_tab Nav.Work_candle_scorecard
        |> Work_store.apply_candle_ledger ~observed_at:t0 sample_candle;
    }
  in
  Alcotest.(check int) "UX-22 Work_candle_scorecard has 2 focusable panes" 2
    (Pane_layout.focusable_pane_count m_candle);
  let m_candle_p1, _ = step m_candle (key Keymap.Input.Tab) in
  Alcotest.(check int) "UX-22 Tab focuses Ledger Events pane 1" 1
    m_candle_p1.nav.pane_index;
  let m_candle_scrolled, _ = step m_candle_p1 (key Keymap.Input.Down) in
  Alcotest.(check bool) "UX-22 Down in pane 1 increments ledger_scroll_offset" true
    (m_candle_scrolled.work.ledger_scroll_offset > 0);

  (* UX-23: Work_tasks & Work_schedules have 2 focusable panes and pane 1 scrolls detail_scroll_offset *)
  let long_desc = String.concat "\n" (List.init 60 (fun i -> Printf.sprintf "Task line %d" i)) in
  let sample_task : Wire_tasks.task =
    {
      id = "t-1";
      title = "Long Task";
      description = Some long_desc;
      priority = 2;
      status = Wire_tasks.Todo;
      goal_link = Wire_tasks.Unlinked;
      contract = None;
      created_at = Some "2026-11-24T00:00:00Z";
      updated_at = Some "2026-11-24T00:00:00Z";
      unanswered_rejection = None;
    }
  in
  let m_tasks =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      work =
        m0.work
        |> Work_store.set_tab Nav.Work_tasks
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[] ~tasks:[ sample_task ]);
    }
  in
  Alcotest.(check int) "UX-23 Work_tasks has 2 focusable panes" 2
    (Pane_layout.focusable_pane_count m_tasks);
  let m_tasks_p1, _ = step m_tasks (key Keymap.Input.Tab) in
  let m_tasks_sc, _ = step m_tasks_p1 (key Keymap.Input.Down) in
  Alcotest.(check bool) "UX-23 Work_tasks pane 1 scrolls detail_scroll_offset" true
    (m_tasks_sc.work.detail_scroll_offset > 0);
  let sample_sched : Wire_schedules.schedule_row =
    {
      schedule_instance_id = "si-1";
      schedule_id = "sc-1";
      status = Wire_schedules.Sched_scheduled;
      source = "keeper";
      due_at_unix = 1700003600.0;
      next_due_at_unix = Some 1700007200.0;
      recurrence_kind = "interval";
      recurrence_summary = "every 1h";
      payload_kind = Some "wake";
      payload_support = "supported";
      payload_target = Some "alpha-1";
      payload_keeper_name = Some "alpha-1";
      payload_summary = Some long_desc;
      last_wake_unix = None;
      last_disposition = Wire_schedules.Wake_never;
      observation = None;
    }
  in
  let m_scheds =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      work =
        m0.work
        |> Work_store.set_tab Nav.Work_schedules
        |> Work_store.apply_schedules ~observed_at:t0 ([ sample_sched ], None);
    }
  in
  Alcotest.(check int) "UX-23 Work_schedules has 2 focusable panes" 2
    (Pane_layout.focusable_pane_count m_scheds);
  let m_scheds_p1, _ = step m_scheds (key Keymap.Input.Tab) in
  let m_scheds_sc, _ = step m_scheds_p1 (key Keymap.Input.Down) in
  Alcotest.(check bool) "UX-23 Work_schedules pane 1 scrolls detail_scroll_offset" true
    (m_scheds_sc.work.detail_scroll_offset > 0);

  let sample_verif : Wire_verification.verification_request =
    {
      request_id = "v-1";
      task_id = "t-1";
      task_title = "Long Task";
      submitted_by = "alpha-1";
      created_at_unix = Some 1700000000.0;
      completion_contract = [];
      required_artifacts = Ok [];
      submitted_evidence = Wire_verification.Submitted [];
      evidence_projection_error = None;
      review_observation = None;
    }
  in
  let m_pipe_tiny_base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:24 ~lang:Say.Lang_en () in
  let m_pipe_tiny =
    {
      m_pipe_tiny_base with
      nav = { m_pipe_tiny_base.nav with workspace = Nav.Work; pane_index = 1 };
      attention = m_ask.attention;
      drafts =
        m_pipe_tiny_base.drafts
        |> Drafts.set_active_keeper "alpha-1"
        |> Drafts.insert_text "line1\nline2\nline3";
      work =
        m_pipe_tiny_base.work
        |> Work_store.set_tab Nav.Work_pipeline
        |> Work_store.apply_verifications ~observed_at:t0 [ sample_verif ];
    }
  in
  (* UX-25: Zoomed Work > Tasks Raw JSON toggle exposes pane 1 with independent json_scroll_offset *)
  let m_dive =
    let m_tz, _ = Nav_jump.jump_to_task ~zoomed:true m_tasks "t-1" in
    {
      m_tz with
      infra = { m_tz.infra with show_raw_json = true };
    }
  in
  Alcotest.(check int) "UX-25 Zoomed Work > Tasks with Raw JSON on wide viewport has 2 panes" 2
    (Pane_layout.focusable_pane_count m_dive);
  let m_dive_p1, _ = step m_dive (key Keymap.Input.Tab) in
  Alcotest.(check int) "UX-25 Tab focuses Raw JSON pane 1" 1
    m_dive_p1.nav.pane_index;
  let m_dive_short =
    { m_dive_p1 with viewport = { Model.cols = 140; rows = 12 } }
  in
  let m_dive_js, _ = step m_dive_short (key Keymap.Input.Down) in
  Alcotest.(check bool) "UX-25 Down in JSON pane increments json_scroll_offset" true
    (m_dive_js.nav.json_scroll_offset > 0);
  Alcotest.(check int) "UX-25 JSON scroll leaves task_dive_desc_scroll untouched" 0
    m_dive_js.work.task_dive_desc_scroll;

  (* UX-26: Keepers empty filtered roster collapses to 1 pane; Keeper_config [d] dry-run works on Bool *)
  let m_k_empty =
    {
      m_k with
      fleet = Fleet_roster.set_filter "no-such-keeper-xyz" m_k.fleet;
    }
  in
  Alcotest.(check int) "UX-26 Keepers empty filtered roster has 1 focusable pane" 1
    (Pane_layout.focusable_pane_count m_k_empty);
  let bool_field : Wire_config.schema_field =
    {
      table = "keeper";
      key = "enabled";
      full_key = "keeper.enabled";
      label = "Enabled";
      env = None;
      description = None;
      kind = Wire_config.Field_bool;
      value = Wire_config.Val_bool true;
      default_value = Some (Wire_config.Val_bool true);
      provenance = Wire_config.Prov_project;
      value_state = Wire_config.Written_unshipped;
      shipped_value = None;
      reload_scope = Wire_config.Hot_reload;
      secret = false;
      writable = true;
    }
  in
  let cfg_bool =
    Config_store.empty
    |> Config_store.set_target (Wire_config.Target_keeper "alpha-1")
    |> Config_store.apply_schema ~observed_at:t0
         {
           target = Wire_config.Target_keeper "alpha-1";
           keeper = Some "alpha-1";
           file_exists = true;
           file_sha256 = "sha256-bool";
           sections =
             [
               {
                 id = "keeper";
                 category = Wire_config.Cat_keepers_companies;
                 title = "Keeper";
                 fields = [ bool_field ];
               };
             ];
         }
  in
  let m_kcfg =
    {
      m_k with
      fleet =
        m_k.fleet
        |> Fleet_roster.select_keeper "alpha-1"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_config;
      nav =
        {
          m_k.nav with
          workspace = Nav.Keepers;
          zoomed = true;
          pane_index = 0;
        };
      config = cfg_bool;
    }
  in
  let m_kcfg_toggled, cmds_sp = step m_kcfg (char_key " ") in
  Alcotest.(check int)
    "UX-26 Keeper_config [Space] on Field_bool stages local toggle without HTTP POST"
    0 (List.length cmds_sp);
  Alcotest.(check int) "UX-26 Keeper_config [Space] stages 1 dirty patch" 1
    (Config_store.dirty_count m_kcfg_toggled.config);
  let _, cmds_diff = step m_kcfg_toggled (char_key "d") in
  Alcotest.(check bool) "UX-26 Keeper_config [d] emits dry-run Post_config_patch on dirty Field_bool"
    true
    (List.exists
       (function
         | Cmd.Http_post { req = Cmd.Post_config_patch { patch = { dry_run = true; _ }; _ }; _ } ->
             true
         | _ -> false)
       cmds_diff);

  (* UX-27: Chat stream preserves scrollback anchor; sidebar wheel only scrolls sidebar;
     Pane_layout.pane_rects hit-tests 3-pane layout on Left_press. *)
  let f_chat =
    fleet0
    |> Fleet_chat_stream.start_chat_stream ~keeper:"alpha-1" ~request_id:"req-1"
  in
  let f_chat = { f_chat with chat_scroll_offset = 5 } in
  let f_chat2 =
    Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha-1"
      ~request_id:"req-1"
      (Wire_chat_stream.Chunk_text_delta
         {
           operation_id = None;
           delta = "\nline2\nline3";
           owner = Wire_chat_journal.Server_text;
         })
      f_chat
  in
  Alcotest.(check int)
    "UX-27 chat stream chunk adjusts chat_scroll_offset by added newlines when scrolled up"
    7 f_chat2.chat_scroll_offset;
  let m_sb_dive =
    {
      m_dive with
      nav =
        {
          m_dive.nav with
          inspector = Some (Nav.Verification_inspector "v-1");
          sidebar_open = Some true;
          sidebar_scroll = 0;
        };
    }
  in
  let m_sb_wheel, _ =
    Update.step ~now:t0 m_sb_dive
      (Msg.Mouse_event
         (Masc_tui_term.Input_decoder.Wheel
            { dir = Masc_tui_term.Input_decoder.Wheel_down; col = 5; row = 10 }))
  in
  Alcotest.(check bool) "UX-27 sidebar wheel does not wipe inspector" true
    (Option.is_some m_sb_wheel.nav.inspector);
  let rects_pipe = Pane_layout.pane_rects m_pipe_tiny in
  Alcotest.(check bool) "UX-27 Pane_layout.pane_rects computes non-empty rects" true
    (rects_pipe <> []);
  let m_pipe_wide =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work; pane_index = 0 };
      work = Work_store.set_tab Nav.Work_pipeline m0.work;
    }
  in
  let wide_rects = Pane_layout.pane_rects m_pipe_wide in
  Alcotest.(check bool) "UX-27 wide pipeline exposes >=2 pane rects" true
    (List.length wide_rects >= 2);
  let last_idx = List.length wide_rects - 1 in
  let target_r = List.nth wide_rects last_idx in
  let m_clicked, _ =
    Update.step ~now:t0 m_pipe_wide
      (Msg.Mouse_event
         (Masc_tui_term.Input_decoder.Left_press
            { col = target_r.x + 2; row = target_r.y + 2 }))
  in
  Alcotest.(check int) "UX-27 Left_press inside last pane_rect focuses that pane"
    last_idx m_clicked.nav.pane_index

let suites =
  [ ( "overlays"
    , [ Alcotest.test_case
            "UX Batch 2: Ack scope, modal/settings cursors, dirty Esc, @mention, /btw, Drawer, Help, UTF-8 & Toast"
            `Quick test_ux_batch2_modals_settings_overlays
      ; Alcotest.test_case
            "UX Batch 3: Keepers collapse, Ask sidebar guard, Candle/Tasks/Schedules/JSON panes, Config [d] & Mouse/Chat"
            `Quick test_ux_batch3_work_keepers_chat_mouse
      ] )
  ]
