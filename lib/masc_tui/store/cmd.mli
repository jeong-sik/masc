(** Closed sum type of all declarative side effects emitted by {!Update.step}.

    The store never performs network, filesystem, audio, or terminal I/O
    directly; every effect is described as a typed value executed by
    [masc_tui_app]. *)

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
  (* Read generations are local to each global list. *)
  | Get_asks of int
  | Get_tool_approvals of int
  | Get_gate_pending
  | Get_shop_receipts of { target : Wire_wardrobe.target; generation : int; before_seq : int option }
  | Get_memory_scene of Wire_wardrobe.scene_request
  | Get_memory_scene_image of Wire_wardrobe.scene_request * string
  | Get_machine_screen of Wire_machine_stream.subscription
      (** The PNG a machine view draws after its stream announced a frame. *)
  | Get_keeper_items of { target : Wire_wardrobe.target; generation : int }
  | Get_candle_ledger of { limit : int option }
  | Get_board_feed of { filter : Wire_board.Feed_filter.t }
      (** The one read of the slot that Pulse and the Board tab both draw. Every
          caller asks for the same number of posts. *)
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
      part : Wire_turn_records.provider_input_part;
    }
  | Get_keeper_cache_outcome of { keeper : string; turn_ref : string }
  | Get_keeper_next_request of { keeper : string }
  | Get_keeper_prompt_captures of { keeper : string; limit : int; generation : int }
  | Get_keeper_prompt_capture of { keeper : string; turn_ref : string; generation : int }
  | Get_keeper_prompt_diff of {
      keeper : string;
      generation : int;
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
  | Get_reliability_scorecard
  | Get_model_settings of int
  | Get_model_key_settings of { attempt : int; before : string }
  | Get_model_connections
  | Get_model_login of { attempt : int; started : Wire_setup_login.setup_login_receipt }
  | Get_runtime_accounts
      (** The operator's accounts and their usage windows. Admin only. *)
  | Get_setup_inventory
  | Get_setup_login_status of { login_id : string }
  | Get_exact_lane_runs of { limit : int }
  | Get_patchbay_runs
  | Get_tool_series of Tool_usage.request
  | Get_tools_catalog of { keeper : string option }
  | Get_skills
  | Get_connectors of int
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
  | Get_repository_detail of { repo_id : string }
  | Get_repository_activity of { repo_id : string }
  | Get_system_logs of {
      limit : int option;
      level : Wire_infra.log_level option;
    }
  | Get_tui_preferences of int
  | Get_config_schema of Wire_config.config_target
  (* Wave 3: Harness, Verification Evidence, Activity/Trace, Code, Memory, Keeper Logs & Identity *)
  | Get_harness_health
  | Get_harness_correction of { notes_hash : string; submission_id : int }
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
      generation : int;  (** {!Infra_store.t.search_generation}. *)
    }
  | Get_global_search of {
      scope : Wire_global_search.scope_filter;
      query : string;
      limit_per_bucket : int;
      generation : int;  (** {!Global_search_store.t.generation}. *)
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
      (** [GET /api/v1/lsp/question]: a Keeper's language server, asked in
          its sandbox. *)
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
      (** The private personal-Memory read of one Keeper. It is sent only when
          the operator opens or reloads the view. *)
  | Get_github_identity of { keeper : string }
  | Get_addon_package_catalog
  | Get_addon_package_preview of { manifest_path : string }
  | Get_connector_names of { connector : string; scope : Wire_connectors.connector_name_scope }
  (* Wave 4 Layer 1: Per-Turn Flow, Checkpoints, Operator Note *)
  | Get_keeper_turn_flow of {
      cursor : string option;
      generation : int;
      keeper : string;
      trace_id : string;
      turn_id : int;
      turn_ref : string;
    }
  | Get_causal_waterfall of {
      keeper : string;
      turn_ref : string;
      max_depth : int option;
      max_nodes : int option;
      generation : int;
    }
  | Get_keeper_checkpoints of { keeper : string }
  | Get_keeper_operator_note of {
      keeper : string;
      modal_prefill_id : int option;
    }
  (* Wave 4 Layer 2: HITL Gate, Tool Approval Modes, Tool Quality, Waiting Inventory *)
  | Get_tool_approval_modes
  | Get_late_approval_attempts
  | Get_tool_quality of { window_hours : int }
  | Get_gate_tool_events of { window_minutes : int option }
  | Get_keeper_waiting_inventory of { keeper : string }
  | Get_keeper_board_attention_status of { keeper : string }
  | Get_keeper_git_checkouts of { keeper : string; generation : int }
  | Get_keeper_git_changes of {
      keeper : string;
      folder : string;
      generation : int;
    }
  (* Wave 4 Layer 3: Skill Editor, Async Requests, Prompts, Presets *)
  | Get_skill_editor_sources
  | Get_async_requests
  | Get_prompts
  | Get_presets
  | Get_preset_show of { name : string }
  (* Wave 4 Layer 4: Exact Run Detail & Lane Add-ons *)
  | Get_exact_lane_run_detail of { run_id : string }
  | Get_goal_confirmation of { goal_id : string; node_id : string; read_id : int }
  | Get_lane_addon_declaration of { source_path : string; read_id : int }
  | Get_lane_addon_action_status of {
      submission_id : int;
      instance_id : string;
      request_id : string;
    }
  | Get_lane_addon_slice of {
      run_id : string option;
      instance_id : string option;
      lane_id : string option;
    }
  | Get_lane_addon_asks of { include_resolved : bool }

type keeper_turn_interrupt_target = Wire_turn_interrupt.target

type config_submission = {
  patch : Wire_config.patch_request;
  preview_generation : int;
}

type post_request =
  | Post_ask_answer of {
      expected_actor : string;
      expected_workspace : Wire_common.expected_workspace option;
      keeper : string;
      ask_id : string;
      answers : (string * Wire_approvals.ask_response) list;
    }
  | Post_tool_approval of {
      expected_actor : string;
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
      request : Wire_goal_transition.request;
      modal_submission_id : int option;
    }
  | Post_goal_confirmation of {
      goal_id : string;
      submission_id : int;
      proof : Wire_goal_confirmation.proof;
    }
  | Post_verification_verdict of {
      expected_workspace : Wire_common.expected_workspace;
      task_id : string;
      verification_id : string;
      verdict : Wire_verification.operator_verdict;
      notes : string option;
    }
  | Post_memory_act of {
      keeper : string;
      submission_id : int;
      act : Wire_world_memory.memory_recovery_act;
    }
  | Post_models of Wire_models_write.submission
  | Post_model_account_key of {
      attempt : int;
      account : string;
      key : string;
      revision : string;  (** of the settings the account was seen in *)
    }
  | Post_model_login of {
      attempt : int;  (** the start of the login, as {!Stream_model_login} *)
      login : string;
      request : Wire_model_login.request;
    }
  | Post_model_login_removal of { attempt : int; service : string; login : string }
      (** of a login no account is on *)
  | Post_model_listing of Wire_model_listing.request
      (** has the server of the account say which models it has *)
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
      modal_submission_id : int;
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
      activation : Wire_personal_keepers.Activation.t;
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
  | Post_sandbox_probe of Wire_sandbox_probe.request
  | Post_config_patch of config_submission
  | Post_tui_preference of Preference_writes.submission
  | Post_keeper_turn_interrupt of {
      keeper : string;
      target : keeper_turn_interrupt_target;
      expected_control_token : string option;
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
  | Post_schedule_create of {
      request : Wire_schedules.schedule_create_request;
      modal_submission_id : int;
    }
  | Post_connector_bind of {
      modal_submission_id : int;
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
  | Post_repo_add of {
      url : string;
      modal_submission_id : int;
    }
  | Post_task_cancel of {
      task_id : string;
      reason : string option;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_harness_overrule of {
      modal_submission_id : int;
      notes_hash : string;
      verdict : Wire_verification.harness_verdict_decision;
      reason : string;
    }
  | Post_browser_tabs of { client_id : string; generation : int }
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
      creation_request_id : string;
      title : string;
      priority : int;
      description : string option;
      goal_id : string option;
      completion_contract : string list;
      required_evidence : string list;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_task_transition of {
      modal_submission_id : int;
      task_id : string;
      action : Wire_tasks.task_transition_action;
      notes : string option;
      expected_workspace : Wire_common.expected_workspace;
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
      modal_submission_id : int;
      id : string option;
      title : string;
      measure : Goal_measure.t option;
      procedure : string;
      priority : int option;
      due_date : Wire_goals.due_date_change;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_board_author of {
      post_id : string;
      modal_submission_id : int;
      version : Wire_board.author_version;
      change : Wire_board.author_change;
    }
  | Post_board_pin of {
      post_id : string;
      node_id : string;
      pinned : bool;
    }
  | Post_board_delete of {
      post_id : string;
      node_id : string;
      modal_submission_id : int;
    }
  | Post_keeper_lifecycle of {
      keeper : string;
      op : Wire_keeper_lifecycle.keeper_lifecycle_op;
      expected_workspace : Wire_common.expected_workspace;
      req_seq : int;
      modal_submission_id : int option;
    }
  | Post_keeper_purge of {
      submission_id : int;
      keeper : string;
      expected_workspace : Wire_common.expected_workspace;
    }
  | Post_lane_addon_attach of {
      manifest_path : string;
      expected_execution_revision : string option;
      run_id : string;
      binding : Yojson.Safe.t;
      submission_id : int option;
    }
  | Post_lane_addon_detach of Nav.addon_removal
  | Post_lane_addon_action of {
      submission_id : int;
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
  (* Wave 4 Layer 1: Keeper Lifecycle, Checkpoints, Operator Note & Run-Next *)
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
  (* Wave 4 Layer 2: HITL Gate Policy/Rules/Modes/Retry/Recovery & Stateless MCP Executor *)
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
  (* Wave 4 Layer 3: Skill Editor, Prompts, Presets *)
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
      write : Wire_prompts.write;
      modal_submission_id : int option;
    }
  | Post_wiki_page of {
      save : Wire_wiki.wiki_save;
      modal_submission_id : int option;
    }
  | Post_preset_save of { name : string; description : string }
  | Post_preset_create of {
      submission_id : int option;
      name : string;
      description : string;
    }
  | Post_preset_restore of { name : string }
  | Post_preset_delete of { name : string }
  (* Lane Add-ons & Browser Operator *)
  | Post_lane_addon_declaration_save of {
      submission_id : int;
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
      modal_submission_id : int option;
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
  | Stream_model_login of {
      attempt : int;  (** what the stream says carries it back *)
      start : Wire_model_login.start;
    }
  | Stream_model_check of {
      attempt : int;
      revision : string;
      steps : Wire_models.spec list;
    }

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
      (** on the last {!Stream_model_login} or {!Stream_model_check}; starting
          another one does so too *)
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
      content_opt : (string, string) result option;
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

val provider_accounts_read : Account_store.t -> get_request
val integrations_read : Account_store.t -> get_request
(** The next read of each account resource. A mutation or a retry can
    supersede an earlier read within the same signed-in session. *)

val recent_chat_history : keeper:string -> get_request
(** First history page shared by chat entry, event refreshes and interrupt reconciliation. *)

val get_request_path : get_request -> string
val post_request_path : post_request -> string
val post_request_body : post_request -> Yojson.Safe.t
val put_request_path : put_request -> string
val put_request_body : put_request -> Yojson.Safe.t
val delete_request_path : delete_request -> string
val delete_request_body : delete_request -> Yojson.Safe.t

val reads : get_request -> t list -> bool
(** Whether one of these commands reads this already. *)

val standard_timeout_sec : float
(** Default per-request HTTP timeout ([12.0]s) for lightweight state reads and
    quick mutations. *)

val heavy_timeout_sec : float
(** Extended per-request HTTP timeout ([30.0]s) for aggregate dashboards, disk
    or git/ripgrep scans, probes, and heavy mutations. *)

val timeout_sec_for_get : get_request -> float
(** Exhaustive per-endpoint HTTP timeout budget for {!get_request}. The
    executor gives each GET this budget. *)

type post_wait =
  | Within of float
      (** The executor gives up on the POST after this many seconds. *)
  | Until_answer
      (** The server answers when the work the POST started ends, and the
          executor waits for that answer with no window of its own. *)

val answered_requests : t list -> Answer_guard.request list
(** The waiting requests that these commands decide. *)

val wait_for_post : post_request -> post_wait
(** Exhaustive per-endpoint wait for {!post_request}. The executor gives each
    POST this wait. A personal Keeper turn is [Until_answer]: the server
    bounds only the client's admission, and the turn then ends on the
    client's answer, its exit or a protocol error. *)

val inspector_image_timeout_sec : float
(** HTTP timeout ([20.0]s) for {!Fetch_inspector_image}. *)

val read_of_get : epoch:Epoch.t -> now:Clock.Mono.t -> get_request -> Observed.read
(** The read a slot waits on while [req] is out, sent at [now]. Its deadline
    is [now] plus {!timeout_sec_for_get}. *)

val read_of_post : epoch:Epoch.t -> now:Clock.Mono.t -> post_request -> Observed.read
(** As {!read_of_get}, for a POST whose answer fills a slot. A POST that waits
    [Until_answer] keeps its read out until the answer comes or the epoch
    changes. *)

val read_of_inspector_image : epoch:Epoch.t -> now:Clock.Mono.t -> Observed.read
(** As {!read_of_get}, for {!Fetch_inspector_image}. *)
