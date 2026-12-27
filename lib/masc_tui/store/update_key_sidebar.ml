open Masc_tui_keymap

let run ~now m (action : Keymap.action) =
  match action with
  | Keymap.Toggle_sidebar
  | Keymap.Move _
  | Keymap.Dive_selected
  | Keymap.Pop_back_or_close
  | Keymap.Cycle_focus_pane _
  | Keymap.Switch_workspace _
  | Keymap.Sub_tab _
  | Keymap.Open_palette
  | Keymap.Open_settings
  | Keymap.Open_account
  | Keymap.Open_incidents
  | Keymap.Open_queue_context
  | Keymap.Open_addon_question
  | Keymap.Open_study_review
  | Keymap.Open_help
  | Keymap.Open_keeper_switcher
  | Keymap.Open_model_switcher
  | Keymap.Teleport_blocked
  | Keymap.Focus_composer
  | Keymap.Focus_filter
  | Keymap.Voice_ptt_toggle
  | Keymap.Refresh
  | Keymap.Toggle_tool_details
  | Keymap.Toggle_thinking
  | Keymap.Cycle_origin_mode
  | Keymap.Interrupt_turn
  | Keymap.Quit_app ->
      Update_actions.execute_action ~now m action
  | Keymap.Account_login -> Update_nav_move.apply_move m Keymap.Right
  | Keymap.Fast_approve_top
  | Keymap.Fast_deny_top
  | Keymap.Confirm_selected
  | Keymap.Ask_select_choice _
  | Keymap.Composer_kill_word
  | Keymap.Composer_newline
  | Keymap.Submit_steer
  | Keymap.Submit_followup
  | Keymap.Toggle_expand
  | Keymap.Create_new
  | Keymap.Copy_selected
  | Keymap.Copy_board_post_number
  | Keymap.Open_external
  | Keymap.Toggle_zoom
  | Keymap.Cycle_memory_view
  | Keymap.Toggle_memory_sort
  | Keymap.Cycle_signal_or_source
  | Keymap.Cycle_sort_or_speak
  | Keymap.Cycle_hearth_or_overrule
  | Keymap.Cycle_time_window
  | Keymap.Cycle_view_mode
  | Keymap.Context_primary_action
  | Keymap.Draft_wardrobe_request
  | Keymap.Toggle_artifact_share
  | Keymap.Step_revision _
  | Keymap.Reset_pane_sizes
  | Keymap.Cycle_doc_tab _
  | Keymap.Close_doc_tab
  | Keymap.Step_context_item _
  | Keymap.Find_or_show_facts
  | Keymap.Upvote_board_target
  | Keymap.Unbind_connector
  | Keymap.Entity_approve_or_assign
  | Keymap.Entity_reject_or_cancel
  | Keymap.Edit_or_export
  | Keymap.Configure_provider_key
  | Keymap.Poll_account_login
  | Keymap.Copy_hash
  | Keymap.Dismiss_errors
  | Keymap.Board_vote _
  | Keymap.Toggle_memory_scope
  | Keymap.Copy_public_url
  | Keymap.Probe_sandbox
  | Keymap.Ask_code_name
  | Keymap.Ask_code_question _
  | Keymap.Ask_code_outline
  | Keymap.Refresh_browser_tabs
  | Keymap.Open_memory_recovery
  | Keymap.Open_personal_memory
  | Keymap.Search_prev_match
  | Keymap.Toggle_memory_chart
  | Keymap.Open_external_editor
  | Keymap.Delete_selected
  | Keymap.Link_task_goal
  | Keymap.Block_goal
  | Keymap.Record_goal_measurement
  | Keymap.Keeper_wake_or_online
  | Keymap.Keeper_stop_armed ->
      (m, [])
