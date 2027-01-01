open Masc_tui_core
open Masc_tui_keymap
open Update_action_reads
open Update_action_modals
open Update_action_steps

let rec execute_action ~now (m : Model.t) action =
  match action with
  | Keymap.Switch_workspace ws -> Nav_jump.switch_workspace m ws
  | Keymap.Toggle_sidebar ->
      Update_action_focus.toggle_sidebar ~now m
  | Keymap.Sub_tab dir ->
      if Sidebar_layout.sidebar_has_focus m then (m, [])
      else Nav_tabs.cycle_sub_tab m dir
  | Keymap.Cycle_focus_pane dir -> Update_action_focus.cycle_focus_pane ~now m dir
  | Keymap.Focus_composer -> Update_action_focus.focus_composer m
  | Keymap.Focus_filter -> Update_action_focus.focus_filter m
  | Keymap.Dive_selected -> Update_action_focus.dive_selected ~now m
  | Keymap.Confirm_selected ->
      Update_action_confirm.confirm_selected ~now ~press:(execute_action ~now) m
  | Keymap.Pop_back_or_close -> Update_action_focus.pop_back_or_close ~now m
  | Keymap.Open_settings -> Nav_open.open_global_settings m
  | Keymap.Open_account -> Update_action_focus.open_account m
  | Keymap.Teleport_blocked -> Attention_answers.teleport_blocked ~now m
  | Keymap.Open_incidents -> Nav_open.open_incidents m
  | Keymap.Voice_ptt_toggle -> Voice_toggle.toggle_voice ~now m
  | Keymap.Fast_approve_top -> Attention_answers.fast_approve_top ~now m
  | Keymap.Fast_deny_top -> Attention_answers.fast_deny_top ~now m
  | Keymap.Ask_select_choice choice_1based -> Update_action_requests.ask_select_choice ~now m choice_1based
  | Keymap.Open_help -> Update_action_focus.open_help m
  | Keymap.Open_palette -> Palette_search.open_palette m Model.Palette_commands
  | Keymap.Open_keeper_switcher -> Palette_search.open_palette m Model.Palette_keepers
  | Keymap.Open_model_switcher -> open_models m
  | Keymap.Toggle_tool_details ->
      let in_memory_surface =
        (not (Drafts.is_focused m.drafts))
        && Option.is_some (Memory_diagram.active_memory_scope_rect m)
      in
      if in_memory_surface then
        Memory_diagram_open.open_memory_diagram ~now
          ~kind:Knowledge_state.Diagram_formation_tree m
      else apply_slash_tools ~now None m
  | Keymap.Open_queue_context -> Update_action_focus.open_queue_context m
  | Keymap.Open_addon_question ->
      if not (Study_window.available m) then m, []
      else (match Study_window.announced m with
        | Some row -> Study_window.show_question row m
        | None ->
            (Model.with_toast ~now ~level:Model.Toast_info
               (Say.make ~ko:"답할 질문이 있는지 다시 확인합니다" ~en:"Checking for open questions") m,
             [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } }]))
  | Keymap.Open_study_review ->
      if Study_window.available m then Study_window.show Masc_tui_protocol.Wire_study.Latest m
      else m, []
  | Keymap.Toggle_thinking ->
      ({ m with fleet = Fleet_transcript_view.cycle_thinking_mode m.fleet }, [])
  | Keymap.Cycle_origin_mode ->
      ({ m with fleet = Fleet_transcript_view.cycle_origin_mode m.fleet }, [])
  | Keymap.Composer_kill_word when m.account.token_editor.active ->
      let wipe = Masc_tui_term.Text_cursor.at_end Kill_line_start in
      ({ m with account = Account_store.edit_token_draft wipe m.account }, [])
  | Keymap.Composer_kill_word ->
      ({ m with drafts = Drafts.edit Kill_word m.drafts }, [])
  | Keymap.Composer_newline ->
      ({ m with drafts = Drafts.insert_newline m.drafts }, [])
  | Keymap.Submit_steer -> Update_composer_send.submit ~now ~mode:Drafts.Mode_steer m
  | Keymap.Submit_followup -> Update_composer_send.submit ~now ~mode:Drafts.Mode_follow_up m
  | Keymap.Move dir -> Update_action_focus.move ~now m dir
  | Keymap.Toggle_expand -> Update_action_views.toggle_expand ~now m
  | Keymap.Create_new -> Update_action_create.create_new ~now m
  | Keymap.Refresh when Option.is_some m.work.memory_scene
                        && m.server_identity.mismatch_state <> Model.Mismatch_halted ->
      Memory_scene_view.retry m
  | Keymap.Refresh ->
      Update_action_requests.refresh ~now m
  | Keymap.Copy_selected -> Update_action_exports.copy_selected ~now m
  | Keymap.Copy_board_post_number -> Update_action_exports.copy_board_post_number m
  | Keymap.Open_external -> Update_action_exports.open_external ~now m
  | Keymap.Toggle_zoom ->
      if Sidebar_layout.sidebar_has_focus m then (m, [])
      else if not (Model.can_zoom_current_view m) then
        if m.nav.zoomed then (Nav_enter.unzoom_view m, []) else (m, [])
      else
        let next, _, cmds = Nav_enter.toggle_zoom_view m in
        if Option.is_some (Memory_diagram.active_diagram next) then
          Memory_diagram_open.refresh_open_memory_diagram ~now next
        else (next, cmds)
  | (Keymap.Cycle_memory_view | Keymap.Cycle_view_mode)
    when Option.is_some (Pane_focus.personal_memory_focused m) ->
      (* [t] and [v] change the Memory tab under the view, so they leave it. *)
      ( set_personal_memory m (Personal_memory_store.close m.personal_memory)
      , [] )
  | Keymap.Cycle_memory_view when Pane_focus.is_memory_explorer_surface m && not (Sidebar_layout.sidebar_has_focus m)
      && Option.is_some (Option.bind (active_memory_reading m) Knowledge_memory_reading.reading_turn) ->
      let knowledge = Knowledge_memory_reading.next_reading_turn m.knowledge in
      if knowledge == m.knowledge then m, []
      else View_fetches.read_memory_transcript { m with knowledge }
  | Keymap.Cycle_memory_view ->
      Update_action_views.cycle_memory_view ~now m
  | Keymap.Toggle_memory_sort when Pane_focus.is_memory_explorer_surface m
      && Nav.equal_workspace m.nav.workspace Nav.Knowledge && Option.is_none m.knowledge.memory_diff_keeper
      && Knowledge_state.equal_memory_subview m.knowledge.memory_subview Knowledge_state.Mem_diff_flow
      && Option.is_none (active_memory_reading m) && Option.is_none (Memory_diagram.active_diagram m)
      && Option.is_none m.knowledge.world_chart ->
      {m with knowledge = Knowledge_memory_store.cycle_world_order m.knowledge}, []
  | Keymap.Toggle_memory_sort ->
      Update_action_views.toggle_memory_sort m
  | Keymap.Cycle_signal_or_source -> Update_action_views.cycle_signal_or_source ~now m
  | Keymap.Cycle_sort_or_speak -> Update_action_views.cycle_sort_or_speak ~now m
  | Keymap.Cycle_hearth_or_overrule -> Update_action_views.cycle_hearth_or_overrule ~now m
  | Keymap.Cycle_time_window
    when Pane_focus.is_memory_explorer_surface m
         && Option.is_none (Memory_diagram.active_diagram m)
         && Option.is_none (active_memory_reading m)
         && Knowledge_state.equal_memory_view_mode m.knowledge.memory_view_mode Knowledge_state.View_facts
         && ((Nav.equal_workspace m.nav.workspace Nav.Keepers
              && Knowledge_state.equal_keeper_memory_subview m.knowledge.keeper_memory_subview Knowledge_state.Kmem_diff_flow)
            || (Nav.equal_workspace m.nav.workspace Nav.Knowledge
                && Option.is_some m.knowledge.memory_diff_keeper
                && Knowledge_state.equal_memory_subview m.knowledge.memory_subview Knowledge_state.Mem_diff_flow)) ->
      {m with knowledge = Knowledge_memory_store.toggle_memory_turn_window m.knowledge}, []
  | Keymap.Cycle_time_window -> Update_action_views.cycle_time_window m
  | Keymap.Cycle_view_mode -> Update_action_views.cycle_view_mode ~now m
  | Keymap.Draft_wardrobe_request -> Update_action_requests.draft_wardrobe_request ~now m
  | Keymap.Context_primary_action -> Update_action_requests.context_primary_action ~now m
  | Keymap.Toggle_artifact_share -> Update_action_exports.toggle_artifact_share ~now m
  | Keymap.Step_revision dir -> Update_action_views.step_revision ~now m dir
  | Keymap.Reset_pane_sizes ->
      Update_action_views.reset_pane_sizes ~now m
  | Keymap.Cycle_doc_tab dir -> Update_action_views.cycle_doc_tab m dir
  | Keymap.Close_doc_tab -> Nav_tabs.close_knowledge_doc_tab m
  | Keymap.Step_context_item dir -> Update_action_views.step_context_item ~now m dir
  | Keymap.Find_or_show_facts -> Update_action_requests.find_or_show_facts m
  | Keymap.Upvote_board_target -> Update_action_views.upvote_on_board ~now m
  | Keymap.Unbind_connector -> Update_action_requests.unbind_connector ~now m
  | Keymap.Entity_approve_or_assign -> Update_action_requests.entity_approve_or_assign ~now m
  | Keymap.Entity_reject_or_cancel -> Update_action_stop.entity_reject_or_cancel ~now m
  | Keymap.Edit_or_export -> Update_action_edit.edit_or_export ~now m
  | Keymap.Configure_provider_key -> Update_action_requests.configure_provider_key m
  | Keymap.Account_login -> Update_action_requests.account_login ~now m
  | Keymap.Poll_account_login -> Update_action_requests.poll_account_login ~now m
  | Keymap.Copy_hash -> Update_action_exports.copy_hash ~now m
  | Keymap.Dismiss_errors -> Update_action_requests.dismiss_errors ~now m
  | Keymap.Board_vote dir -> Update_action_requests.board_vote ~now m dir
  | Keymap.Toggle_memory_scope -> Update_action_views.toggle_memory_scope ~now m
  | Keymap.Copy_public_url -> Update_action_exports.copy_public_url ~now m
  | Keymap.Ask_code_name ->
      Update_action_requests.ask_code_name ~now m
  | Keymap.Ask_code_question asked -> Update_action_requests.ask_code_question m asked
  | Keymap.Ask_code_outline ->
      Update_action_requests.ask_code_outline ~now m
  | Keymap.Probe_sandbox -> Update_action_requests.probe_sandbox ~now m
  | Keymap.Refresh_browser_tabs -> Update_action_requests.refresh_browser_tabs ~now m
  | Keymap.Open_personal_memory -> Update_action_focus.open_personal_memory m
  | Keymap.Open_memory_recovery ->
      let keeper_default =
        Option.value (resolve_memory_act_keeper m) ~default:""
      in
      open_memory_act_modal m ~keeper_default
  | Keymap.Search_prev_match ->
      if
        Pane_focus.is_artifact_doc_search_active m
        && not (String.equal (String.trim m.knowledge.artifact_search_query) "")
      then step_artifact_search ~now ~delta:(-1) m
      else (m, [])
  | Keymap.Toggle_memory_chart ->
      Update_action_views.toggle_memory_chart ~now m
  | Keymap.Open_external_editor -> Update_action_edit.open_external_editor ~now m
  | Keymap.Interrupt_turn -> Update_action_requests.interrupt_turn ~now m
  | Keymap.Delete_selected -> Update_action_requests.delete_selected ~now m
  | Keymap.Link_task_goal -> Update_action_requests.link_task_goal ~now m
  | Keymap.Block_goal -> block_selected_goal ~now m
  | Keymap.Record_goal_measurement ->
      if not (Pane_focus.goal_action_focused m) then (m, [])
      else (
        match Work_decisions.goal_measure_target m with
        | Ok target -> Nav_forms.open_inline_modal m (Nav.Goal_measure_form target)
        | Error reason -> (Model.with_toast ~now ~level:Model.Toast_warning reason m, []))
  | Keymap.Keeper_wake_or_online -> Update_action_requests.keeper_wake_or_online ~now m
  | Keymap.Keeper_stop_armed -> Update_action_requests.keeper_stop_armed ~now m
  | Keymap.Quit_app -> Update_action_focus.quit_app ~now m
