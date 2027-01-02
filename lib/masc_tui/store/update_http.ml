let apply_http_reply ~now (m : Model.t) reply =
  match reply with
  | Msg.Reply_discord_reply { request; workspace; result } ->
      Update_http_chat.discord_reply ~now ~request ~workspace result m
  | Msg.Reply_auth_whoami result ->
      Update_http_account.auth_whoami ~now result m
  | Msg.Reply_auth_provider_accounts (generation, result) ->
      Update_http_account.auth_provider_accounts ~now (generation, result) m
  | Msg.Reply_auth_integrations (generation, result) ->
      Update_http_account.auth_integrations ~now (generation, result) m
  | Msg.Reply_setup_account_verify { request; result } ->
      Update_http_account.setup_account_verify ~now ~request result m
  | Msg.Reply_ma_setup_account_key_register { integration_id; result } ->
      Update_http_account.ma_setup_account_key_register ~now ~integration_id result m
  | Msg.Reply_ma_setup_account_key_replace { provider_account_id; result } ->
      Update_http_account.ma_setup_account_key_replace ~now ~provider_account_id result m
  | Msg.Reply_ma_setup_account_key_remove { provider_account_id; result } ->
      Update_http_account.ma_setup_account_key_remove ~now ~provider_account_id result m
  | Msg.Reply_auth_keepers result ->
      Update_http_personal_keeper.auth_keepers ~now result m
  | Msg.Reply_auth_keeper_create { keeper_id; modal_submission_id; result } ->
      Update_http_personal_keeper.auth_keeper_create ~now ~keeper_id ~modal_submission_id result m
  | Msg.Reply_auth_keeper_assign { keeper_id; result; runtime_id = _ } ->
      Update_http_personal_keeper.auth_keeper_assign ~now ~keeper_id result m
  | Msg.Reply_auth_keeper_conversation { keeper_id; conversation_id; result } ->
      Update_http_personal_keeper.auth_keeper_conversation ~now ~keeper_id ~conversation_id result m
  | Msg.Reply_auth_keeper_conversation_start { keeper_id; result } ->
      Update_http_personal_keeper.auth_keeper_conversation_start ~now ~keeper_id result m
  | Msg.Reply_auth_keeper_turn { keeper_id; message; result } ->
      Update_http_personal_keeper.auth_keeper_turn ~now ~keeper_id ~message result m
  | Msg.Reply_auth_keeper_conversation_delete { keeper_id; conversation_id; result } ->
      Update_http_personal_keeper.auth_keeper_conversation_delete ~now ~keeper_id ~conversation_id result m
  | Msg.Reply_setup_login_input { login_id; modal_submission_id; result } ->
      Update_http_account.setup_login_input ~now ~login_id ~modal_submission_id result m
  | Msg.Reply_setup_login_cancel { login_id; result } ->
      Update_http_account.setup_login_cancel ~now ~login_id result m
  | Msg.Reply_dashboard_shell result ->
      Update_http_fleet.dashboard_shell ~now result m
  | Msg.Reply_keepers_roster { started_at; result } ->
      Update_http_fleet.keepers_roster ~now ~started_at result m
  | Msg.Reply_keeper_row { keeper; observer_instance_id; started_at; result } ->
      Update_http_fleet.keeper_row ~now ~keeper ~observer_instance_id ~started_at result m
  | Msg.Reply_keeper_turns { started_at; result } ->
      Update_http_fleet.keeper_turns ~now ~started_at result m
  | Msg.Reply_keeper_turn_records { keeper; result } ->
      Update_http_fleet.keeper_turn_records ~now ~keeper result m
  | Msg.Reply_chat_queue { keeper; requested_at; operations; running_batch; result } ->
      Update_http_chat.chat_queue ~now ~keeper ~requested_at ~operations ~running_batch result m
  | Msg.Reply_chat_absence { keeper; operation_id; requested_at } ->
      Update_http_chat.chat_absence ~now ~keeper ~operation_id ~requested_at m
  | Msg.Reply_chat_status { keeper; operation_id; requested_at; result } ->
      Update_http_chat.chat_status ~now ~keeper ~operation_id ~requested_at result m
  | Msg.Reply_chat_history { keeper; result } ->
      Update_http_chat.chat_history ~now ~keeper result m
  | Msg.Reply_chat_operation_events { keeper; operation_id; from; result } ->
      Update_http_chat.chat_operation_events ~now ~keeper ~operation_id ~from result m
  | Msg.Reply_turn_interrupt { keeper; target; result } ->
      Update_http_fleet.turn_interrupt ~now ~keeper ~target result m
  | Msg.Reply_keeper_lifecycle { keeper; op; req_seq; modal_submission_id; result } ->
      Update_reply_lifecycle.apply ~now ~keeper ~op ~req_seq ~modal_submission_id result m
  | Msg.Reply_planning_goals goals ->
      Update_http_work.planning_goals ~now goals m
  | Msg.Reply_planning result ->
      Update_http_work.planning ~now result m
  | Msg.Reply_planning_backlog counts ->
      Update_http_work.planning_backlog counts m
  | Msg.Reply_verifications { view; generation; result } ->
      Update_http_work.verifications ~now ~view ~generation result m
  | Msg.Reply_schedule_create { schedule_id; modal_submission_id; result } ->
      Update_action_ack.schedule_create ~now ~schedule_id ~modal_submission_id result m
  | Msg.Reply_schedules result ->
      Update_http_work.schedules ~now result m
  | Msg.Reply_schedule_page (query, result) ->
      Update_http_work.schedule_page ~now query result m
  | Msg.Reply_schedule_history (query, result) ->
      Update_http_work.schedule_history ~now query result m
  | Msg.Reply_asks (generation, result) ->
      Update_http_work.asks ~now ~generation result m
  | Msg.Reply_tool_approvals (generation, result) ->
      Update_http_work.tool_approvals ~now ~generation result m
  | Msg.Reply_shop_receipts { target; generation; before_seq; result } ->
      Update_http_work.shop_receipts ~now ~target ~generation ~before_seq result m
  | Msg.Reply_memory_scene (request, result) -> Memory_scene_view.metadata ~now m request result
  | Msg.Reply_memory_scene_image (request, revision, result) -> Memory_scene_view.image ~now m request revision result
  | Msg.Reply_machine_screen (subscription, result) ->
      Update_http_lanes.machine_screen ~now (subscription, result) m
  | Msg.Reply_keeper_items { target; generation; result } ->
      Update_http_work.keeper_items ~now ~target ~generation result m
  | Msg.Reply_candle_ledger result ->
      Update_http_work.candle_ledger ~now result m
  | Msg.Reply_gate_resolution { id; approved; result } ->
      Update_http_work.gate_resolution ~now ~id ~approved result m
  | Msg.Reply_work_mutation { label; attention_id; decision_kind; target_id; keeper; result } ->
      Update_http_work.work_mutation ~now ~label ~attention_id ~decision_kind ~target_id ~keeper result m
  | Msg.Reply_tool_approval { keeper; approval_id; attention_id; decision; result } ->
      Update_http_work.tool_approval ~now ~keeper ~approval_id ~attention_id ~decision result m
  | Msg.Reply_board_feed { filter; result } ->
      Update_http_knowledge.board_feed ~now ~filter result m
  | Msg.Reply_board_thread { post_id; result } ->
      Update_http_knowledge.board_thread ~now ~post_id result m
  | Msg.Reply_board_hearths result ->
      Update_http_knowledge.board_hearths ~now result m
  | Msg.Reply_board_author { post_id; modal_submission_id; result } ->
      Update_board_mutation.author ~now ~post_id ~modal_submission_id result m
  | Msg.Reply_board_comment { post_id; modal_submission_id; result } ->
      Update_board_mutation.comment ~now ~post_id ~modal_submission_id result m
  | Msg.Reply_board_vote { post_id; result } ->
      Update_board_mutation.vote ~now ~post_id result m
  | Msg.Reply_board_delete { post_id; modal_submission_id; result } ->
      Update_board_mutation.delete_post ~now ~post_id ~modal_submission_id result m
  | Msg.Reply_wiki_index result ->
      Update_http_knowledge.wiki_index ~now result m
  | Msg.Reply_wiki_page { page; result } ->
      Update_http_knowledge.wiki_page ~now ~page result m
  | Msg.Reply_wiki_log result ->
      Update_http_knowledge.wiki_log ~now result m
  | Msg.Reply_wiki_search result ->
      Update_http_knowledge.wiki_search ~now result m
  | Msg.Reply_wiki_lint result ->
      Update_http_knowledge.wiki_lint ~now result m
  | Msg.Reply_wiki_save { modal_submission_id; save; result } ->
      Update_reply_editor.wiki ~now ~modal_submission_id ~save result m
  | Msg.Reply_artifacts { generation; result } ->
      Update_http_knowledge.artifacts ~now ~generation result m
  | Msg.Reply_artifact_detail { id; requested_at; result } ->
      Update_http_knowledge.artifact_detail ~now ~id ~requested_at result m
  | Msg.Reply_artifact_checks result ->
      Update_http_knowledge.artifact_checks ~now result m
  | Msg.Reply_artifact_check { id = _; result } ->
      Update_http_knowledge.artifact_check ~now result m
  | Msg.Reply_artifact_share { id; result } ->
      Update_http_knowledge.artifact_share ~now ~id result m
  | Msg.Reply_world_memory result ->
      Update_http_knowledge.world_memory ~now result m
  | Msg.Reply_memory_diff { keeper; window; result } ->
      Update_http_knowledge.memory_diff ~now ~keeper ~window result m
  | Msg.Reply_keeper_memory_os_internals { keeper; result } ->
      Update_http_knowledge.keeper_memory_os_internals ~now ~keeper result m
  | Msg.Reply_keeper_memory_facts { keeper; result } ->
      Update_http_knowledge.keeper_memory_facts ~now ~keeper result m
  | Msg.Reply_keeper_memory_activity { keeper; result } ->
      Update_http_knowledge.keeper_memory_activity ~now ~keeper result m
  | Msg.Reply_keeper_memory_health result ->
      Update_http_knowledge.keeper_memory_health ~now result m
  | Msg.Reply_memory_act { keeper; submission_id; result } ->
      Update_http_knowledge.memory_act ~now ~keeper ~submission_id result m
  | Msg.Reply_keeper_context_turn_records { keeper; result } ->
      Update_http_keeper_context.keeper_context_turn_records ~now ~keeper result m
  | Msg.Reply_keeper_provider_input { keeper; turn_ref; result } ->
      Update_http_keeper_context.keeper_provider_input ~now ~keeper ~turn_ref result m
  | Msg.Reply_keeper_provider_input_part { keeper; turn_ref; part; result } ->
      Update_http_keeper_context.keeper_provider_input_part ~now ~keeper ~turn_ref ~part result m
  | Msg.Reply_keeper_cache_outcome { keeper; turn_ref; result } ->
      Update_http_keeper_context.keeper_cache_outcome ~now ~keeper ~turn_ref result m
  | Msg.Reply_keeper_next_request { keeper; result } ->
      Update_http_keeper_context.keeper_next_request ~now ~keeper result m
  | Msg.Reply_keeper_prompt_captures { keeper; generation; result } ->
      Update_http_keeper_context.keeper_prompt_captures ~now ~keeper ~generation result m
  | Msg.Reply_keeper_prompt_capture { keeper; turn_ref; generation; result } ->
      Update_http_keeper_context.keeper_prompt_capture ~now ~keeper ~generation ~turn_ref result m
  | Msg.Reply_keeper_prompt_diff { keeper; from_ref; to_ref; generation; result } ->
      Update_http_keeper_context.keeper_prompt_diff ~now ~keeper ~generation ~from_ref ~to_ref result m
  | Msg.Reply_keeper_turn_transcript { keeper; turn_ref; result } ->
      Update_http_keeper_context.keeper_turn_transcript ~now ~keeper ~turn_ref result m
  | Msg.Reply_keeper_tool_stats { keeper; result } ->
      Update_http_keeper_context.keeper_tool_stats ~now ~keeper result m
  | Msg.Reply_keeper_tool_calls { keeper; turn_ref; result } ->
      Update_http_keeper_context.keeper_tool_calls ~now ~keeper ~turn_ref result m
  | Msg.Reply_keeper_turn_flow { generation; keeper; turn_ref; result } ->
      Update_http_keeper_context.keeper_turn_flow ~now ~generation ~keeper ~turn_ref result m
  | Msg.Reply_causal_waterfall { keeper; turn_ref; generation; result } ->
      Update_http_keeper_context.keeper_causal_waterfall ~now ~keeper ~turn_ref
        ~generation result m
  | Msg.Reply_keeper_checkpoints { keeper; result } ->
      Update_http_keeper_context.keeper_checkpoints ~now ~keeper result m
  | Msg.Reply_keeper_checkpoint_purge { keeper; result } ->
      Update_reply_keeper.checkpoint_purge ~now ~keeper result m
  | Msg.Reply_keeper_checkpoint_delete { keeper; result } ->
      Update_reply_keeper.checkpoint_delete ~now ~keeper result m
  | Msg.Reply_keeper_operator_note_loaded { keeper; modal_prefill_id; requested_at; result } ->
      Update_http_keeper_context.keeper_operator_note_loaded ~now ~keeper ~modal_prefill_id ~requested_at result m
  | Msg.Reply_keeper_operator_note_saved { keeper; modal_submission_id; result } ->
      Update_http_keeper_context.keeper_operator_note_saved ~now ~keeper ~modal_submission_id result m
  | Msg.Reply_keeper_run_next { keeper; result; request_id = _ } ->
      Update_http_fleet.keeper_run_next ~now ~keeper result m
  | Msg.Reply_keeper_tool_result { keeper; execution_id; result } ->
      Update_http_keeper_context.keeper_tool_result ~now ~keeper ~execution_id result m
  | Msg.Reply_runtime_accounts result ->
      Update_http_runtime.runtime_accounts ~now result m
  | Msg.Reply_keeper_costs result ->
      Update_http_runtime.keeper_costs ~now result m
  | Msg.Reply_efficiency result ->
      Update_http_runtime.efficiency ~now result m
  | Msg.Reply_models_metrics result ->
      Update_http_runtime.models_metrics ~now result m
  | Msg.Reply_runtime_metrics result ->
      Update_http_runtime.runtime_metrics ~now result m
  | Msg.Reply_runtime_resolved result ->
      Update_http_runtime.runtime_resolved ~now result m
  | Msg.Reply_reliability_scorecard result ->
      Update_http_runtime.reliability_scorecard ~now result m
  | Msg.Reply_model_settings (generation, result) ->
      Update_models.arrived ~now ~generation result m
  | Msg.Reply_models result -> Update_models.answered ~now result m
  | Msg.Reply_model_connections result -> Update_models.connections ~now result m
  | Msg.Reply_model_key_settings { attempt; before; result } ->
      Update_models.key_settings ~now ~attempt ~before result m
  | Msg.Reply_model_account_key { attempt; revision; result } ->
      Update_models.key_replaced ~now ~revision ~attempt result m
  | Msg.Reply_model_login_input { attempt; login; sequence; result } ->
      Update_models.login_took ~attempt ~login ~sequence result m
  | Msg.Reply_model_login_stop { attempt; result } ->
      Update_models.login_stopped ~now ~attempt result m
  | Msg.Reply_model_login_state { attempt; login; result } ->
      Update_models.login_known ~now ~attempt ~login result m
  | Msg.Reply_model_login_removal { attempt; result } ->
      Update_models.login_removed ~now ~attempt result m
  | Msg.Reply_model_listing { request; result } ->
      Update_models.listed ~now ~request result m
  | Msg.Reply_setup_inventory result ->
      Update_http_account.setup_inventory ~now result m
  | Msg.Reply_setup_login_receipt { origin; result } ->
      Update_http_account.setup_login_receipt ~now ~origin result m
  | Msg.Reply_setup_login_interrupted { attempt; login_id; error } ->
      Update_http_account.setup_login_interrupted ~now ~attempt ~login_id ~error m
  | Msg.Reply_exact_lane_runs result ->
      Update_http_runtime.exact_lane_runs ~now result m
  | Msg.Reply_patchbay_runs result ->
      Update_http_runtime.patchbay_runs ~now result m
  | Msg.Reply_tool_series { query; started_at; result } ->
      Update_http_runtime.tool_series ~now ~query ~started_at result m
  | Msg.Reply_tools_dashboard { keeper; started_at; result } ->
      Update_http_runtime.tools_dashboard ~now ~keeper ~started_at result m
  | Msg.Reply_skills result ->
      Update_http_runtime.skills ~now result m
  | Msg.Reply_binding_change { modal_submission_id; result } ->
      Update_action_ack.binding_change ~now ~modal_submission_id result m
  | Msg.Reply_connectors { generation; result } ->
      if Int.equal generation m.runtime.connector_generation then
        Update_http_lanes.connectors ~now result m
      else m, []
  | Msg.Reply_browser_lane result ->
      Update_http_lanes.browser_lane ~now result m
  | Msg.Reply_browser_tabs { client_id; generation; result } ->
      Update_http_lanes.browser_tabs ~now ~client_id ~generation result m
  | Msg.Reply_lane_addons result ->
      Update_http_lanes.lane_addons ~now result m
  | Msg.Reply_addon_history result ->
      Update_http_lanes.addon_history ~now result m
  | Msg.Reply_addon_impact { target; started_at; result } ->
      Update_http_lanes.addon_impact ~now ~target ~started_at result m
  | Msg.Reply_addon_logs { target; started_at; result } ->
      Update_http_lanes.addon_logs ~now ~target ~started_at result m
  | Msg.Reply_study { generation; result } ->
      Study_window.receive ~now ~generation result m
  | Msg.Reply_lane_addon_asks result ->
      Update_http_lanes.lane_addon_asks ~now result m
  | Msg.Reply_lane_addon_ask_answer { declaration_id; ask_id; result } ->
      Update_http_lanes.lane_addon_ask_answer ~now ~declaration_id ~ask_id result m
  | Msg.Reply_keeper_purge { keeper; submission_id; result } ->
      Update_reply_keeper.purge ~now ~keeper ~submission_id result m
  | Msg.Reply_mcp_clients result ->
      Update_http_runtime.mcp_clients ~now result m
  | Msg.Reply_sandbox_probe result -> Update_http_infra.sandbox_probe ~now result m
  | Msg.Reply_sandboxes result ->
      Update_http_infra.sandboxes ~now result m
  | Msg.Reply_keeper_sandbox { keeper; result } ->
      Update_http_infra.keeper_sandbox ~now ~keeper result m
  | Msg.Reply_repo_add { modal_submission_id; result } ->
      Update_action_ack.repo_add ~now ~modal_submission_id result m
  | Msg.Reply_repositories result ->
      Update_http_infra.repositories ~now result m
  | Msg.Reply_repository_detail { repo_id; result } ->
      Update_http_infra.repository_detail ~now ~repo_id result m
  | Msg.Reply_repository_activity { repo_id; result } ->
      Update_http_infra.repository_activity ~now ~repo_id result m
  | Msg.Reply_system_logs { level; result } ->
      Update_http_infra.system_logs ~now ~level result m
  | Msg.Reply_tui_preferences { generation; result } ->
      Update_http_settings.tui_preferences ~now ~generation result m
  | Msg.Reply_tui_preference { submission; result } ->
      Update_http_settings.tui_preference ~now ~submission result m
  | Msg.Reply_config_schema { target; meta; result } ->
      Update_http_settings.config_schema ~now ~target ~meta result m
  | Msg.Reply_config_patch { submission; result } ->
      Update_http_settings.config_patch ~now ~submission result m
  | Msg.Reply_board_recipients { modal_submission_id; result } ->
      Update_board_mutation.recipients ~now ~modal_submission_id result m
  | Msg.Reply_board_direct { modal_submission_id; result } ->
      Update_board_mutation.direct ~now ~modal_submission_id result m
  | Msg.Reply_board_create { modal_submission_id; result } ->
      Update_action_ack.board_create ~now ~modal_submission_id result m
  | Msg.Reply_goal_measure { modal_submission_id; target; result } ->
      Update_action_ack.goal_measure ~now ~modal_submission_id ~target result m
  | Msg.Reply_task_create { modal_submission_id; result } ->
      Update_action_ack.task_create ~now ~modal_submission_id result m
  | Msg.Reply_keeper_group_create { modal_submission_id; group_id; result } ->
      Update_action_ack.keeper_group_create ~now ~modal_submission_id ~group_id result m
  | Msg.Reply_action_ack { label; ack_scope; for_modal; result } ->
      Update_action_ack.apply ~now ~label ~ack_scope ~for_modal result m
  | Msg.Reply_task_transition { modal_submission_id; task_id; result } ->
      Update_action_ack.task_transition ~now ~modal_submission_id ~task_id result m
  | Msg.Reply_goal_upsert { modal_submission_id; id; result } ->
      Update_action_ack.goal_upsert ~now ~modal_submission_id ~id result m
  (* --- Wave 3 Replies --- *)
  | Msg.Reply_harness_overrule { notes_hash; verdict; modal_submission_id; result } ->
      Update_action_ack.harness_overrule ~now ~notes_hash ~verdict ~modal_submission_id result m
  | Msg.Reply_harness_correction { notes_hash; submission_id; result } ->
      Update_action_ack.harness_correction_read ~now ~notes_hash ~submission_id result m
  | Msg.Reply_harness_health_started since_ns ->
      Update_http_work.harness_health_started since_ns m
  | Msg.Reply_harness_health result ->
      Update_http_work.harness_health ~now result m
  | Msg.Reply_verification_evidence { verification_id; result } ->
      Update_http_work.verification_evidence ~now ~verification_id result m
  | Msg.Reply_verification_summary result ->
      Update_http_work.verification_summary ~now result m
  | Msg.Reply_verification_rocq { generation; result } ->
      Update_http_work.verification_rocq ~now ~generation result m
  | Msg.Reply_activity_events result ->
      Update_http_infra.activity_events ~now result m
  | Msg.Reply_keeper_runtime_trace { keeper; result } ->
      Update_http_infra.keeper_runtime_trace ~now ~keeper result m
  | Msg.Reply_keeper_metrics { keeper; result } ->
      Update_http_keeper_context.keeper_metrics ~now ~keeper result m
  | Msg.Reply_keeper_sandbox_logs { keeper; result } ->
      Update_http_keeper_context.keeper_sandbox_logs ~now ~keeper result m
  | Msg.Reply_workspace_children { scope; dir; result } ->
      Update_http_infra.workspace_children ~now ~scope ~dir result m
  | Msg.Reply_workspace_files { scope; result } ->
      Update_http_infra.workspace_files ~now ~scope result m
  | Msg.Reply_workspace_search { scope; query; generation; result } ->
      Update_http_infra.workspace_search ~now ~scope ~query ~generation result m
  | Msg.Reply_global_search { scope; query; generation; result } -> (
      match result with
      | Ok res ->
          let global_search, applied =
            Global_search_store.apply_reply ~generation ~scope ~query
              (Global_search_store.Settled_ok res) m.global_search
          in
          if not applied then (m, [])
          else (Palette_search.reconcile_selection { m with global_search }, [])
      | Error err ->
          let outcome =
            Global_search_store.Settled_error
              {
                message = Msg.http_error_reason err;
                retryable = Msg.http_error_retryable err;
              }
          in
          let global_search, applied =
            Global_search_store.apply_reply ~generation ~scope ~query outcome
              m.global_search
          in
          if not applied then
            Update_reply_failure.stale_err_reply ~now
              ~source:Masc_tui_core.Health.Source_client_http
              ~ko:"통합 검색" ~en:"Global search" err m
          else
            Update_reply_failure.err_reply ~now
              ~source:Masc_tui_core.Health.Source_client_http
              ~ko:"통합 검색" ~en:"Global search"
              ~fail:(fun m ->
                Palette_search.reconcile_selection { m with global_search })
              err m)
  | Msg.Reply_workspace_file { scope; path; result } ->
      Update_http_infra.workspace_file ~now ~scope ~path result m
  | Msg.Reply_git_branches { scope; result } ->
      Update_http_infra.git_branches ~now ~scope result m
  | Msg.Reply_git_worktrees { scope; result } ->
      Update_http_infra.git_worktrees ~now ~scope result m
  | Msg.Reply_git_status { scope; result } ->
      Update_http_infra.git_status ~now ~scope result m
  | Msg.Reply_git_blame { scope; path; result } ->
      Update_http_infra.git_blame ~now ~scope ~path result m
  | Msg.Reply_lsp_question { attempt; result } ->
      Update_http_infra.lsp_question ~now ~attempt result m
  | Msg.Reply_git_log { scope; path; result } ->
      Update_http_infra.git_log ~now ~scope ~path result m
  | Msg.Reply_git_diff { scope; path; result } ->
      Update_http_infra.git_diff ~now ~scope ~path result m
  | Msg.Reply_memory_health_keeper { keeper; result } ->
      Update_http_memory.memory_health_keeper ~now ~keeper result m
  | Msg.Reply_workspace_memory_ledger result ->
      Update_http_memory.workspace_memory_ledger ~now result m
  | Msg.Reply_workspace_memory_context result ->
      Update_http_memory.workspace_memory_context ~now result m
  | Msg.Reply_keeper_memory_journal { keeper; result } ->
      Update_http_memory.keeper_memory_journal ~now ~keeper result m
  | Msg.Reply_oauth_providers result ->
      Update_http_identity.oauth_providers ~now result m
  | Msg.Reply_oauth_attached_tools { keeper; result } ->
      Update_http_identity.oauth_attached_tools ~now ~keeper result m
  | Msg.Reply_oauth_attempt_status { keeper; provider; attempt_id; result } ->
      Update_http_identity.oauth_attempt_status ~now ~keeper ~provider ~attempt_id result m
  | Msg.Reply_oauth_mutation { keeper; label; result } ->
      Update_http_identity.oauth_mutation ~now ~keeper ~label result m
  | Msg.Reply_oauth_login { keeper; result } ->
      Update_http_identity.oauth_login ~now ~keeper result m
  | Msg.Reply_personal_memory { keeper; generation; answer } ->
      Update_http_memory.personal_memory ~now ~keeper ~generation ~answer m
  | Msg.Reply_personal_memory_retraction { request; answer } ->
      Update_http_memory.personal_memory_retraction ~now ~request ~answer m
  | Msg.Reply_github_identity { keeper; result } ->
      Update_http_identity.github_identity ~now ~keeper result m
  | Msg.Reply_github_token_save { keeper; result } ->
      Update_http_identity.github_token_save ~now ~keeper result m
  | Msg.Reply_addon_package_catalog result ->
      Update_http_lanes.addon_package_catalog ~now result m
  | Msg.Reply_addon_package_preview { manifest_path; result } ->
      Update_http_lanes.addon_package_preview ~now ~manifest_path result m
  | Msg.Reply_connector_names { connector; scope; result } ->
      Update_http_lanes.connector_names ~now ~connector ~scope result m
  | Msg.Reply_gate_snapshot result ->
      Update_http_work.gate_snapshot ~now result m
  | Msg.Reply_tool_approval_modes result ->
      Update_http_work.tool_approval_modes ~now result m
  | Msg.Reply_late_approval_attempts result ->
      Update_http_work.late_approval_attempts ~now result m
  | Msg.Reply_gate_tool_events result ->
      Update_http_runtime.gate_tool_events ~now result m
  | Msg.Reply_tool_quality result ->
      Update_http_runtime.tool_quality ~now result m
  | Msg.Reply_keeper_board_attention_status { keeper; result } ->
      Update_http_keeper_context.keeper_board_attention_status ~now ~keeper result m
  | Msg.Reply_keeper_git_checkouts { keeper; generation; result } ->
      Update_http_keeper_context.keeper_git_checkouts ~now ~keeper ~generation
        result m
  | Msg.Reply_keeper_git_changes { keeper; folder; generation; result } ->
      Update_http_keeper_context.keeper_git_changes ~now ~keeper ~folder
        ~generation result m
  | Msg.Reply_keeper_waiting_inventory { keeper; result } ->
      Update_http_keeper_context.keeper_waiting_inventory ~now ~keeper result m
  | Msg.Reply_mcp_tools_list result ->
      Update_http_runtime.mcp_tools_list ~now result m
  | Msg.Reply_mcp_tools_call { rpc_id; tool_name; result } ->
      Update_http_runtime.mcp_tools_call ~now ~rpc_id ~tool_name result m
  | Msg.Reply_gate_mutation { label; reread; result } ->
      Update_http_work.gate_mutation ~now ~label ~reread result m
  | Msg.Reply_skill_editor_sources result ->
      Update_http_settings.skill_editor_sources ~now result m
  | Msg.Reply_skill_editor_loaded { reference; reference_json; result } ->
      Update_reply_skill_read.source ~now ~reference ~reference_json result m
  | Msg.Reply_skill_editor_preview { reference; reference_json; result } ->
      Update_reply_skill_read.preview ~now ~reference ~reference_json result m
  | Msg.Reply_skill_editor_preview_new { preview_id; result } ->
      Update_reply_skill_read.new_preview ~now ~preview_id result m
  | Msg.Reply_skill_editor_outcome { modal_submission_id; action; reference; result } ->
      Update_reply_editor.skill ~now ~modal_submission_id ~action ~reference result m
  | Msg.Reply_skills_refreshed result ->
      Update_http_settings.skills_refreshed ~now result m
  | Msg.Reply_async_requests result ->
      Update_http_settings.async_requests ~now result m
  | Msg.Reply_prompts result ->
      Update_http_settings.prompts ~now result m
  | Msg.Reply_prompt_override { modal_submission_id; write; result } ->
      Update_reply_editor.prompt ~now ~modal_submission_id ~write result m
  | Msg.Reply_presets result ->
      Update_http_settings.presets ~now result m
  | Msg.Reply_preset_detail { name; result } ->
      Update_http_settings.preset_detail ~now ~name result m
  | Msg.Reply_preset_restore { name; result } ->
      Update_http_settings.preset_restore ~now ~name result m
  | Msg.Reply_preset_mutation { submission_id; label; result } ->
      Update_reply_runtime.preset ~now ~submission_id ~label result m
  | Msg.Reply_exact_lane_run_detail { run_id; result } ->
      Update_http_runtime.exact_lane_run_detail ~now ~run_id result m
  | Msg.Reply_goal_transition { goal_id; modal_submission_id; result } ->
      Update_action_ack.goal_transition ~now ~goal_id ~modal_submission_id result m
  | Msg.Reply_goal_confirmation_sent { goal_id; submission_id; result } ->
      Update_http_work.goal_confirmation_sent ~now ~goal_id ~submission_id result m
  | Msg.Reply_goal_confirmation { goal_id; read_id; result } ->
      Update_http_goal.goal_confirmation ~now ~goal_id ~read_id result m
  | Msg.Reply_lane_addon_declaration { source_path; read_id; result } ->
      Update_http_lanes.lane_addon_declaration ~now ~read_id ~source_path result m
  | Msg.Reply_lane_addon_declaration_saved { file_name; submission_id; result } ->
      Update_reply_runtime.declaration ~now ~submission_id ~file_name result m
  | Msg.Reply_lane_addon_action_receipt { instance_id; request_id; submission_id; operation; result } ->
      Update_reply_runtime.addon_action ~now ~instance_id ~request_id ~submission_id ~operation result m
  | Msg.Reply_lane_addon_slice result ->
      Update_http_lanes.lane_addon_slice ~now result m
  | Msg.Reply_lane_addon_mutation { submission_id; result } ->
      Update_http_lanes.lane_addon_mutation ~now ~submission_id result m
  | Msg.Reply_lane_addon_operator { instance_id; mode_label; result } ->
      Update_http_lanes.lane_addon_operator ~now ~instance_id ~mode_label result m
  | Msg.Reply_browser_scene { client_id; tab_id; result } ->
      Update_http_lanes.browser_scene ~now ~client_id ~tab_id result m
  | Msg.Reply_browser_screenshot { client_id; tab_id; result } ->
      Update_http_lanes.browser_screenshot ~now ~client_id ~tab_id result m
  | Msg.Reply_browser_op_receipt { request; modal_submission_id; result } ->
      Update_reply_runtime.browser ~now ~modal_submission_id ~request result m
