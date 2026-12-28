open Masc_tui_core
open Masc_tui_protocol

type get_request =
  | Get_health
  | Get_auth_whoami
  | Get_auth_provider_accounts of int
  | Get_auth_integrations of int
  | Get_auth_keepers
  | Get_auth_keeper_conversation of {
      keeper_id : string;
      conversation_id : string option;
    }
  | Get_dashboard_shell
  | Get_keepers_roster
  | Get_keeper_row of { keeper : string; observer_instance_id : string }
  | Get_keeper_turns
  | Get_keeper_turn_records of { keeper : string; limit : int }
  | Get_chat_history of {
      keeper : string;
      limit : int option;
      cursor : string option;
    }
  | Get_chat_queue of { keeper : string }
  | Get_chat_status of { keeper : string; operation_id : string }
  | Get_chat_operation_events of {
      keeper : string;
      operation_id : string;
      from : Wire_chat_journal.from;
    }
  | Get_planning
  | Get_verifications of {
      view : [ `Pending | `All ];
      generation : int;
      limit : int;
      offset : int;
    }
  | Get_schedules of { cursor : string option }
  | Get_schedule_page of Wire_schedules.schedule_page_query
  | Get_schedule_history of Wire_schedules.schedule_history_query
  | Get_asks of { keeper : string option; include_resolved : bool }
  | Get_tool_approvals
  | Get_gate_pending
  | Get_shop_receipts of { target : Wire_wardrobe.target; generation : int; before_seq : int option }
  | Get_memory_scene of Wire_wardrobe.scene_request
  | Get_memory_scene_image of Wire_wardrobe.scene_request * string
  | Get_machine_screen of Wire_machine_stream.subscription
  | Get_keeper_items of { target : Wire_wardrobe.target; generation : int }
  | Get_candle_ledger of { limit : int option }
  | Get_board_feed of { filter : Wire_board.Feed_filter.t }
  | Get_board_hearths
  | Get_board_thread of { post_id : string }
  | Get_wiki_index
  | Get_wiki_page of { page : string }
  | Get_wiki_log of { limit : int }
  | Get_wiki_search of { query : string; limit : int }
  | Get_wiki_lint
  | Get_artifacts of { generation : int }
  | Get_artifact_detail of { id : string; revision : int option }
  | Get_artifact_checks
  | Get_world_memory
  | Get_memory_diff of {
      keeper : string option;
      window : Knowledge_state.memory_diff_window;
    }
  | Get_keeper_memory_os_internals of { keeper : string }
  | Get_keeper_memory_facts of { keeper : string }
  | Get_keeper_memory_activity of { keeper : string; limit : int }
  | Get_keeper_memory_health of { keeper : string option }
  | Get_keeper_context_turn_records of {
      keeper : string;
      limit : int option;
      turn_ref : string option;
    }
  | Get_keeper_provider_input of { keeper : string; turn_ref : string }
  | Get_keeper_provider_input_part of {
      keeper : string;
      turn_ref : string;
      index : int;
    }
  | Get_keeper_cache_outcome of { keeper : string; turn_ref : string }
  | Get_keeper_next_request of { keeper : string }
  | Get_keeper_prompt_captures of { keeper : string; limit : int }
  | Get_keeper_prompt_capture of { keeper : string; turn_ref : string }
  | Get_keeper_prompt_diff of {
      keeper : string;
      from_ref : string;
      to_ref : string;
    }
  | Get_keeper_turn_transcript of { keeper : string; turn_ref : string }
  | Get_keeper_tool_stats of { keeper : string; window_hours : int option }
  | Get_keeper_tool_calls of {
      keeper : string;
      limit : int option;
      execution_ids : string list option;
      turn_ref : string option;
    }
  | Get_keeper_tool_result of {
      keeper : string;
      execution_id : string;
      offset : int option;
      max_bytes : int option;
      source_id : string option;
    }
  | Get_keeper_costs of { window_minutes : int }
  | Get_efficiency
  | Get_models_metrics of { window_minutes : int; bucket_minutes : int }
  | Get_runtime_metrics
  | Get_runtime_resolved
  | Get_model_settings
  | Get_model_connections
  | Get_model_login of { attempt : int; login : string }
  | Get_runtime_accounts
  | Get_setup_inventory
  | Get_setup_login_status of { login_id : string }
  | Get_exact_lane_runs of { limit : int }
  | Get_tool_series of Tool_usage.request
  | Get_tools_catalog of { keeper : string option }
  | Get_skills
  | Get_connectors
  | Get_browser_lane
  | Get_lane_addons
  | Get_addon_history
  | Get_addon_impact of Wire_addon_impact.target
  | Get_addon_logs of Wire_addon_impact.log_target
  | Get_study of Wire_study.request
  | Get_mcp_clients
  | Get_sandboxes
  | Get_keeper_sandbox of { keeper : string }
  | Get_repositories
  | Get_repository_pulls
  | Get_repository_detail of { repo_id : string }
  | Get_repository_activity of { repo_id : string }
  | Get_system_logs of {
      limit : int option;
      level : Wire_infra.log_level option;
    }
  | Get_tui_preferences
  | Get_config_schema of Wire_config.config_target
  | Get_harness_health
  | Get_verification_evidence of { task_id : string; verification_id : string }
  | Get_verification_summary
  | Get_verification_rocq of { generation : int }
  | Get_activity_events
  | Get_keeper_runtime_trace of { keeper : string; limit : int option }
  | Get_keeper_metrics of { keeper : string }
  | Get_keeper_sandbox_logs of { keeper : string; tail : int option }
  | Get_workspace_children of {
      scope : Wire_infra.workspace_scope;
      dir : string;
    }
  | Get_workspace_files of { scope : Wire_infra.workspace_scope }
  | Get_workspace_search of {
      scope : Wire_infra.workspace_scope;
      query : string;
    }
  | Get_workspace_file of {
      scope : Wire_infra.workspace_scope;
      path : string;
    }
  | Get_git_branches of { scope : Wire_infra.workspace_scope }
  | Get_git_worktrees of { scope : Wire_infra.workspace_scope }
  | Get_git_status of { scope : Wire_infra.workspace_scope }
  | Get_git_blame of { scope : Wire_infra.workspace_scope; path : string }
  | Get_lsp_question of Wire_infra.lsp_attempt
  | Get_git_log of { scope : Wire_infra.workspace_scope; path : string }
  | Get_git_diff of { scope : Wire_infra.workspace_scope; path : string }
  | Get_workspace_memory_ledger
  | Get_workspace_memory_context
  | Get_keeper_memory_journal of { keeper : string; limit : int option }
  | Get_oauth_providers
  | Get_oauth_attached_tools of { keeper : string }
  | Get_oauth_attempt_status of {
      keeper : string;
      provider : string;
      attempt_id : string;
    }
  | Get_keeper_personal_memory of { keeper : string; generation : int }
  | Get_github_identity of { keeper : string }
  | Get_addon_package_catalog
  | Get_addon_package_preview of { manifest_path : string }
  | Get_connector_names of { connector : string; scope : Wire_connectors.connector_name_scope }
  | Get_keeper_turn_flow of {
      cursor : string option;
      generation : int;
      keeper : string;
      trace_id : string;
      turn_id : int;
      turn_ref : string;
    }
  | Get_keeper_checkpoints of { keeper : string }
  | Get_keeper_operator_note of {
      keeper : string;
      modal_prefill_id : int option;
    }
  | Get_tool_approval_modes
  | Get_late_approval_attempts
  | Get_tool_quality of { window_hours : int }
  | Get_gate_tool_events of { window_minutes : int option }
  | Get_keeper_waiting_inventory of { keeper : string }
  | Get_keeper_board_attention_status of { keeper : string }
  | Get_skill_editor_sources
  | Get_async_requests
  | Get_prompts
  | Get_presets
  | Get_preset_show of { name : string }
  | Get_exact_lane_run_detail of { run_id : string }
  | Get_goal_confirmation of { goal_id : string; node_id : string }
  | Get_lane_addon_declaration of { source_path : string }
  | Get_lane_addon_action_status of {
      instance_id : string;
      request_id : string;
    }
  | Get_lane_addon_slice of {
      run_id : string option;
      instance_id : string option;
      lane_id : string option;
    }
  | Get_lane_addon_asks of { include_resolved : bool }

type keeper_turn_interrupt_target =
  [ `Turn_token of string | `Operation_id of string ]

type config_submission = {
  patch : Wire_config.patch_request;
  preview_generation : int;
}

type post_request =
  | Post_ask_answer of {
      keeper : string;
      ask_id : string;
      answers : (string * Wire_approvals.ask_response) list;
    }
  | Post_tool_approval of {
      keeper : string;
      tool_call_id : string;
      approval_id : string;
      decision : Wire_approvals.tool_approval_decision;
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_gate_resolution of {
      id : string;
      via : Wire_gate.decision_route;
      approved : bool;
      reason : string option;
    }
  | Post_goal_transition of {
      goal_id : string;
      action : Wire_goals.goal_action;
      note : string option;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_goal_confirmation of {
      goal_id : string;
      proof : Wire_goal_confirmation.proof;
    }
  | Post_verification_verdict of {
      task_id : string;
      verification_id : string;
      verdict : Wire_verification.operator_verdict;
      notes : string option;
    }
  | Post_memory_act of {
      keeper : string;
      act : Wire_world_memory.memory_recovery_act;
    }
  | Post_models of {
      expected_revision : string;
      changes : Wire_models_write.changes;
    }
  | Post_model_account_key of {
      attempt : int;
      account : string;
      key : string;
      revision : string;
    }
  | Post_model_login of {
      attempt : int;
      login : string;
      request : Wire_model_login.request;
    }
  | Post_model_login_removal of { attempt : int; service : string; login : string }
  | Post_model_listing of { account : string }
  | Post_ma_setup_account_key of {
      integration_id : string;
      key : string;
    }
  | Post_setup_account_verify of Account_store.verification_request
  | Post_setup_login_start of {
      attempt : int;
          (** this start's number from {!Runtime_accounts_store.begin_setup_login};
              its stream's messages carry it back *)
      integration_id : string;
      terminal_size : (int * int) option;
    }
  | Post_setup_login_input of {
      login_id : string;
      input : Wire_setup_login.setup_login_input;
    }
  | Post_setup_login_cancel of { login_id : string }
  | Post_keeper_group_create of {
      modal_submission_id : int;
      group : Wire_keeper_group.creation;
    }
  | Post_auth_keeper_create of {
      modal_submission_id : int;
      keeper_id : string;
      instructions : Wire_personal_keepers.Instructions.t option;
    }
  | Post_auth_keeper_assign of {
      keeper_id : string;
      runtime_id : string;
    }
  | Post_auth_keeper_conversation_start of { keeper_id : string }
  | Post_auth_keeper_turn of {
      keeper_id : string;
      message : string;
      expected_conversation_id : string option option;
    }
  | Post_sandbox_probe of [ `All | `Keeper of string | `Ssh_pool of string ]
  | Post_config_patch of config_submission
  | Post_tui_preference of Wire_config.tui_preference_change
  | Post_keeper_turn_interrupt of {
      keeper : string;
      target : keeper_turn_interrupt_target;
    }
  | Post_board_direct of {
      modal_submission_id : int;
      request : Wire_board.Direct.request;
    }
  | Post_board_create of {
      modal_submission_id : int;
      title : string;
      body : string;
      hearth : string option;
      attachment_ids : string list;
    }
  | Post_board_comment of {
      modal_submission_id : int;
      post_id : string;
      content : string;
      parent_id : string option;
    }
  | Post_board_vote of { post_id : string; direction : [ `Up | `Down ] }
  | Post_board_comment_vote of {
      post_id : string;
      comment_id : string;
      direction : [ `Up | `Down ];
    }
  | Post_artifact_check of {
      expected_workspace : (string * string) option;
      id : string;
      revision : int;
      body_sha256 : string;
      checked : bool;
      expected_change_id : string option;
    }
  | Post_artifact_share of {
      expected_workspace : string * string;
      id : string;
      shared : bool;
      operation_id : string;
      expected_version : int;
      expected_artifact_revision : int;
      expected_artifact_sha256 : string;
    }
  | Post_schedule_create of Wire_schedules.schedule_create_request
  | Post_connector_bind of {
      connector : string;
      target : Wire_connectors.binding_target;
      keeper_name : string;
      stance : Wire_connectors.bind_stance;
    }
  | Post_connector_unbind of {
      connector : string;
      target : Wire_connectors.binding_target;
      keeper_name : string;
    }
  | Post_repo_add of { url : string; branch : string option }
  | Post_task_cancel of {
      task_id : string;
      reason : string option;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_harness_overrule of {
      notes_hash : string;
      verdict : [ `Approve | `Reject ];
      reason : string;
    }
  | Post_browser_tabs of { client_id : string }
  | Post_oauth_login of { keeper : string; provider : string }
  | Post_oauth_identity_refresh of {
      keeper : string;
      provider : string;
      account : string;  (** {!Wire_keeper_oauth.default_account} is sent as no account. *)
    }
  | Post_oauth_identity_switch of {
      keeper : string;
      provider : string;
      enabled : bool;
    }
  | Post_oauth_disconnect of { keeper : string; provider : string; account : string }
  | Post_memory_scene of Wire_wardrobe.scene_request * string
  | Post_keeper_personal_memory_retraction of
      Wire_personal_memory.retraction_request
  | Post_github_token of {
      keeper : string;
      token : string;
      hostname : string option;
    }
  | Post_task_create of {
      modal_submission_id : int;
      title : string;
      priority : int;
      description : string option;
      goal_id : string option;
      completion_contract : string list;
      required_evidence : string list;
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_task_transition of {
      task_id : string;
      action : Wire_tasks.task_transition_action;
      notes : string option;
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_task_link_goal of {
      task_id : string;
      goal_id : string;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_goal_measure of {
      modal_submission_id : int;
      request : Wire_goal_record.request;
    }
  | Post_goal_upsert of {
      id : string option;
      title : string;
      measure : Goal_measure.t option;
      procedure : string;
      priority : int option;
      due_date : string option;
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_board_author of {
      post_id : string;
      modal_submission_id : int;
      version : Wire_board.author_version;
      change : Wire_board.author_change;
    }
  | Post_board_pin of {
      post_id : string;
      pinned : bool;
    }
  | Post_board_delete of { post_id : string; modal_submission_id : int }
  | Post_keeper_lifecycle of {
      keeper : string;
      op : Wire_keeper_lifecycle.keeper_lifecycle_op;
      expected_workspace : (string * string) option;
      req_seq : int;
      modal_submission_id : int option;
    }
  | Post_keeper_purge of {
      keeper : string;
      expected_workspace : string * string;
    }
  | Post_lane_addon_attach of {
      manifest_path : string;
      expected_execution_revision : string option;
      run_id : string;
      binding : Yojson.Safe.t;
      from_modal : bool;
    }
  | Post_lane_addon_detach of Nav.addon_removal
  | Post_lane_addon_action of {
      instance_id : string;
      expected_incarnation : string;
      request_id : string;
      action : Yojson.Safe.t;
    }
  | Post_lane_addon_ask_answer of {
      declaration_id : string;
      ask_id : string;
      answers : (string * Wire_approvals.ask_response) list;
    }
  | Post_keeper_control_lifecycle of {
      keeper : string;
      action : [ `Boot | `Up | `Shutdown | `Reset ];
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_keeper_clear of {
      keeper : string;
      reason : string;
      preserve_system_prompt : bool;
    }
  | Post_keeper_directive of {
      keeper : string;
      directive : Wire_keeper_control.keeper_directive;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_keeper_checkpoints of {
      keeper : string;
      action : [ `Preview_purge | `Apply_purge | `Delete_history of string list ];
    }
  | Post_discord_reply of { request : Wire_discord_reply.request; workspace : Wire_common.expected_workspace }
  | Post_keeper_operator_note of {
      keeper : string;
      text : string;
      modal_submission_id : int option;
    }
  | Post_keeper_run_next of {
      keeper : string;
      request_id : string;
      interrupt_token : string option;
    }
  | Post_gate_resolution_policy of {
      id : string;
      approved : bool;
      reason : string option;
      remember_rule : bool;
      rule_expires_at : float option;
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_gate_mode of { external_lane : bool; mode : Wire_gate.gate_mode }
  | Post_gate_rule_delete of { id : string }
  | Post_gate_retry of {
      meta : Wire_gate.gate_retry_meta;
      expected_workspace : Wire_common.expected_workspace option;
    }
  | Post_keeper_tool_approval_mode of {
      keeper : string;
      mode : Wire_gate.keeper_tool_approval_mode;
    }
  | Post_hitl_ack_uncertain of { keeper : string; consume_id : string }
  | Post_hitl_late_approval_restore
  | Post_mcp_tools_list of { rpc_id : int }
  | Post_mcp_tools_call of {
      rpc_id : int;
      tool_name : string;
      arguments : Yojson.Safe.t;
    }
  | Post_skill_editor_read of {
      reference : string;
      reference_json : Yojson.Safe.t;
    }
  | Post_skill_editor_preview_new of {
      preview_id : int;
      source_id : string;
      package_id : string;
      source_text : string;
    }
  | Post_skill_editor_create of {
      modal_submission_id : int;
      source_id : string;
      package_id : string;
      source_text : string;
    }
  | Post_skill_editor_preview of {
      reference : string;
      reference_json : Yojson.Safe.t;
      source_text : string;
    }
  | Post_skill_editor_save of {
      modal_submission_id : int;
      reference : string;
      reference_json : Yojson.Safe.t;
      source_text : string;
    }
  | Post_skills_refresh
  | Post_prompt_override of {
      key : string;
      value : string option;
      modal_submission_id : int option;
    }
  | Post_preset_save of { name : string; description : string }
  | Post_preset_create of { name : string; description : string }
  | Post_preset_restore of { name : string }
  | Post_preset_delete of { name : string }
  | Post_lane_addon_declaration_save of {
      mode : [ `Create | `Save ];
      file_name : string;
      source_text : string;
      expected_source_revision : string option;
    }
  | Post_lane_addon_observe of { instance_id : string }
  | Post_lane_addon_retain of { instance_id : string }
  | Post_lane_addon_evidence of {
      instance_id : string;
      row_ids : string list;
      keeper_name : string option;
      broadcast : bool;
      request_id : string option;
    }
  | Post_lane_addon_act of {
      instance_id : string;
      expected_incarnation : string;
      request_id : string;
      action : Yojson.Safe.t;
    }
  | Post_lane_addon_operator of {
      instance_id : string;
      expected_incarnation : string;
      mode : Wire_lane_addons.addon_operator_mode;
    }
  | Post_browser_scene of {
      client_id : string;
      tab_id : int;
      view : [ `Content | `Regions ];
    }
  | Post_browser_screenshot of { client_id : string; tab_id : int }
  | Post_browser_command of { arguments : Yojson.Safe.t }
  | Post_browser_interact of {
      client_id : string;
      tab_id : int;
      expected_url : string option;
      action : string;
      selector : string option;
      text : string option;
      x : int option;
      y : int option;
    }

type put_request =
  | Put_wiki_page of { page : string; request : Wire_wiki.wiki_put_request }
  | Put_ma_setup_account_key of {
      provider_account_id : string;
      key : string;
    }

type delete_request =
  | Delete_skill_editor of {
      modal_submission_id : int;
      reference : string;
      reference_json : Yojson.Safe.t;
      confirmed : bool;
    }
  | Delete_ma_setup_account_key of { provider_account_id : string }
  | Delete_auth_keeper_conversation of {
      keeper_id : string;
      conversation_id : string;
    }

type stream_post_request =
  | Stream_keeper_chat of {
      request : Wire_chat_submit.chat_submit_request;
      is_btw : bool;
    }
  | Stream_github_login of { keeper : string }
  | Stream_model_login of { attempt : int; start : Wire_model_login.start }
  | Stream_model_check of { attempt : int; steps : Wire_models.spec list }

type voice_cmd =
  | Start_ptt of { device : string option }
  | Stop_ptt
  | Cancel_ptt
  | Probe_capabilities

type editor_target =
  | Edit_runtime_toml
  | Edit_keeper_toml of string
  | Edit_wiki_page of string

type terminal_program =
  | Music_lane of string  (* live instance selected in Runtime > Addons *)
  | Music_workbench
  | Music_open_file of string
  | Music_import_midi of string  (* path of a Standard MIDI File *)
  | Score_view of { sources : string list; index : int }
      (* alphaTex sources, newest first; [index] counts from 1 *)

type attachment_upload_target =
  | Upload_for_keeper of string
  | Upload_for_board of { upload_id : int }
  | Upload_for_discord_reply of { upload_id : string }
      (* The file of the Discord reply form that waits for this upload. *)

type t =
  | Http_get of { epoch : Epoch.t; req : get_request }
  | Http_post of { epoch : Epoch.t; req : post_request }
  | Http_put of { epoch : Epoch.t; req : put_request }
  | Http_delete of { epoch : Epoch.t; req : delete_request }
  | Http_post_stream of { epoch : Epoch.t; req : stream_post_request }
  | Sync_streams of { epoch : Epoch.t; streams : Subscriptions.stream_id list }
  | Set_bearer_token of string option
  | Reset_bearer_token_to_default
  | Update_workspace_guard of {
      instance_id : string option;
      workspace_sha256 : string option;
    }
  | Voice_cmd of voice_cmd
  | Open_keeper_gift_windows of string
  | Copy_clipboard of string
  | Render_memory_diagram of {
      epoch : Epoch.t;
      request_id : int;
      keeper : string;
      event_identity : string;
      kind : Knowledge_state.memory_diagram_kind;
      mode : Knowledge_state.memory_diagram_mode;
      theme_preset : Masc_tui_core.Theme.preset;
      ko : bool;
      tz_offset_sec : int;
      now_unix : float;
      max_width : int;
      pele_timeout_s : float;
      chart : Masc_tui_ui.Memory_lineage.multi_diagram;
    }
  | Cancel_memory_diagram
  | Hang_up_models
  | Fetch_artifact_and_copy of {
      epoch : Epoch.t;
      id : string;
      revision : int option;
    }
  | Export_artifact of {
      epoch : Epoch.t;
      id : string;
      revision : int option;
      filename_stem : string;
      ext : string;
      content_opt : string option;
      open_after : bool;
    }
  | Upload_attachment_file of {
      epoch : Epoch.t;
      target : attachment_upload_target;
      path : string;
    }
  | Paste_clipboard_image of {
      epoch : Epoch.t;
      target : attachment_upload_target;
    }
  | Fetch_inspector_image of {
      epoch : Epoch.t;
      url : string;
      format_png : bool;
    }
  | Export_attachment of {
      epoch : Epoch.t;
      url : string;
      filename_stem : string;
      ext : string;
      open_after : bool;
    }
  | Play_media of {
      epoch : Epoch.t;
      source : [ `Remote of string * string | `Local of string ];
      mime_type : string option;
      label : string;
    }
  | Stop_media_playback
  | Open_memory_postcard of { keeper : string; memory_id : string }
  | Open_external_url of External_url.t
  | Open_editor_escape_hatch of editor_target
  | Open_terminal_program of terminal_program
  | Start_local_server
  | Restart_tui
  | Quit of Exit_reason.t

let provider_accounts_read (account : Account_store.t) =
  Get_auth_provider_accounts (account.provider_accounts_generation + 1)

let integrations_read (account : Account_store.t) =
  Get_auth_integrations (account.integrations_generation + 1)

let board_feed_posts = 50

let get_request_path = function
  | Get_health -> Wire_common.health_path
  | Get_auth_whoami -> Wire_common.auth_whoami_path
  | Get_auth_provider_accounts _ -> Wire_account.auth_provider_accounts_path
  | Get_auth_integrations _ -> Wire_account.auth_integrations_path
  | Get_auth_keepers -> Wire_personal_keepers.keepers_list_path
  | Get_auth_keeper_conversation { keeper_id; conversation_id } ->
      Wire_personal_keepers.conversation_read_path ~keeper_id ?conversation_id ()
  | Get_dashboard_shell -> Wire_dashboard_shell.dashboard_shell_path
  | Get_keepers_roster -> Wire_keepers_roster.dashboard_keepers_path
  | Get_keeper_row { keeper; _ } ->
      Wire_keepers_roster.dashboard_keeper_row_path ~keeper
  | Get_keeper_turns -> Wire_keeper_turns.keepers_turns_path
  | Get_keeper_turn_records { keeper; limit } ->
      Wire_turn_context_fill.keeper_turn_records_path ~keeper ~limit
  | Get_chat_queue { keeper } -> Wire_chat_operations.chat_queue_path ~keeper ~after:None
  | Get_chat_status { keeper; operation_id } -> Wire_chat_operations.chat_operation_path ~keeper ~operation_id
  | Get_chat_history { keeper; limit; cursor } ->
      Wire_chat_history.keeper_chat_history_page_path ~keeper ?limit ?cursor ()
  | Get_chat_operation_events { keeper; operation_id; from } ->
      Wire_chat_journal.path ~keeper ~operation_id ~from
  | Get_planning -> Wire_planning.planning_path
  | Get_verifications { view; limit; offset; _ } ->
      Wire_verification.verification_requests_path ~view ~limit ~offset
  | Get_schedules { cursor } -> Wire_schedules.schedules_path ?cursor ()
  | Get_schedule_page query -> Wire_schedules.schedule_page_path query
  | Get_schedule_history query -> Wire_schedules.schedule_history_path query
  | Get_asks { keeper; include_resolved } ->
      Wire_approvals.keeper_asks_path ?keeper ~include_resolved ()
  | Get_tool_approvals -> Wire_approvals.keeper_tool_approvals_path
  | Get_gate_pending -> Wire_gate.gate_path
  | Get_shop_receipts { target; before_seq; _ } -> Wire_wardrobe.receipts_path ?before_seq target
  | Get_memory_scene request -> Wire_wardrobe.scene_path request
  | Get_memory_scene_image (request, revision) -> Wire_wardrobe.scene_image_path request revision
  | Get_machine_screen { source; _ } -> Wire_machine_stream.screen_path source
  | Get_keeper_items { target; _ } -> Wire_wardrobe.path target
  | Get_candle_ledger { limit } -> Wire_candle.candle_ledger_path ?limit ()
  | Get_board_feed { filter } ->
      Wire_board.board_list_path filter ~limit:board_feed_posts
  | Get_board_hearths -> Wire_board.board_hearths_path
  | Get_board_thread { post_id } -> Wire_board.board_post_path ~post_id
  | Get_wiki_index -> Wire_wiki.wiki_index_path
  | Get_wiki_page { page } -> Wire_wiki.wiki_page_path ~page
  | Get_wiki_log { limit } -> Wire_wiki.wiki_log_path ~limit
  | Get_wiki_search { query; limit } ->
      Wire_wiki.wiki_search_path ~query ~limit
  | Get_wiki_lint -> Wire_wiki.wiki_lint_path
  | Get_artifacts _ -> Wire_artifacts.published_artifacts_path
  | Get_artifact_detail { id; revision } ->
      Wire_artifacts.published_artifact_detail_path ~id ?revision ()
  | Get_artifact_checks -> Wire_artifacts.published_artifact_checks_read_path
  | Get_world_memory -> Wire_world_memory.world_memory_path
  | Get_memory_diff { keeper; window } ->
      let window, from_rev, to_rev =
        match window with
        | Knowledge_state.Window_24h -> (Some World_memory_graphql_t.Window_24h, None, None)
        | Knowledge_state.Window_7d -> (Some World_memory_graphql_t.Window_7d, None, None)
        | Knowledge_state.Window_30d -> (Some World_memory_graphql_t.Window_30d, None, None)
        | Knowledge_state.Window_revs { from_rev; to_rev } -> (None, Some from_rev, Some to_rev)
      in
      Wire_memory_diff.memory_diff_path ~keeper ~window ~from_rev ~to_rev
  | Get_keeper_memory_os_internals { keeper } ->
      Wire_keeper_memory_journal.keeper_memory_os_internals_path ~keeper
  | Get_keeper_memory_facts { keeper } ->
      Wire_keeper_memory.keeper_memory_facts_path ~keeper
  | Get_keeper_memory_activity { keeper; limit } ->
      Wire_keeper_memory.keeper_memory_activity_path ~keeper ~limit ()
  | Get_keeper_memory_health { keeper } ->
      Wire_keeper_memory_health.keeper_memory_health_path ?keeper ()
  | Get_keeper_context_turn_records { keeper; limit; turn_ref } ->
      Wire_turn_records.keeper_turn_records_path ~keeper ?limit ?turn_ref ()
  | Get_keeper_provider_input { keeper; turn_ref } ->
      Wire_turn_records.keeper_provider_input_path ~keeper ~turn_ref
  | Get_keeper_provider_input_part { keeper; turn_ref; index } ->
      Wire_turn_records.keeper_provider_input_part_path ~keeper ~turn_ref
        ~index
  | Get_keeper_cache_outcome { keeper; turn_ref } ->
      Wire_turn_records.keeper_cache_outcome_path ~keeper ~turn_ref
  | Get_keeper_next_request { keeper } ->
      Wire_turn_forecast.keeper_next_request_path ~keeper
  | Get_keeper_prompt_captures { keeper; limit } ->
      Wire_prompt_capture.keeper_prompt_captures_path ~keeper ~limit
  | Get_keeper_prompt_capture { keeper; turn_ref } ->
      Wire_prompt_capture.keeper_prompt_capture_path ~keeper ~turn_ref
  | Get_keeper_prompt_diff { keeper; from_ref; to_ref } ->
      Wire_prompt_capture.keeper_prompt_diff_path ~keeper ~from_ref ~to_ref
  | Get_keeper_turn_transcript { keeper; turn_ref } ->
      Wire_turn_records.keeper_turn_transcript_path ~keeper ~turn_ref
  | Get_keeper_tool_stats { keeper; window_hours } ->
      Wire_keeper_tool_calls.keeper_tool_stats_path ~keeper ?window_hours ()
  | Get_keeper_tool_calls { keeper; limit; execution_ids; turn_ref = _ } ->
      Wire_keeper_tool_calls.keeper_tool_calls_path ~keeper ?limit ?execution_ids ()
  | Get_keeper_tool_result { keeper; execution_id; offset; max_bytes; source_id } ->
      Wire_keeper_tool_calls.keeper_tool_result_path ~keeper ~execution_id ?offset
        ?max_bytes ?source_id ()
  | Get_keeper_costs { window_minutes } ->
      Wire_keeper_costs.keeper_costs_path ~window_minutes
  | Get_efficiency -> Wire_keeper_efficiency.keeper_efficiency_path
  | Get_models_metrics { window_minutes; bucket_minutes } ->
      Wire_model_metrics.models_metrics_path ~window_minutes ~bucket_minutes
  | Get_runtime_metrics -> Wire_runtime_metrics.runtime_metrics_path
  | Get_runtime_resolved -> Wire_runtime_resolved.runtime_resolved_path
  | Get_model_settings -> Wire_models_read.path
  | Get_model_connections -> Wire_model_connections.path
  | Get_model_login { login; attempt = _ } -> Wire_model_login.state_path ~login
  | Get_runtime_accounts -> Wire_account_usage.runtime_accounts_path
  | Get_setup_inventory -> Wire_setup_inventory.setup_inventory_read_path
  | Get_setup_login_status { login_id } ->
      Wire_setup_login.setup_login_status_path ~login_id
  | Get_exact_lane_runs { limit } -> Wire_lane_runs.exact_lane_runs_path ~limit
  | Get_tool_series query -> Tool_usage.path query
  | Get_tools_catalog { keeper } -> Wire_tool_catalog.dashboard_tools_path ?keeper ()
  | Get_skills -> Wire_skills.skills_path
  | Get_connectors -> Wire_connectors.connectors_path
  | Get_browser_lane -> Wire_browser_lane.browser_lane_path
  | Get_lane_addons -> Wire_lane_addons.lane_addons_path
  | Get_addon_history -> Wire_lane_addons.lane_addon_history_path
  | Get_addon_impact target -> Wire_addon_impact.path target
  | Get_addon_logs target -> Wire_addon_impact.logs_path target
  | Get_study request -> Wire_study.path request.query
  | Get_mcp_clients -> Wire_mcp_clients.mcp_clients_path
  | Get_sandboxes -> Wire_infra.infra_sandboxes_path
  | Get_keeper_sandbox { keeper } ->
      Wire_infra.infra_sandbox_keeper_path ~keeper
  | Get_repositories -> Wire_infra.repositories_read_path
  | Get_repository_pulls -> Wire_infra.repository_pulls_path
  | Get_repository_detail { repo_id } ->
      Wire_infra.repository_detail_path ~repo_id
  | Get_repository_activity { repo_id } ->
      Wire_infra.repository_activity_path ~repo_id
  | Get_system_logs { limit; level } ->
      let level = Option.map Wire_infra.log_level_to_string level in
      Wire_infra.system_logs_path ?limit ?level ()
  | Get_tui_preferences -> Wire_config.tui_preferences_read_path
  | Get_config_schema target -> Wire_config.config_schema_path target
  | Get_harness_health -> Wire_verification.harness_health_path
  | Get_verification_evidence { task_id; verification_id } ->
      Wire_verification.verification_evidence_path ~task_id ~verification_id
  | Get_verification_summary -> Wire_verification.verification_summary_path
  | Get_verification_rocq _ -> Wire_verification.verification_rocq_path
  | Get_activity_events -> Wire_infra.activity_events_path
  | Get_keeper_runtime_trace { keeper; limit } ->
      Wire_infra.keeper_runtime_trace_path ~keeper ?limit ()
  | Get_keeper_metrics { keeper } -> Wire_keeper_metrics.keeper_metrics_path ~keeper
  | Get_keeper_sandbox_logs { keeper; tail } ->
      Wire_keeper_metrics.keeper_sandbox_logs_path ~keeper ?tail ()
  | Get_workspace_children { scope; dir } ->
      Wire_infra.workspace_children_path ~scope ~path:dir ()
  | Get_workspace_files { scope } -> Wire_infra.workspace_files_path ~scope ()
  | Get_workspace_search { scope; query } ->
      Wire_infra.workspace_search_path ~scope ~query ()
  | Get_workspace_file { scope; path } ->
      Wire_infra.workspace_file_path ~scope ~path ()
  | Get_git_branches { scope } -> Wire_infra.git_branches_path ~scope ()
  | Get_git_worktrees { scope } -> Wire_infra.git_worktrees_path ~scope ()
  | Get_git_status { scope } -> Wire_infra.git_status_path ~scope ()
  | Get_git_blame { scope; path } -> Wire_infra.git_blame_path ~scope ~path ()
  | Get_lsp_question attempt -> Wire_infra.lsp_question_path attempt.request
  | Get_git_log { scope; path } -> Wire_infra.git_log_path ~scope ~path ()
  | Get_git_diff { scope; path } -> Wire_infra.git_diff_path ~scope ~path ()
  | Get_workspace_memory_ledger -> Wire_workspace_memory.workspace_memory_ledger_path
  | Get_workspace_memory_context -> Wire_workspace_memory.workspace_memory_context_path
  | Get_keeper_memory_journal { keeper; limit } ->
      Wire_keeper_memory_journal.keeper_memory_journal_path ~keeper ?limit ~activity:true ()
  | Get_oauth_providers -> Wire_keeper_oauth.oauth_providers_path
  | Get_oauth_attached_tools { keeper } ->
      Wire_keeper_oauth.oauth_attached_tools_path ~keeper
  | Get_oauth_attempt_status { keeper; provider; attempt_id } ->
      Wire_keeper_oauth.oauth_attempt_status_path ~keeper ~provider ~attempt_id
  | Get_keeper_personal_memory { keeper; generation = _ } ->
      Wire_personal_memory.path ~keeper
  | Get_github_identity { keeper } ->
      Wire_keeper_oauth.github_identity_path ~keeper
  | Get_addon_package_catalog -> Wire_lane_addon_packages.lane_addon_package_catalog_path ()
  | Get_addon_package_preview { manifest_path } ->
      Wire_lane_addon_packages.lane_addon_package_preview_path ~manifest_path
  | Get_connector_names { connector; scope } ->
      Wire_connectors.connector_names_path ~connector ~scope
  | Get_keeper_turn_flow { keeper; trace_id; turn_id; cursor; _ } ->
      Wire_turn_records.keeper_turn_flow_path ~keeper ~trace_id ~turn_id ?cursor ()
  | Get_keeper_checkpoints { keeper } ->
      Wire_keeper_checkpoints.keeper_checkpoints_read_path ~keeper
  | Get_keeper_operator_note { keeper; _ } ->
      Wire_keeper_control.keeper_operator_note_path ~keeper
  | Get_tool_approval_modes -> Wire_gate.tool_approval_modes_path
  | Get_late_approval_attempts -> Wire_gate.hitl_late_approval_attempts_path
  | Get_tool_quality { window_hours } ->
      Wire_tool_quality.tool_quality_path ~window_hours
  | Get_gate_tool_events { window_minutes } ->
      Wire_gate.gate_tool_events_path ?window_minutes ()
  | Get_keeper_waiting_inventory { keeper } ->
      Wire_keeper_waiting.keeper_waiting_inventory_path ~keeper
  | Get_keeper_board_attention_status { keeper } ->
      Wire_board_attention.keeper_board_attention_status_path ~keeper
  | Get_skill_editor_sources -> Wire_skills.skill_editor_sources_path
  | Get_async_requests -> Wire_async_requests.async_requests_path
  | Get_prompts -> Wire_prompts.prompts_catalog_path
  | Get_presets -> Wire_presets.presets_listing_path
  | Get_preset_show { name } -> Wire_presets.preset_show_path ~name
  | Get_exact_lane_run_detail { run_id } ->
      Wire_lane_runs.exact_lane_run_detail_path ~run_id
  | Get_goal_confirmation { node_id; _ } ->
      Wire_goal_confirmation.read_path ~node_id
  | Get_lane_addon_declaration { source_path } ->
      Wire_lane_addons.lane_addon_declaration_read_path ~source_path
  | Get_lane_addon_action_status { instance_id; request_id } ->
      Wire_lane_addons.lane_addon_action_status_path ~instance_id ~request_id
  | Get_lane_addon_slice { run_id; instance_id; lane_id } ->
      Wire_lane_addons.lane_addon_slice_path ?run_id ?instance_id ?lane_id ()
  | Get_lane_addon_asks { include_resolved } ->
      Wire_lane_addons.lane_addon_asks_path ~include_resolved ()

let post_request_path = function
  | Post_ask_answer _ -> Wire_approvals.keeper_ask_answer_path
  | Post_tool_approval _ -> Wire_approvals.keeper_tool_approval_path
  | Post_gate_resolution { via; _ } -> Wire_gate.decision_path via
  | Post_goal_transition _ -> "/api/v1/tools/masc_goal_transition"
  | Post_goal_confirmation _ | Post_board_author _ | Post_board_direct _ -> "/graphql"
  | Post_verification_verdict _ -> Wire_verification.verification_verdict_path
  | Post_memory_act { keeper; _ } ->
      Wire_world_memory.keeper_memory_act_path ~keeper
  | Post_models { changes; _ } -> Wire_models_write.path changes
  | Post_model_account_key _ -> Wire_setup_inventory.setup_credential_path
  | Post_model_login { login; request; _ } -> Wire_model_login.path ~login request
  | Post_model_login_removal _ -> Wire_model_kept_login.path
  | Post_model_listing _ -> Wire_model_listing.path
  | Post_ma_setup_account_key _ -> Wire_account.setup_accounts_key_path
  | Post_setup_account_verify _ -> Wire_account.setup_accounts_verify_path
  | Post_setup_login_start _ -> Wire_setup_login.setup_login_start_path
  | Post_setup_login_input { login_id; _ } ->
      Wire_setup_login.setup_login_input_path ~login_id
  | Post_setup_login_cancel { login_id } ->
      Wire_setup_login.setup_login_cancel_path ~login_id
  | Post_keeper_group_create _ -> Wire_keeper_group.path
  | Post_auth_keeper_create _ -> Wire_personal_keepers.keepers_path
  | Post_auth_keeper_assign _ -> Wire_personal_keepers.assign_path
  | Post_auth_keeper_conversation_start _ ->
      Wire_personal_keepers.conversation_path
  | Post_auth_keeper_turn _ -> Wire_personal_keepers.turn_path
  | Post_sandbox_probe _ -> Wire_infra.infra_sandboxes_probe_path
  | Post_config_patch _ -> Wire_config.config_patch_path
  | Post_tui_preference _ -> Wire_config.tui_preferences_path
  | Post_keeper_turn_interrupt _ -> Wire_turn_interrupt.keeper_turn_interrupt_path
  | Post_board_create _ -> "/api/v1/tools/masc_board_post"
  | Post_board_comment _ -> Wire_board.board_comment_path
  | Post_board_vote _ -> Wire_board.board_vote_path
  | Post_board_comment_vote _ -> Wire_board.board_comment_vote_path
  | Post_artifact_check _ -> Wire_artifacts.published_artifact_checks_path
  | Post_artifact_share _ -> Wire_artifacts.published_artifact_shares_path
  | Post_schedule_create _ -> "/api/v1/tools/masc_schedule_create"
  | Post_connector_bind { connector; _ } ->
      Wire_connectors.connector_bind_path ~connector
  | Post_connector_unbind { connector; _ } ->
      Wire_connectors.connector_unbind_path ~connector
  | Post_repo_add _ -> Wire_infra.repositories_path
  | Post_task_cancel _ -> "/api/v1/dashboard/tasks/cancel"
  | Post_harness_overrule _ -> "/api/v1/dashboard/harness-label"
  | Post_browser_tabs _ -> Wire_browser_lane.browser_lane_read_path
  | Post_oauth_login { keeper; _ } -> Wire_keeper_oauth.oauth_login_path ~keeper
  | Post_oauth_identity_refresh { keeper; _ } ->
      Wire_keeper_oauth.oauth_identity_refresh_path ~keeper
  | Post_oauth_identity_switch { keeper; _ } ->
      Wire_keeper_oauth.oauth_identity_switch_path ~keeper
  | Post_oauth_disconnect _ -> Wire_keeper_oauth.oauth_disconnect_path
  | Post_memory_scene (request, _) -> Wire_wardrobe.scene_path request
  | Post_keeper_personal_memory_retraction request ->
      Wire_personal_memory.retraction_path ~keeper:request.keeper
  | Post_github_token { keeper; _ } ->
      Wire_keeper_oauth.github_token_path ~keeper
  | Post_task_create _
  | Post_task_transition _
  | Post_goal_measure _
  | Post_goal_upsert _ ->
      Wire_mcp_tools.mcp_rpc_path
  | Post_task_link_goal { task_id; _ } ->
      Wire_tasks.task_link_goal_path ~task_id
  | Post_board_pin _ -> Wire_board.board_pin_path
  | Post_board_delete _ -> Wire_board.board_delete_path
  | Post_keeper_lifecycle { keeper; op; _ } ->
      Wire_keeper_lifecycle.keeper_lifecycle_path ~keeper op
  | Post_keeper_purge _ -> Wire_keeper_lifecycle.keeper_purge_path
  | Post_lane_addon_attach _ -> Wire_lane_addons.lane_addon_attach_path
  | Post_lane_addon_detach (Nav.Detach_worker _) -> Wire_lane_addons.lane_addon_detach_path
  | Post_lane_addon_detach (Nav.Remove_inactive _) -> Wire_lane_addons.lane_addon_declaration_save_path
  | Post_lane_addon_action _ -> Wire_lane_addons.lane_addon_actions_path
  | Post_lane_addon_ask_answer _ -> Wire_lane_addons.lane_addon_ask_answer_path
  | Post_keeper_control_lifecycle { keeper; action; _ } -> (
      match action with
      | `Boot -> Wire_keeper_control.keeper_boot_path ~keeper
      | `Up -> Wire_keeper_control.keeper_up_path ~keeper
      | `Shutdown -> Wire_keeper_control.keeper_shutdown_path ~keeper
      | `Reset -> Wire_keeper_control.keeper_reset_path ~keeper)
  | Post_keeper_clear { keeper; _ } ->
      Wire_keeper_control.keeper_clear_path ~keeper
  | Post_keeper_directive { keeper; _ } ->
      Wire_keeper_control.keeper_directive_path ~keeper
  | Post_keeper_checkpoints { keeper; _ } ->
      Wire_keeper_checkpoints.keeper_checkpoints_path ~keeper
  | Post_discord_reply { request; _ } -> Wire_discord_reply.path request
  | Post_keeper_operator_note { keeper; _ } ->
      Wire_keeper_control.keeper_operator_note_path ~keeper
  | Post_keeper_run_next _ -> Wire_keeper_control.keeper_run_next_path
  | Post_gate_resolution_policy _ -> Wire_gate.gate_resolve_path
  | Post_gate_mode { external_lane = false; _ } -> Wire_gate.gate_mode_path
  | Post_gate_mode { external_lane = true; _ } ->
      Wire_gate.gate_external_mode_path
  | Post_gate_rule_delete _ -> Wire_gate.gate_rules_delete_path
  | Post_gate_retry _ -> Wire_gate.gate_retry_path
  | Post_keeper_tool_approval_mode _ -> Wire_gate.keeper_tool_approval_mode_path
  | Post_hitl_ack_uncertain { consume_id; _ } ->
      Wire_gate.hitl_approval_recover_path ~approval_id:consume_id
  | Post_hitl_late_approval_restore -> Wire_gate.hitl_late_approval_restore_path
  | Post_mcp_tools_list _ | Post_mcp_tools_call _ -> Wire_mcp_tools.mcp_rpc_path
  | Post_skill_editor_read _ -> Wire_skills.skill_editor_read_path
  | Post_skill_editor_preview_new _ -> Wire_skills.skill_editor_preview_new_path
  | Post_skill_editor_create _ -> Wire_skills.skill_editor_create_path
  | Post_skill_editor_preview _ -> Wire_skills.skill_editor_preview_path
  | Post_skill_editor_save _ -> Wire_skills.skill_editor_save_path
  | Post_skills_refresh -> Wire_skills.skills_refresh_path
  | Post_prompt_override _ -> Wire_prompts.prompts_path
  | Post_preset_save _ -> Wire_presets.presets_path
  | Post_preset_create _ -> Wire_presets.preset_create_path
  | Post_preset_restore _ -> Wire_presets.preset_restore_path
  | Post_preset_delete _ -> Wire_presets.preset_delete_path
  | Post_lane_addon_declaration_save _ ->
      Wire_lane_addons.lane_addon_declaration_save_path
  | Post_lane_addon_observe _ -> Wire_lane_addons.lane_addon_observe_path
  | Post_lane_addon_retain _ -> Wire_lane_addons.lane_addon_retain_path
  | Post_lane_addon_evidence _ -> Wire_lane_addons.lane_addon_evidence_path
  | Post_lane_addon_act _ -> Wire_lane_addons.lane_addon_actions_path
  | Post_lane_addon_operator _ -> Wire_lane_addons.lane_addon_operator_path
  | Post_browser_scene _ -> Wire_browser_lane.browser_lane_scene_path
  | Post_browser_screenshot _ -> Wire_browser_lane.browser_lane_screenshot_path
  | Post_browser_command _ -> Wire_browser_lane.browser_lane_command_path
  | Post_browser_interact _ -> Wire_browser_lane.browser_lane_interact_path

let mcp_tool_name_of_post_request = function
  | Post_task_create _ -> Some "masc_add_task"
  | Post_task_transition _ -> Some "masc_transition"
  | Post_goal_measure _ -> Some Wire_goal_record.tool_name
  | Post_goal_upsert _ -> Some "masc_goal_upsert"
  | Post_mcp_tools_call { tool_name; _ } -> Some tool_name
  | Post_skills_refresh
  | Post_skill_editor_read _
  | Post_skill_editor_preview_new _
  | Post_skill_editor_create _
  | Post_skill_editor_preview _
  | Post_skill_editor_save _
  | Post_prompt_override _
  | Post_preset_save _
  | Post_preset_create _
  | Post_preset_restore _
  | Post_preset_delete _
  | Post_hitl_late_approval_restore
  | Post_gate_resolution_policy _
  | Post_gate_mode _
  | Post_gate_rule_delete _
  | Post_gate_retry _
  | Post_keeper_tool_approval_mode _
  | Post_hitl_ack_uncertain _
  | Post_mcp_tools_list _
  | Post_ask_answer _
  | Post_tool_approval _
  | Post_gate_resolution _
  | Post_goal_transition _
  | Post_goal_confirmation _
  | Post_verification_verdict _
  | Post_models _
  | Post_model_account_key _
  | Post_model_login _
  | Post_model_login_removal _
  | Post_model_listing _
  | Post_memory_act _
  | Post_ma_setup_account_key _
  | Post_setup_account_verify _
  | Post_setup_login_start _
  | Post_setup_login_input _
  | Post_setup_login_cancel _
  | Post_keeper_group_create _
  | Post_auth_keeper_create _
  | Post_auth_keeper_assign _
  | Post_auth_keeper_conversation_start _
  | Post_auth_keeper_turn _
  | Post_sandbox_probe _
  | Post_config_patch _
  | Post_tui_preference _
  | Post_keeper_turn_interrupt _
  | Post_board_create _
  | Post_board_comment _
  | Post_board_vote _
  | Post_board_comment_vote _
  | Post_artifact_check _
  | Post_artifact_share _
  | Post_schedule_create _
  | Post_connector_bind _
  | Post_connector_unbind _
  | Post_repo_add _
  | Post_task_cancel _
  | Post_harness_overrule _
  | Post_browser_tabs _
  | Post_oauth_login _
  | Post_oauth_identity_refresh _
  | Post_oauth_identity_switch _
  | Post_oauth_disconnect _
  | Post_memory_scene _
  | Post_keeper_personal_memory_retraction _
  | Post_github_token _
  | Post_task_link_goal _
  | Post_board_direct _
  | Post_board_author _
  | Post_board_pin _
  | Post_board_delete _
  | Post_keeper_lifecycle _
  | Post_keeper_purge _
  | Post_lane_addon_attach _
  | Post_lane_addon_detach _
  | Post_lane_addon_action _
  | Post_keeper_control_lifecycle _
  | Post_keeper_clear _
  | Post_keeper_directive _
  | Post_keeper_checkpoints _
  | Post_discord_reply _
  | Post_keeper_operator_note _
  | Post_keeper_run_next _
  | Post_lane_addon_declaration_save _
  | Post_lane_addon_observe _
  | Post_lane_addon_retain _
  | Post_lane_addon_evidence _
  | Post_lane_addon_act _
  | Post_lane_addon_operator _
  | Post_browser_scene _
  | Post_browser_screenshot _
  | Post_browser_command _
  | Post_browser_interact _
  | Post_lane_addon_ask_answer _ ->
      None

let post_request_body = function
  | Post_ask_answer { keeper; ask_id; answers } ->
      Wire_approvals.encode_ask_answer ~keeper ~ask_id ~answers ()
  | Post_tool_approval
      { keeper; tool_call_id; approval_id; decision; expected_workspace } ->
      Wire_approvals.encode_tool_approval_decision ~keeper ~tool_call_id ~approval_id
        ~decision ?expected_workspace ()
  | Post_gate_resolution { id; approved; reason; via = _ } ->
      Wire_gate.encode_gate_resolution ~id ~approved ~reason
  | Post_goal_transition { goal_id; action; note; expected_workspace } ->
      Wire_goals.encode_goal_transition ~goal_id ~action ~note
        ~expected_workspace
  | Post_goal_confirmation { proof; _ } -> Wire_goal_confirmation.confirm_body proof
  | Post_verification_verdict { task_id; verification_id; verdict; notes } ->
      Wire_verification.encode_verification_verdict ~task_id ~verification_id ~verdict
        ~notes
  | Post_memory_act { act; _ } -> Wire_world_memory.encode_memory_act_request act
  | Post_models { expected_revision; changes } ->
      Wire_models_write.body ~expected_revision changes
  | Post_model_account_key { account; key; revision; attempt = _ } ->
      Wire_setup_inventory.encode_setup_credential ~provider_id:account ~secret:key
        ~source_revision:revision
  | Post_model_login { request; attempt = _; login = _ } -> Wire_model_login.body request
  | Post_model_login_removal { service; login; attempt = _ } ->
      Wire_model_kept_login.body ~service ~login
  | Post_model_listing { account } -> Wire_model_listing.body ~account
  | Post_ma_setup_account_key { integration_id; key } ->
      Wire_account.encode_key_register ~integration_id ~key
  | Post_setup_account_verify { subject; model; effort; thinking; request_id = _ } ->
      Wire_account.encode_account_verify ~provider_account_id:subject.provider_account_id ~model
        ~effort ~thinking
  | Post_setup_login_start { attempt = _; integration_id; terminal_size } ->
      Wire_setup_login.encode_setup_account_login_start ~integration_id ?terminal_size ()
  | Post_setup_login_input { login_id = _; input } ->
      Wire_setup_login.encode_setup_login_input input
  | Post_setup_login_cancel _ -> Wire_account.encode_login_cancel ()
  | Post_keeper_group_create { group; _ } -> Wire_keeper_group.encode group
  | Post_auth_keeper_create { keeper_id; instructions; _ } ->
      Wire_personal_keepers.encode_make_keeper ~keeper_id ~instructions
  | Post_auth_keeper_assign { keeper_id; runtime_id } ->
      Wire_personal_keepers.encode_assign_keeper ~keeper_id ~runtime_id
  | Post_auth_keeper_conversation_start { keeper_id } ->
      Wire_personal_keepers.encode_start_conversation ~keeper_id
  | Post_auth_keeper_turn { keeper_id; message; expected_conversation_id } ->
      Wire_personal_keepers.encode_turn ~keeper_id ~message ~expected_conversation_id
  | Post_sandbox_probe target -> Wire_infra.encode_sandbox_probe_request target
  | Post_config_patch { patch; _ } -> Wire_config.encode_patch_request patch
  | Post_tui_preference change ->
      Wire_config.encode_tui_preference_change change
  | Post_keeper_turn_interrupt { keeper; target } ->
      let target_field =
        match target with
        | `Turn_token tok -> ("interrupt_token", `String tok)
        | `Operation_id op -> ("request_id", `String op)
      in
      `Assoc [ ("name", `String keeper); target_field ]
  | Post_board_direct { request; _ } -> Wire_board.Direct.post_body request
  | Post_board_create { title; body; hearth; attachment_ids; modal_submission_id = _ } ->
      Wire_board.encode_board_create ~title ~body ?hearth ~attachment_ids ()
  | Post_board_comment { post_id; content; parent_id; modal_submission_id = _ } ->
      Wire_board.encode_board_comment ~post_id ~content ?parent_id ()
  | Post_board_vote { post_id; direction } ->
      Wire_board.encode_board_vote ~post_id ~direction
  | Post_board_comment_vote { post_id = _; comment_id; direction } ->
      Wire_board.encode_board_comment_vote ~comment_id ~direction
  | Post_artifact_check
      {
        expected_workspace;
        id;
        revision;
        body_sha256;
        checked;
        expected_change_id;
      } ->
      Wire_artifacts.encode_artifact_check_request ?expected_workspace ~id
        ~revision ~body_sha256 ~checked ~expected_change_id ()
  | Post_artifact_share
      {
        expected_workspace;
        id;
        shared;
        operation_id;
        expected_version;
        expected_artifact_revision;
        expected_artifact_sha256;
      } ->
      Wire_artifacts.encode_artifact_share_request ~expected_workspace ~id
        ~shared ~operation_id ~expected_version ~expected_artifact_revision
        ~expected_artifact_sha256
  | Post_schedule_create req -> Wire_schedules.encode_schedule_create req
  | Post_connector_bind { connector = _; target; keeper_name; stance } ->
      Wire_connectors.encode_connector_bind ~target ~keeper_name ~stance
  | Post_connector_unbind { connector = _; target; keeper_name } ->
      Wire_connectors.encode_connector_unbind ~target ~keeper_name
  | Post_repo_add { url; branch } ->
      let base = [ ("url", `String url) ] in
      let fields =
        match branch with
        | Some b when not (String.equal (String.trim b) "") ->
            base @ [ ("default_branch", `String (String.trim b)) ]
        | Some _ | None -> base
      in
      `Assoc fields
  | Post_task_cancel { task_id; reason; expected_workspace } ->
      Wire_tasks.encode_task_cancel ~task_id ~reason ~expected_workspace
  | Post_harness_overrule { notes_hash; verdict; reason } ->
      let verdict_str =
        match verdict with `Approve -> "approve" | `Reject -> "reject"
      in
      `Assoc
        [
          ("notes_hash", `String notes_hash);
          ("verdict", `String verdict_str);
          ("reason", `String reason);
        ]
  | Post_browser_tabs { client_id } ->
      Wire_browser_lane.encode_browser_tabs_request ~client_id
  | Post_oauth_login { provider; _ } ->
      Wire_keeper_oauth.encode_oauth_provider_body ~provider
        ~account:Wire_keeper_oauth.default_account
  | Post_oauth_identity_refresh { provider; account; _ } ->
      Wire_keeper_oauth.encode_oauth_provider_body ~provider ~account
  | Post_oauth_identity_switch { provider; enabled; _ } ->
      Wire_keeper_oauth.encode_oauth_switch_body ~provider ~enabled
  | Post_oauth_disconnect { keeper; provider; account } ->
      Wire_keeper_oauth.encode_oauth_disconnect_body ~keeper ~provider ~account
  | Post_memory_scene (request, revision) ->
      `Assoc ["revision", `String revision; "expected_workspace", `String request.target.workspace]
  | Post_keeper_personal_memory_retraction request ->
      Wire_personal_memory.retraction_body request
  | Post_github_token { token; hostname; _ } ->
      Wire_keeper_oauth.encode_github_token_body ~token ?hostname ()
  | Post_task_create
      { modal_submission_id = _; title; priority; description; goal_id; completion_contract; required_evidence;
        expected_workspace } ->
      let arguments =
        Wire_tasks.encode_task_create ~title ~priority ?description ?goal_id
          ~completion_contract ~required_evidence ?expected_workspace ()
      in
      Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`String "tui-task-create")
        ~tool_name:"masc_add_task" ~arguments
  | Post_task_transition { task_id; action; notes; expected_workspace } ->
      let arguments =
        Wire_tasks.encode_task_transition ~task_id ~action ?notes
          ?expected_workspace ()
      in
      Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`String "tui-task-transition")
        ~tool_name:"masc_transition" ~arguments
  | Post_task_link_goal { task_id = _; goal_id; expected_workspace } ->
      Wire_tasks.encode_task_link_goal ~goal_id ~expected_workspace
  | Post_goal_measure { request; _ } -> Wire_goal_record.body request
  | Post_goal_upsert
      { id; title; measure; procedure; priority; due_date; expected_workspace }
    ->
      let arguments =
        Wire_goals.encode_goal_upsert ?id ~title ?measure ~procedure ?priority
          ?due_date ?expected_workspace ()
      in
      Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`String "tui-goal-upsert")
        ~tool_name:"masc_goal_upsert" ~arguments
  | Post_board_author { version; change; _ } -> Wire_board.author_body version change
  | Post_board_pin { post_id; pinned } ->
      Wire_board.encode_board_pin ~post_id ~pinned
  | Post_board_delete { post_id; modal_submission_id = _ } ->
      Wire_board.encode_board_delete ~post_id
  | Post_keeper_lifecycle
      {
        keeper = _;
        op;
        expected_workspace;
        req_seq = _;
        modal_submission_id = _;
      } ->
      Wire_keeper_lifecycle.encode_keeper_lifecycle_body ?expected_workspace op
  | Post_keeper_purge { keeper; expected_workspace } ->
      Wire_keeper_lifecycle.encode_keeper_purge ~agent_name:keeper ~expected_workspace
  | Post_lane_addon_attach { manifest_path; expected_execution_revision; run_id; binding; _ } ->
      Wire_lane_addons.encode_lane_addon_attach ~manifest_path ~expected_execution_revision ~run_id ~binding
  | Post_lane_addon_detach (Nav.Detach_worker instance_id) ->
      Wire_lane_addons.encode_lane_addon_detach ~instance_id
  | Post_lane_addon_detach (Nav.Remove_inactive file) -> Wire_addon_detach.remove_body file
  | Post_lane_addon_action
      { instance_id; expected_incarnation; request_id; action } ->
      Wire_lane_addons.encode_lane_addon_action ~instance_id ~expected_incarnation
        ~request_id ~action
  | Post_lane_addon_ask_answer { declaration_id; ask_id; answers } ->
      Wire_lane_addons.encode_lane_addon_ask_answer ~declaration_id ~ask_id
        ~answers ()
  | Post_keeper_control_lifecycle { action = `Up; expected_workspace; _ } ->
      Wire_keeper_control.encode_keeper_up_body ?expected_workspace ()
  | Post_keeper_control_lifecycle { action = `Boot | `Shutdown | `Reset; _ } ->
      `Assoc []
  | Post_keeper_clear { reason; preserve_system_prompt; _ } ->
      Wire_keeper_control.encode_keeper_clear_body ~reason ~preserve_system_prompt
  | Post_keeper_directive { directive; expected_workspace; _ } ->
      Wire_keeper_control.encode_keeper_directive_body ~expected_workspace
        directive
  | Post_keeper_checkpoints { action = `Preview_purge; _ } ->
      Wire_keeper_checkpoints.encode_checkpoint_purge_body ~apply:false
  | Post_keeper_checkpoints { action = `Apply_purge; _ } ->
      Wire_keeper_checkpoints.encode_checkpoint_purge_body ~apply:true
  | Post_keeper_checkpoints { action = `Delete_history snapshot_ids; _ } ->
      Wire_keeper_checkpoints.encode_checkpoint_delete_history_body ~snapshot_ids
  | Post_discord_reply { request; workspace } -> Wire_discord_reply.encode ~workspace request
  | Post_keeper_operator_note { text; _ } ->
      Wire_keeper_control.encode_operator_note_body ~text
  | Post_keeper_run_next { keeper; request_id; interrupt_token } ->
      Wire_keeper_control.encode_keeper_run_next_body ~keeper ~request_id
        ?interrupt_token ()
  | Post_gate_resolution_policy
      { id; approved; reason; remember_rule; rule_expires_at; expected_workspace }
    ->
      Wire_gate.encode_gate_resolution_with_policy ~id ~approved ~reason
        ~remember_rule ?rule_expires_at ?expected_workspace ()
  | Post_gate_mode { mode; _ } -> Wire_gate.encode_gate_mode ~mode
  | Post_gate_rule_delete { id } -> Wire_gate.encode_gate_rule_delete ~id
  | Post_gate_retry { meta; expected_workspace } ->
      Wire_gate.encode_gate_retry ?expected_workspace meta
  | Post_keeper_tool_approval_mode { keeper; mode } ->
      Wire_gate.encode_tool_approval_mode_set ~keeper ~mode
  | Post_hitl_ack_uncertain { keeper; consume_id } ->
      Wire_gate.encode_hitl_ack_uncertain ~keeper_name:keeper ~consume_id
  | Post_hitl_late_approval_restore -> `Assoc []
  | Post_mcp_tools_list { rpc_id } ->
      Wire_mcp_tools.encode_mcp_tools_list_body ~id:rpc_id
  | Post_mcp_tools_call { rpc_id; tool_name; arguments } ->
      Wire_mcp_tools.encode_mcp_tools_call_body ~id:(`Int rpc_id) ~tool_name ~arguments
  | Post_skill_editor_read { reference_json; _ } ->
      Wire_skills.encode_skill_read_body ~reference_json
  | Post_skill_editor_preview_new { source_id; package_id; source_text; _ }
  | Post_skill_editor_create { source_id; package_id; source_text; _ } ->
      Wire_skills.encode_skill_create_body ~source_id ~package_id ~source_text
  | Post_skill_editor_preview { reference_json; source_text; _ }
  | Post_skill_editor_save { reference_json; source_text; _ } ->
      Wire_skills.encode_skill_preview_or_save_body ~reference_json ~source_text
  | Post_skills_refresh -> `Assoc []
  | Post_prompt_override { key; value = Some value; _ } ->
      Wire_prompts.encode_prompt_set ~key ~value
  | Post_prompt_override { key; value = None; _ } ->
      Wire_prompts.encode_prompt_clear ~key
  | Post_preset_save { name; description }
  | Post_preset_create { name; description } ->
      Wire_presets.encode_preset_save ~name ~description
  | Post_preset_restore { name } | Post_preset_delete { name } ->
      Wire_presets.encode_preset_name ~name
  | Post_lane_addon_declaration_save
      { mode; file_name; source_text; expected_source_revision } ->
      Wire_lane_addons.encode_addon_declaration_save ~mode ~file_name ~source_text
        ~expected_source_revision
  | Post_lane_addon_observe { instance_id }
  | Post_lane_addon_retain { instance_id } ->
      Wire_lane_addons.encode_lane_addon_detach ~instance_id
  | Post_lane_addon_evidence
      { instance_id; row_ids; keeper_name; broadcast; request_id } ->
      Wire_lane_addons.encode_addon_evidence ~instance_id ~row_ids ?keeper_name
        ~broadcast ?request_id ()
  | Post_lane_addon_act
      { instance_id; expected_incarnation; request_id; action } ->
      Wire_lane_addons.encode_lane_addon_action ~instance_id ~expected_incarnation
        ~request_id ~action
  | Post_lane_addon_operator { instance_id; expected_incarnation; mode } ->
      Wire_lane_addons.encode_addon_operator ~instance_id ~expected_incarnation
        ~mode
  | Post_browser_scene { client_id; tab_id; view } ->
      Wire_browser_lane.encode_browser_scene_request ~client_id ~tab_id ~view
  | Post_browser_screenshot { client_id; tab_id } ->
      Wire_browser_lane.encode_browser_screenshot_request ~client_id ~tab_id
  | Post_browser_command { arguments } -> arguments
  | Post_browser_interact
      { client_id; tab_id; expected_url; action; selector; text; x; y } ->
      Wire_browser_lane.encode_browser_interact_request ~client_id ~tab_id
        ?expected_url ~action ?selector ?text ?x ?y ()

let put_request_path = function
  | Put_wiki_page { page; _ } -> Wire_wiki.wiki_put_path ~page
  | Put_ma_setup_account_key { provider_account_id; _ } ->
      Wire_account.setup_accounts_key_entry_path ~provider_account_id

let put_request_body = function
  | Put_wiki_page { request; _ } -> Wire_wiki.encode_wiki_put_request request
  | Put_ma_setup_account_key { key; _ } -> Wire_account.encode_key_replace ~key

let delete_request_path = function
  | Delete_skill_editor _ -> Wire_skills.skill_editor_delete_path
  | Delete_ma_setup_account_key { provider_account_id } ->
      Wire_account.setup_accounts_key_entry_path ~provider_account_id
  | Delete_auth_keeper_conversation { conversation_id; _ } ->
      Wire_personal_keepers.conversation_delete_path ~conversation_id

let delete_request_body = function
  | Delete_skill_editor { reference_json; confirmed; _ } ->
      Wire_skills.encode_skill_delete_body ~reference_json ~confirmed
  | Delete_ma_setup_account_key _ | Delete_auth_keeper_conversation _ -> `Null

let reads req cmds =
  let path = get_request_path req in
  let reads_it = function
    | Http_get { req; _ } -> String.equal (get_request_path req) path
    | _ -> false
  in
  List.exists reads_it cmds
[@@warning "-4"] (* only a GET reads *)

let standard_timeout_sec = 12.0
let heavy_timeout_sec = 30.0

(* Before it saves an account the server asks the address a person gave, and then
   the same one with [/v1] after it, 15 s each. *)
let connection_timeout_sec = 45.0

(* The route reads the file in the Keeper's sandbox, runs the server for one
   question and resolves the answer's paths there: by the server's default
   shell buckets 15 s (read) + 30 s (session) + 15 s (read). A first
   question to a cold pyright spends most of the session. *)
let lsp_question_timeout_sec = 75.0

let timeout_sec_for_get : get_request -> float = function
  (* Standard tier: lightweight state reads and single-entity lookups *)
  | Get_health
  | Get_auth_whoami
  | Get_auth_provider_accounts _
  | Get_auth_integrations _
  | Get_auth_keepers
  | Get_auth_keeper_conversation _
  | Get_keeper_turns
  | Get_chat_queue _
  | Get_chat_status _
  | Get_chat_operation_events _
  | Get_schedules _
  | Get_asks _
  | Get_tool_approvals
  | Get_gate_pending
  | Get_board_hearths
  | Get_wiki_page _
  | Get_artifact_checks
  | Get_setup_login_status _
  | Get_connectors
  | Get_mcp_clients
  | Get_tui_preferences
  | Get_workspace_children _
  | Get_oauth_providers
  | Get_oauth_attached_tools _
  | Get_oauth_attempt_status _
  | Get_keeper_personal_memory _
  | Get_keeper_operator_note _
  | Get_tool_approval_modes
  | Get_late_approval_attempts
  | Get_keeper_waiting_inventory _
  | Get_keeper_board_attention_status _
  | Get_skill_editor_sources
  | Get_async_requests
  | Get_prompts
  | Get_presets
  | Get_preset_show _
  | Get_exact_lane_run_detail _
  | Get_goal_confirmation _
  | Get_lane_addon_declaration _
  | Get_lane_addon_action_status _
  | Get_lane_addon_slice _
  | Get_lane_addon_asks _
  | Get_machine_screen _ ->
      standard_timeout_sec
  (* Heavy tier: dashboard/analytics aggregates, disk/git/ripgrep scans,
     memory/keeper context & history reads, probes, and published artifacts *)
  | Get_dashboard_shell
  | Get_keepers_roster
  | Get_keeper_row _
  | Get_keeper_turn_records _
  | Get_chat_history _
  | Get_planning
  | Get_verifications _
  | Get_shop_receipts _
  | Get_memory_scene _ | Get_memory_scene_image _
  | Get_keeper_items _
  | Get_candle_ledger _
  | Get_board_feed _
  | Get_board_thread _
  | Get_wiki_index
  | Get_wiki_log _
  | Get_wiki_search _
  | Get_wiki_lint
  | Get_artifacts _
  | Get_artifact_detail _
  | Get_world_memory
  | Get_memory_diff _
  | Get_keeper_memory_os_internals _
  | Get_keeper_memory_facts _
  | Get_keeper_memory_activity _
  | Get_keeper_memory_health _
  | Get_keeper_context_turn_records _
  | Get_keeper_provider_input _
  | Get_keeper_provider_input_part _
  | Get_keeper_cache_outcome _
  | Get_keeper_next_request _
  | Get_keeper_prompt_captures _
  | Get_keeper_prompt_capture _
  | Get_keeper_prompt_diff _
  | Get_keeper_turn_transcript _
  | Get_keeper_tool_stats _
  | Get_keeper_tool_calls _
  | Get_keeper_tool_result _
  | Get_keeper_costs _
  | Get_efficiency
  | Get_models_metrics _
  | Get_runtime_metrics
  | Get_runtime_resolved
  | Get_model_settings
  | Get_model_connections
  | Get_model_login _
  | Get_runtime_accounts
  | Get_setup_inventory
  | Get_exact_lane_runs _
  | Get_tool_series _
  | Get_tools_catalog _
  | Get_skills
  | Get_browser_lane
  | Get_lane_addons
  | Get_addon_history
  | Get_addon_impact _
  | Get_addon_logs _
  | Get_study _
  | Get_sandboxes
  | Get_keeper_sandbox _
  | Get_repositories
  | Get_repository_pulls
  | Get_repository_detail _
  | Get_repository_activity _
  | Get_system_logs _
  | Get_config_schema _
  | Get_harness_health
  | Get_verification_evidence _
  | Get_verification_summary
  | Get_verification_rocq _
  | Get_activity_events
  | Get_keeper_runtime_trace _
  | Get_keeper_metrics _
  | Get_keeper_sandbox_logs _
  | Get_workspace_files _
  | Get_workspace_search _
  | Get_workspace_file _
  | Get_git_branches _
  | Get_git_worktrees _
  | Get_git_status _
  | Get_git_blame _
  | Get_git_log _
  | Get_git_diff _
  | Get_workspace_memory_ledger
  | Get_workspace_memory_context
  | Get_keeper_memory_journal _
  | Get_github_identity _
  | Get_addon_package_catalog
  | Get_addon_package_preview _
  | Get_connector_names _
  | Get_keeper_turn_flow _
  | Get_keeper_checkpoints _
  | Get_tool_quality _
  | Get_schedule_page _
  | Get_schedule_history _
  | Get_gate_tool_events _ ->
      heavy_timeout_sec
  | Get_lsp_question _ -> lsp_question_timeout_sec

type post_wait = Within of float | Until_answer

let wait_for_post : post_request -> post_wait = function
  (* The server answers a personal Keeper turn when the client ends it. *)
  | Post_auth_keeper_turn _ -> Until_answer
  | Post_models { changes = Connect _; _ } -> Within connection_timeout_sec
  | Post_setup_account_verify _ -> Within Wire_account.Verification.reply_timeout_s
  (* Standard tier: quick mutations *)
  | Post_ask_answer _
  | Post_tool_approval _
  | Post_gate_resolution _
  | Post_goal_transition _
  | Post_goal_confirmation _
  | Post_task_create _
  | Post_task_transition _
  | Post_task_link_goal _
  | Post_goal_measure _
  | Post_goal_upsert _
  | Post_board_direct _
  | Post_board_author _
  | Post_board_pin _
  | Post_board_delete _
  | Post_verification_verdict _
  | Post_model_account_key _
  | Post_model_login _
  | Post_model_login_removal _
  | Post_ma_setup_account_key _
  | Post_setup_login_input _
  | Post_setup_login_cancel _
  | Post_keeper_group_create _
  | Post_auth_keeper_create _
  | Post_auth_keeper_assign _
  | Post_auth_keeper_conversation_start _
  | Post_tui_preference _
  | Post_keeper_turn_interrupt _
  | Post_keeper_lifecycle
      { op = Wire_keeper_lifecycle.(Keeper_wakeup | Keeper_pause); _ }
  | Post_keeper_purge _
  | Post_lane_addon_attach _
  | Post_lane_addon_detach _
  | Post_lane_addon_action _
  | Post_lane_addon_ask_answer _
  | Post_board_create _
  | Post_board_comment _
  | Post_board_vote _
  | Post_board_comment_vote _
  | Post_artifact_check _
  | Post_artifact_share _
  | Post_schedule_create _
  | Post_connector_bind _
  | Post_connector_unbind _
  | Post_task_cancel _
  | Post_harness_overrule _
  | Post_oauth_identity_switch _
  | Post_oauth_disconnect _
  | Post_keeper_directive _
  | Post_discord_reply _
  | Post_keeper_operator_note _
  | Post_keeper_run_next _
  | Post_gate_resolution_policy _
  | Post_gate_mode _
  | Post_gate_rule_delete _
  | Post_gate_retry _
  | Post_keeper_tool_approval_mode _
  | Post_hitl_ack_uncertain _
  | Post_hitl_late_approval_restore
  | Post_skill_editor_read _
  | Post_skill_editor_preview_new _
  | Post_skill_editor_create _
  | Post_skill_editor_preview _
  | Post_skill_editor_save _
  | Post_skills_refresh
  | Post_prompt_override _
  | Post_preset_save _
  | Post_preset_create _
  | Post_preset_restore _
  | Post_preset_delete _
  | Post_lane_addon_declaration_save _
  | Post_lane_addon_observe _
  | Post_lane_addon_retain _
  | Post_lane_addon_evidence _
  | Post_lane_addon_act _
  | Post_lane_addon_operator _ ->
      Within standard_timeout_sec
  (* Heavy tier: probes, config patches, memory recovery,
     OAuth/GitHub/repo/browser CLI or external-service calls *)
  | Post_sandbox_probe _
  | Post_config_patch _
  | Post_models { changes = Edit _ | Undo _; _ }
  | Post_memory_act _
  | Post_memory_scene _
  | Post_keeper_personal_memory_retraction _
  | Post_oauth_identity_refresh _
  | Post_oauth_login _
  | Post_browser_tabs _
  | Post_model_listing _
  | Post_setup_login_start _
  | Post_repo_add _
  | Post_github_token _
  | Post_keeper_control_lifecycle _
  | Post_keeper_clear _
  | Post_keeper_checkpoints _
  | Post_mcp_tools_list _
  | Post_mcp_tools_call _
  | Post_browser_scene _
  | Post_browser_screenshot _
  | Post_browser_command _
  | Post_browser_interact _
  | Post_keeper_lifecycle
      {
        op =
          Wire_keeper_lifecycle.(
            Keeper_boot | Keeper_shutdown | Keeper_resume _ | Keeper_reset);
        _;
      } ->
      Within heavy_timeout_sec

let request_answered_by : post_request -> Answer_guard.request option = function
  | Post_tool_approval { approval_id; _ } ->
      Some (Answer_guard.Tool_approval approval_id)
  | Post_gate_resolution { id; _ } | Post_gate_resolution_policy { id; _ } ->
      Some (Answer_guard.Gate id)
  | Post_ask_answer { ask_id; _ } ->
      Some (Answer_guard.Question { ask_id; addon = None })
  | Post_lane_addon_ask_answer { declaration_id; ask_id; _ } ->
      Some (Answer_guard.Question { ask_id; addon = Some declaration_id })
  | Post_verification_verdict { verification_id; _ } ->
      Some (Answer_guard.Verification verification_id)
  | Post_goal_transition { goal_id; _ } | Post_goal_confirmation { goal_id; _ } ->
      Some (Answer_guard.Goal goal_id)
  | Post_memory_act _
  | Post_models _
  | Post_model_account_key _
  | Post_model_login _
  | Post_model_login_removal _
  | Post_model_listing _
  | Post_ma_setup_account_key _
  | Post_setup_account_verify _
  | Post_setup_login_start _
  | Post_setup_login_input _
  | Post_setup_login_cancel _
  | Post_keeper_group_create _
  | Post_auth_keeper_create _
  | Post_auth_keeper_assign _
  | Post_auth_keeper_conversation_start _
  | Post_auth_keeper_turn _
  | Post_sandbox_probe _
  | Post_config_patch _
  | Post_tui_preference _
  | Post_keeper_turn_interrupt _
  | Post_board_create _
  | Post_board_comment _
  | Post_board_vote _
  | Post_board_comment_vote _
  | Post_artifact_check _
  | Post_artifact_share _
  | Post_schedule_create _
  | Post_connector_bind _
  | Post_connector_unbind _
  | Post_repo_add _
  | Post_task_cancel _
  | Post_harness_overrule _
  | Post_browser_tabs _
  | Post_oauth_login _
  | Post_oauth_identity_refresh _
  | Post_oauth_identity_switch _
  | Post_oauth_disconnect _
  | Post_memory_scene _
  | Post_keeper_personal_memory_retraction _
  | Post_github_token _
  | Post_task_create _
  | Post_task_transition _
  | Post_task_link_goal _
  | Post_goal_measure _
  | Post_goal_upsert _
  | Post_board_direct _
  | Post_board_author _
  | Post_board_pin _
  | Post_board_delete _
  | Post_keeper_lifecycle _
  | Post_keeper_purge _
  | Post_lane_addon_attach _
  | Post_lane_addon_detach _
  | Post_lane_addon_action _
  | Post_keeper_control_lifecycle _
  | Post_keeper_clear _
  | Post_keeper_directive _
  | Post_keeper_checkpoints _
  | Post_discord_reply _
  | Post_keeper_operator_note _
  | Post_keeper_run_next _
  | Post_gate_mode _
  | Post_gate_rule_delete _
  | Post_gate_retry _
  | Post_keeper_tool_approval_mode _
  | Post_hitl_ack_uncertain _
  | Post_hitl_late_approval_restore
  | Post_mcp_tools_list _
  | Post_mcp_tools_call _
  | Post_skill_editor_read _
  | Post_skill_editor_preview_new _
  | Post_skill_editor_create _
  | Post_skill_editor_preview _
  | Post_skill_editor_save _
  | Post_skills_refresh
  | Post_prompt_override _
  | Post_preset_save _
  | Post_preset_create _
  | Post_preset_restore _
  | Post_preset_delete _
  | Post_lane_addon_declaration_save _
  | Post_lane_addon_observe _
  | Post_lane_addon_retain _
  | Post_lane_addon_evidence _
  | Post_lane_addon_act _
  | Post_lane_addon_operator _
  | Post_browser_scene _
  | Post_browser_screenshot _
  | Post_browser_command _
  | Post_browser_interact _ ->
      None

let answered_requests cmds =
  let answered = function
    | Http_post { req; _ } -> request_answered_by req
    | _ -> None
  in
  List.filter_map answered cmds
[@@warning "-4"] (* only a POST answers *)

let inspector_image_timeout_sec = 20.0

let read_after ~epoch ~now timeout_sec =
  Observed.read ~epoch ~since_ns:now ~deadline_ns:(Clock.Mono.after_s now timeout_sec)

let read_of_get ~epoch ~now req = read_after ~epoch ~now (timeout_sec_for_get req)
(* A POST answered when its work ends keeps its read out until the answer
   comes or the epoch changes: no [now] reaches the end of the saturating
   clock. *)
let read_of_post ~epoch ~now req =
  match wait_for_post req with
  | Within timeout_sec -> read_after ~epoch ~now timeout_sec
  | Until_answer ->
      Observed.read ~epoch ~since_ns:now ~deadline_ns:(Clock.Mono.of_ns Int64.max_int)

let read_of_inspector_image ~epoch ~now = read_after ~epoch ~now inspector_image_timeout_sec
