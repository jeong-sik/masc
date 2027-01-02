(** Closed sum type for every event delivered into {!Update.step}.

    All asynchronous replies carry their originating {!Epoch.t} so late replies
    from prior epochs or workspace handshakes are dropped in one guard. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

type http_error =
  | Transport of Health.transport_error
  | Workspace_mismatch of {
      expected_instance : string option;
      observed_instance : string option;
      observed_workspace_sha256 : string option;
      message : string;
    }
  | Http_error of {
      status : int;
      body : string;
      api_error : Wire_common.api_error option;
    }
  | Decode_error of string

type startup_probe_error = {
  error : http_error;
  retry_after_s : float option;
}

val startup_probe_error : ?retry_after_s:float -> http_error -> startup_probe_error

val http_error_summary : http_error -> Say.t

val http_error_reason : http_error -> Say.t
(** What the server says went wrong, in its own words. {!http_error_summary}
    when it says nothing. *)

val server_starting_of_error : http_error -> Server_boot.step option option
(** [Some step] when the server refused the request with [server_booting]
    because it is still starting; [step] is the boot step the refusal names,
    [None] if it names none this build knows. [None] for every other error. *)

val is_authorization_zone_uncertain : http_error -> bool
(** [true] for the typed 503 refusal from an unavailable account store. *)

val is_runtime_account_changed : http_error -> bool
(** The server refused a login because the file has another one for the account by
    now. *)

val http_error_detail : http_error -> string

val http_error_retryable : http_error -> bool
(** [true] for transport failures, HTTP 5xx and 429. A decode error or a 4xx
    fails the same way on the next poll. *)

(** A failed decode cannot confirm the operation, even on HTTP 2xx. *)
type write_outcome =
  | Write_refused  (** It was not done. *)
  | Write_unknown  (** Check the current state before retrying. *)

val write_outcome : http_error -> write_outcome

val read_failure : request:Say.t -> at:Clock.Mono.t -> http_error -> Observed.failure

type gate_read = Gate_requests | Approval_modes | Late_approvals
(** What a Gate change makes out of date on the screen. *)

type ack_effect =
  | Ack_toast_only
  | Ack_close_modal
  | Ack_refresh_view
  | Ack_close_modal_and_refresh
  | Ack_editor_saved

type planning_failure =
  | Planning_goals_failed of http_error
  | Planning_tasks_failed of http_error

(** What the private personal-Memory routes said. Their replies carry closed
    values only: no response body travels past the executor. *)
type 'a personal_memory_answer =
  | Route_answered of 'a
  | Refused_other_workspace of {
      expected_instance : string option;
      observed_instance : string option;
      message : string;
    }
      (** The server refused the request before its route: it serves another
          workspace or instance. *)

(** Which request a setup-login receipt answers. A login stream answers the
    start numbered [attempt] ({!Runtime_accounts_store.begin_setup_login}); a status
    read answers the login it named. *)
type setup_login_origin =
  | Login_stream of { attempt : int }
  | Login_status of { login_id : string }

type models_news =
  | Login_told of Wire_model_login.told
  | Login_ended of (unit, http_error) result
  | Check_told of Wire_model_check.event
  | Check_ended of (unit, http_error) result
(** What the server says over the stream that the Models screen follows. *)

type http_reply =
  (* Auth & Fleet & Pulse *)
  | Reply_auth_whoami of (Wire_common.auth_whoami, startup_probe_error) result
  | Reply_auth_provider_accounts of
      int * (Wire_account.provider_accounts_snapshot, http_error) result
  | Reply_auth_integrations of
      int * (Wire_account.person_integrations_snapshot, http_error) result
  | Reply_setup_account_verify of {
      request : Account_store.verification_request;
      result : (Wire_account.account_verify_response, http_error) result;
    }
  | Reply_ma_setup_account_key_register of {
      integration_id : string;
      result : (Wire_account.key_register_response, http_error) result;
    }
  | Reply_ma_setup_account_key_replace of {
      provider_account_id : string;
      result : (Wire_account.key_replace_response, http_error) result;
    }
  | Reply_ma_setup_account_key_remove of {
      provider_account_id : string;
      result : (Wire_account.key_remove_response, http_error) result;
    }
  | Reply_setup_login_input of {
      login_id : string;
      modal_submission_id : int;
      result : (unit, http_error) result;
    }
  | Reply_setup_login_cancel of {
      login_id : string;
      result : (unit, http_error) result;
    }
  | Reply_keeper_group_create of {
      modal_submission_id : int;
      group_id : string;
      result : (Wire_keeper_group.outcome, http_error) result;
    }
  | Reply_auth_keepers of
      (Wire_personal_keepers.personal_keeper list, http_error) result
  | Reply_auth_keeper_create of {
      modal_submission_id : int;
      keeper_id : string;
      result : (Wire_personal_keepers.made_keeper, http_error) result;
    }
  | Reply_auth_keeper_assign of {
      keeper_id : string;
      runtime_id : string;
      result : (Wire_personal_keepers.assigned_keeper, http_error) result;
    }
  | Reply_auth_keeper_conversation of {
      keeper_id : string;
      conversation_id : string option;
      result : (Wire_personal_keepers.conversation_snapshot, http_error) result;
    }
  | Reply_auth_keeper_conversation_start of {
      keeper_id : string;
      result : (Wire_personal_keepers.started_conversation, http_error) result;
    }
  | Reply_auth_keeper_turn of {
      keeper_id : string;
      message : string;
      result : (Wire_personal_keepers.turn_answer, http_error) result;
    }
  | Reply_auth_keeper_conversation_delete of {
      keeper_id : string;
      conversation_id : string;
      result : (Wire_personal_keepers.deleted_conversation, http_error) result;
    }
  | Reply_dashboard_shell of (Wire_dashboard_shell.dashboard_shell, http_error) result
  | Reply_keepers_roster of {
      started_at : Clock.Mono.t;
      result : (Wire_keepers_roster.keepers_roster * Wire_keepers_roster.keeper_roster_extras option * string option, http_error) result;
    }
  | Reply_keeper_row of {
      keeper : string;
      observer_instance_id : string;
      started_at : Clock.Mono.t;
      result : (Wire_keepers_roster.named_roster_row * Wire_keepers_roster.candle_observation option, http_error) result;
    }
  | Reply_keeper_turns of {
      started_at : Clock.Mono.t;
      result : (Wire_keeper_turns.keeper_turn_row list * string option, http_error) result;
    }
  | Reply_keeper_turn_records of {
      keeper : string;
      result : (Wire_turn_context_fill.keeper_turn_records, http_error) result;
    }
  | Reply_chat_history of {
      keeper : string;
      result : (Wire_chat_history.chat_history_page, http_error) result;
    }
  | Reply_chat_queue of {
      keeper : string;
      requested_at : Clock.Mono.t;
      operations : Wire_chat_operations.chat_operation list;
      running_batch : Wire_chat_operations.running_chat_batch option;
      result : (unit, http_error) result option;
    }
  | Reply_chat_absence of { keeper : string; operation_id : string; requested_at : Clock.Mono.t }
  | Reply_chat_status of {
      keeper : string;
      operation_id : string;
      requested_at : Clock.Mono.t;
      result : (Wire_chat_operations.chat_operation, http_error) result;
    }
  | Reply_chat_operation_events of {
      keeper : string;
      operation_id : string;
      from : Wire_chat_journal.from;  (** The page the request asked for. *)
      result : (Wire_chat_journal.page, http_error) result;
    }
  | Reply_turn_interrupt of {
      keeper : string;
      target : Cmd.keeper_turn_interrupt_target;
      result : (Wire_turn_interrupt.turn_interrupt_response, http_error) result;
    }
  | Reply_keeper_lifecycle of {
      keeper : string;
      op : Wire_keeper_lifecycle.keeper_lifecycle_op;
      req_seq : int;
      modal_submission_id : int option;
      result : (Wire_keeper_lifecycle.keeper_lifecycle_reply, http_error) result;
    }
  (* Work *)
  | Reply_planning of (Wire_planning.planning_snapshot, planning_failure) result
  | Reply_planning_goals of Wire_goals.goal list
  | Reply_planning_backlog of Wire_planning.task_backlog_counts
  | Reply_verifications of {
      view : [ `All | `Pending ];
      generation : int;
      result : (Wire_verification.verification_snapshot, http_error) result;
    }
  | Reply_schedule_create of {
      schedule_id : string;
      modal_submission_id : int;
      result : (Wire_schedules.schedule_outcome, http_error) result;
    }
  | Reply_schedules of
      (Wire_schedules.schedule_row list * string option, http_error) result
  | Reply_schedule_page of
      Wire_schedules.schedule_page_query * (Wire_schedules.schedule_page, http_error) result
  | Reply_schedule_history of
      Wire_schedules.schedule_history_query * (Wire_schedules.schedule_history, http_error) result
  | Reply_asks of int * (Wire_approvals.ask_row list, http_error) result
  | Reply_tool_approvals of int *
      (Wire_approvals.held_tool_approval list, http_error) result
  | Reply_shop_receipts of { target : Wire_wardrobe.target; generation : int; before_seq : int option; result : (Wire_wardrobe.receipt_page, http_error) result }
  | Reply_memory_scene of Wire_wardrobe.scene_request * (Wire_wardrobe.scene_status, http_error) result
  | Reply_memory_scene_image of Wire_wardrobe.scene_request * string * (Masc_tui_term.Png_decode.rgba_image, http_error) result
  | Reply_machine_screen of
      Wire_machine_stream.subscription * (Masc_tui_term.Png_decode.rgba_image, http_error) result
      (** The picture {!Cmd.Get_machine_screen} read for a machine view. *)
  | Reply_keeper_items of { target : Wire_wardrobe.target; generation : int; result : (Wire_wardrobe.t, http_error) result }
  | Reply_candle_ledger of (Wire_candle.candle_ledger, http_error) result
  | Reply_gate_resolution of {
      id : string;
      approved : bool;
      result : (Wire_gate.resolution, http_error) result;
    }
  | Reply_work_mutation of {
      label : Say.t;
      attention_id : string option;
      decision_kind : Work_store.decision_kind option;
      target_id : string option;
      keeper : string option;
      result : (unit, http_error) result;
    }
  | Reply_tool_approval of {
      keeper : string;
      approval_id : string;
      attention_id : string;
      decision : Wire_approvals.tool_approval_decision;
      result : (Wire_approvals.tool_approval_outcome, http_error) result;
    }
  (* Knowledge *)
  | Reply_board_feed of {
      filter : Wire_board.Feed_filter.t;
      result : (Wire_board.board_feed, http_error) result;
    }
      (** [filter] is the one the request was sent with. Two feeds with
          different filters can be out at once. *)
  | Reply_board_hearths of
      (Wire_board.board_hearth_entry list, http_error) result
  | Reply_board_thread of {
      post_id : string;
      result :
        ( Wire_board.board_post * Wire_board.board_comment list
        , http_error )
        result;
    }
  | Reply_board_recipients of {
      modal_submission_id : int;
      result : (Wire_board.Direct.preview, http_error) result;
    }
  | Reply_board_direct of {
      modal_submission_id : int;
      result : (Wire_board.Direct.receipt, http_error) result;
    }
  | Reply_board_create of { modal_submission_id : int; result : (Wire_board_mutation.post_outcome, http_error) result }
  | Reply_goal_measure of {
      modal_submission_id : int;
      target : Nav.goal_measure_target;
      result : (unit Wire_mcp_write.outcome, http_error) result;
    }
  | Reply_task_create of {
      modal_submission_id : int;
      result : (string Wire_mcp_write.outcome, http_error) result;
    }
  | Reply_task_transition of {
      modal_submission_id : int;
      task_id : string;
      result : (Wire_task_write.transition Wire_mcp_write.outcome, http_error) result;
    }
  | Reply_goal_upsert of {
      modal_submission_id : int;
      id : string option;
      result : (Wire_goal_save.receipt Wire_mcp_write.outcome, http_error) result;
    }
  | Reply_board_comment of { post_id : string; modal_submission_id : int; result : (Wire_board_mutation.publication, http_error) result }
  | Reply_board_vote of { post_id : string; result : (Wire_board_mutation.vote, http_error) result }
  | Reply_board_author of {
      post_id : string;
      modal_submission_id : int;
      result : (Wire_board.author_receipt, http_error) result;
    }
  | Reply_board_delete of { post_id : string; modal_submission_id : int; result : (Wire_board_mutation.deletion, http_error) result }
  | Reply_wiki_index of (Wire_wiki.wiki_index, http_error) result
  | Reply_wiki_page of {
      page : string;
      result : (Wire_wiki.wiki_page_detail option, http_error) result;
    }
  | Reply_wiki_log of (Wire_wiki.wiki_log_response, http_error) result
  | Reply_wiki_search of
      (Wire_wiki.wiki_search_response, http_error) result
  | Reply_wiki_lint of (Wire_wiki.wiki_lint_report, http_error) result
  | Reply_wiki_save of {
      modal_submission_id : int option;
      save : Wire_wiki.wiki_save;
      result : (Wire_wiki.wiki_save_outcome, http_error) result;
    }
  | Reply_artifacts of {
      generation : int;
      result : (Wire_artifacts.artifact_entry list, http_error) result;
    }
  | Reply_artifact_detail of {
      id : string;
      requested_at : Clock.Mono.t;
      result : (Wire_artifacts.published_artifact_detail, http_error) result;
    }
  | Reply_artifact_checks of
      (Wire_artifacts.artifact_check_listing, http_error) result
  | Reply_artifact_check of {
      id : string;
      result : (Wire_artifacts.artifact_check, http_error) result;
    }
  | Reply_artifact_share of {
      id : string;
      result : (Wire_artifacts.artifact_share_result, http_error) result;
    }
  | Reply_world_memory of (Wire_world_memory.world_memory, http_error) result
  | Reply_memory_diff of {
      keeper : string option;
      window : Knowledge_state.memory_diff_window;
      result : (Wire_memory_diff.memory_diff_read, http_error) result;
    }
  | Reply_keeper_memory_os_internals of {
      keeper : string;
      result : (Wire_keeper_memory_journal.memory_os_internals, http_error) result;
    }
  | Reply_keeper_memory_facts of {
      keeper : string;
      result : (Wire_keeper_memory.keeper_memory_facts, http_error) result;
    }
  | Reply_keeper_memory_activity of {
      keeper : string;
      result : (Wire_keeper_memory.keeper_memory_activity, http_error) result;
    }
  | Reply_keeper_memory_health of
      (Wire_keeper_memory_health.keeper_memory_health_row list, http_error) result
  | Reply_memory_act of {
      keeper : string;
      submission_id : int;
      result : (Wire_world_memory.memory_act_answer, http_error) result;
    }
  (* Keeper Context & Tool Calls *)
  | Reply_keeper_context_turn_records of {
      keeper : string;
      result : (Wire_turn_records.turn_records_page, http_error) result;
    }
  | Reply_keeper_provider_input of {
      keeper : string;
      turn_ref : string;
      result : (Wire_turn_records.provider_input_manifest, http_error) result;
    }
  | Reply_keeper_provider_input_part of {
      keeper : string;
      turn_ref : string;
      part : Wire_turn_records.provider_input_part;
      result :
        (Wire_turn_records.provider_input_part_content, http_error) result;
    }
  | Reply_keeper_cache_outcome of {
      keeper : string;
      turn_ref : string;
      result : (Keeper_cache_outcome_reading.reading, http_error) result;
    }
  | Reply_keeper_next_request of {
      keeper : string;
      result : (Wire_turn_forecast.next_request_forecast, http_error) result;
    }
  | Reply_keeper_prompt_captures of {
      keeper : string;
      generation : int;
      result : (Wire_prompt_capture.prompt_capture_index, http_error) result;
    }
  | Reply_keeper_prompt_capture of {
      keeper : string;
      generation : int;
      turn_ref : string;
      result : (Wire_prompt_capture.prompt_capture, http_error) result;
    }
  | Reply_keeper_prompt_diff of {
      keeper : string;
      generation : int;
      from_ref : string;
      to_ref : string;
      result : (Wire_prompt_capture.prompt_diff, http_error) result;
    }
  | Reply_keeper_turn_transcript of {
      keeper : string;
      turn_ref : string;
      result : (Wire_turn_records.turn_transcript, http_error) result;
    }
  | Reply_keeper_tool_stats of {
      keeper : string;
      result : (Wire_keeper_tool_calls.keeper_tool_stats, http_error) result;
    }
  | Reply_keeper_tool_calls of {
      keeper : string;
      turn_ref : string option;
      result : (Wire_keeper_tool_calls.keeper_tool_calls_page, http_error) result;
    }
  | Reply_keeper_tool_result of {
      keeper : string;
      execution_id : string;
      result : (Wire_keeper_tool_calls.tool_result_response, http_error) result;
    }
  | Reply_keeper_turn_flow of {
      generation : int;
      keeper : string;
      turn_ref : string;
      result : (Wire_turn_records.turn_flow, http_error) result;
    }
  | Reply_causal_waterfall of {
      keeper : string;
      turn_ref : string;
      generation : int;
      result : (Wire_causal_waterfall.waterfall, http_error) result;
    }
  | Reply_keeper_checkpoints of {
      keeper : string;
      result :
        (Wire_keeper_checkpoints.keeper_checkpoints_inventory, http_error) result;
    }
  | Reply_keeper_checkpoint_purge of {
      keeper : string;
      result : (Wire_keeper_checkpoints.checkpoint_purge_result, http_error) result;
    }
  | Reply_keeper_checkpoint_delete of {
      keeper : string;
      result : (Wire_keeper_checkpoints.checkpoint_delete_result, http_error) result;
    }
  | Reply_keeper_operator_note_loaded of {
      keeper : string;
      modal_prefill_id : int option;
      requested_at : Clock.Mono.t;
      result : (Wire_keeper_control.keeper_operator_note, http_error) result;
    }
  | Reply_discord_reply of {
      request : Wire_discord_reply.request;
      workspace : Wire_common.expected_workspace;
      result : (Wire_discord_reply.state, http_error) result;
    }
  | Reply_keeper_operator_note_saved of {
      keeper : string;
      modal_submission_id : int option;
      result : (Wire_keeper_control.keeper_operator_note, http_error) result;
    }
  | Reply_keeper_run_next of {
      keeper : string;
      request_id : string;
      result : (Wire_keeper_control.priority_receipt, http_error) result;
    }
  (* Runtime *)
  | Reply_model_settings of int * (Wire_models.t, http_error) result
  | Reply_models of (Wire_models_answer.answer, http_error) result
  | Reply_model_connections of (Wire_model_connections.t, http_error) result
  | Reply_model_key_settings of {
      attempt : int;
      before : string;
      result : (Wire_models.t, http_error) result;
    }
  | Reply_model_account_key of {
      attempt : int;
      revision : string;
      result : (Runtime_commit_wire.Credential.t, http_error) result;
    }
  | Reply_model_login_input of {
      attempt : int;
      login : string;
      sequence : int;
      result : (unit, http_error) result;
    }
  | Reply_model_login_stop of {
      attempt : int;
      result : (unit, http_error) result;
    }
  | Reply_model_login_state of {
      attempt : int;
      login : string;
      result : (Wire_model_login.state, http_error) result;
    }
  | Reply_model_login_removal of {
      attempt : int;
      result : (Wire_model_kept_login.removed, http_error) result;
    }
  | Reply_model_listing of {
      request : Wire_model_listing.request;
      result : (Wire_model_listing.answer, http_error) result;
    }
  | Reply_runtime_accounts of
      (Wire_account_usage.provider_usage_windows, http_error) result
  | Reply_keeper_costs of (Wire_keeper_costs.keeper_costs_window, http_error) result
  | Reply_efficiency of (Wire_keeper_efficiency.efficiency_month, http_error) result
  | Reply_models_metrics of
      (Wire_model_metrics.models_metrics_snapshot, http_error) result
  | Reply_runtime_metrics of
      (Wire_runtime_metrics.runtime_metrics_snapshot, http_error) result
  | Reply_runtime_resolved of
      (Wire_runtime_resolved.runtime_resolved_snapshot, http_error) result
  | Reply_reliability_scorecard of
      (Wire_reliability_scorecard.scorecard, http_error) result
  | Reply_setup_inventory of (Wire_setup_inventory.setup_inventory, http_error) result
  | Reply_setup_login_interrupted of {
      attempt : int;  (** the start whose stream broke *)
      login_id : string;
      error : http_error;
    }
  | Reply_setup_login_receipt of {
      origin : setup_login_origin;
      result : (Wire_setup_login.setup_login_receipt, http_error) result;
    }
  | Reply_exact_lane_runs of
      (Wire_lane_runs.exact_lane_run list, http_error) result
  | Reply_patchbay_runs of (Wire_patchbay_runs.snapshot, http_error) result
  | Reply_tool_series of {
      query : Tool_usage.request;
      started_at : Clock.Mono.t;
      result : (Wire_tool_series.summary, http_error) result;
    }
  | Reply_tools_dashboard of {
      keeper : string option;
      started_at : Clock.Mono.t;
      result : (Wire_tool_catalog.tools_dashboard_snapshot, http_error) result;
    }
  | Reply_skills of (Wire_skills.skills_snapshot, http_error) result
  | Reply_binding_change of {
      modal_submission_id : int option;
      result : (Wire_connectors.binding_observation, http_error) result;
    }
  | Reply_connectors of {
      generation : int;
      result : (Wire_connectors.connector_row list, http_error) result;
    }
  | Reply_browser_lane of
      (Wire_browser_lane.browser_lane_status, http_error) result
  | Reply_browser_tabs of {
      client_id : string;
      generation : int;
      result : (Wire_browser_lane.browser_tabs_response, http_error) result;
    }
  | Reply_lane_addons of
      (Wire_lane_addons.lane_addons_snapshot, http_error) result
  | Reply_addon_history of (Wire_lane_addons.lane_addons_snapshot, http_error) result
  | Reply_addon_impact of {
      target : Wire_addon_impact.target;
      started_at : Clock.Mono.t;
      result : (Wire_addon_impact.t, http_error) result;
    }
  | Reply_addon_logs of {
      target : Wire_addon_impact.log_target;
      started_at : Clock.Mono.t;
      result : (Wire_addon_impact.logs, http_error) result;
    }
  | Reply_study of {
      generation : int;
      result : (Wire_study.reply, http_error) result;
    }
  | Reply_lane_addon_asks of
      (Wire_lane_addons.lane_addon_ask_row list, http_error) result
  | Reply_lane_addon_ask_answer of {
      declaration_id : string;
      ask_id : string;
      result : (Wire_lane_addons.untold_keeper option, http_error) result;
    }
  | Reply_keeper_purge of {
      keeper : string;
      submission_id : int;
      result : (Wire_keeper_lifecycle.purge_receipt, http_error) result;
    }
  | Reply_mcp_clients of (Wire_mcp_clients.mcp_clients_snapshot, http_error) result
  (* Infra *)
  | Reply_sandbox_probe of (Wire_sandbox_probe.receipt, http_error) result
  | Reply_sandboxes of (Wire_infra.sandboxes_fleet_read, http_error) result
  | Reply_keeper_sandbox of {
      keeper : string;
      result : (Wire_infra.keeper_sandbox_read, http_error) result;
    }
  | Reply_repo_add of {
      modal_submission_id : int;
      result : (string, http_error) result;
    }
  | Reply_repositories of (Wire_infra.repository_list, http_error) result
  | Reply_repository_detail of {
      repo_id : string;
      result : (Wire_infra.repository_observation, http_error) result;
    }
  | Reply_repository_activity of {
      repo_id : string;
      result : (Wire_infra.repository_activity, http_error) result;
    }
  | Reply_system_logs of {
      level : Wire_infra.log_level option;
      result : (Wire_infra.system_log_entry list, http_error) result;
    }
  (* Config & Generic Mutations *)
  | Reply_tui_preferences of {
      generation : int;
      result : (Wire_config.tui_preferences, http_error) result;
    }
  | Reply_tui_preference of {
      submission : Preference_writes.submission;
      result : (Wire_config.tui_preference_receipt, http_error) result;
    }
  | Reply_config_schema of {
      target : Wire_config.config_target;
      meta : (string * Wire_config.field_entity_meta) list;
      result : (Wire_config.config_schema, http_error) result;
    }
  | Reply_config_patch of {
      submission : Cmd.config_submission;
      result : (Wire_config.patch_response, http_error) result;
    }
  | Reply_action_ack of {
      label : Say.t;
      ack_scope : ack_effect;
      for_modal : Nav.inline_action_kind option;
      result : (unit, http_error) result;
    }
  (* Wave 3 Replies *)
  | Reply_harness_overrule of {
      verdict : Wire_verification.harness_verdict_decision;
      modal_submission_id : int;
      notes_hash : string;
      result : (Wire_verification.harness_correction, http_error) result;
    }
  | Reply_harness_health_started of Clock.Mono.t
  | Reply_harness_health of (Wire_verification.harness_health, http_error) result
  | Reply_harness_correction of {
      notes_hash : string;
      submission_id : int;
      result : (Wire_verification.correction_history, http_error) result;
    }
  | Reply_verification_evidence of {
      verification_id : string;
      result : (Wire_verification.verification_evidence_bundle, http_error) result;
    }
  | Reply_verification_summary of
      (Wire_verification.verification_summary, http_error) result
  | Reply_verification_rocq of {
      generation : int;
      result : (Wire_verification.verification_rocq, http_error) result;
    }
  | Reply_activity_events of
      (Wire_infra.activity_event_item list, http_error) result
  | Reply_keeper_runtime_trace of {
      keeper : string;
      result : (Wire_infra.runtime_trace_snapshot, http_error) result;
    }
  | Reply_keeper_metrics of {
      keeper : string;
      result : (Wire_keeper_metrics.keeper_metrics_snapshot, http_error) result;
    }
  | Reply_keeper_sandbox_logs of {
      keeper : string;
      result : (Wire_keeper_metrics.keeper_sandbox_logs, http_error) result;
    }
  | Reply_workspace_children of {
      scope : Wire_infra.workspace_scope;
      dir : string;
      result : (Wire_infra.workspace_tree_node list, http_error) result;
    }
  | Reply_workspace_files of {
      scope : Wire_infra.workspace_scope;
      result : (Wire_infra.workspace_files_catalog, http_error) result;
    }
  | Reply_workspace_search of {
      scope : Wire_infra.workspace_scope;
      query : string;
      generation : int;
      result : (Wire_infra.workspace_search_result, http_error) result;
    }
  | Reply_global_search of {
      scope : Wire_global_search.scope_filter;
      query : string;
      generation : int;
      result : (Wire_global_search.global_search_result, http_error) result;
    }
  | Reply_workspace_file of {
      scope : Wire_infra.workspace_scope;
      path : string;
      result : (Wire_infra.workspace_file_content, http_error) result;
    }
  | Reply_git_branches of {
      scope : Wire_infra.workspace_scope;
      result : (Wire_infra.git_branch_entry list, http_error) result;
    }
  | Reply_git_worktrees of {
      scope : Wire_infra.workspace_scope;
      result : (Wire_infra.git_worktree_entry list, http_error) result;
    }
  | Reply_git_status of {
      scope : Wire_infra.workspace_scope;
      result : (Wire_infra.git_status_snapshot, http_error) result;
    }
  | Reply_git_blame of {
      scope : Wire_infra.workspace_scope;
      path : string;
      result : (Wire_infra.git_blame_entry list, http_error) result;
    }
  | Reply_lsp_question of {
      attempt : Wire_infra.lsp_attempt;
      result : (Wire_infra.lsp_answer, http_error) result;
    }
  | Reply_git_log of {
      scope : Wire_infra.workspace_scope;
      path : string;
      result : (Wire_infra.git_log_commit list, http_error) result;
    }
  | Reply_git_diff of {
      scope : Wire_infra.workspace_scope;
      path : string;
      result : (Wire_infra.git_diff_snapshot, http_error) result;
    }
  | Reply_memory_health_keeper of {
      keeper : string;
      result :
        (Wire_keeper_memory_health.keeper_memory_health_row option, http_error) result;
    }
  | Reply_workspace_memory_ledger of
      (Wire_workspace_memory.workspace_memory_ledger, http_error) result
  | Reply_workspace_memory_context of
      (Wire_workspace_memory.workspace_memory_context, http_error) result
  | Reply_keeper_memory_journal of {
      keeper : string;
      result : (Wire_keeper_memory_journal.keeper_memory_journal, http_error) result;
    }
  | Reply_oauth_providers of
      (Wire_keeper_oauth.oauth_providers_snapshot, http_error) result
  | Reply_oauth_attached_tools of {
      keeper : string;
      result :
        (Wire_keeper_oauth.oauth_attached_tools_snapshot, http_error) result;
    }
  | Reply_oauth_attempt_status of {
      keeper : string;
      provider : string;
      attempt_id : string;
      result : (Wire_keeper_oauth.oauth_attempt_status, http_error) result;
    }
  | Reply_oauth_login of {
      keeper : string;
      result : (Wire_keeper_oauth.oauth_login_result, http_error) result;
    }
  | Reply_oauth_mutation of {
      keeper : string;
      label : Say.t;
      result : (Wire_keeper_oauth.detach_warning list, http_error) result;
    }
  | Reply_personal_memory of {
      keeper : string;
      generation : int;
      answer :
        (Wire_personal_memory.inventory, Wire_personal_memory.read_failure)
        result
        personal_memory_answer;
    }
  | Reply_personal_memory_retraction of {
      request : Wire_personal_memory.retraction_request;
      answer : Wire_personal_memory.retraction_outcome personal_memory_answer;
    }
  | Reply_github_identity of {
      keeper : string;
      result :
        (Wire_keeper_oauth.github_identity_observation, http_error) result;
    }
  | Reply_github_token_save of {
      keeper : string;
      result :
        (Wire_keeper_oauth.github_identity_observation, http_error) result;
    }
  | Reply_addon_package_catalog of
      (Wire_lane_addon_packages.addon_package_catalog, http_error) result
  | Reply_addon_package_preview of {
      manifest_path : string;
      result : (Wire_lane_addon_packages.addon_package_preview, http_error) result;
    }
  | Reply_connector_names of {
      connector : string;
      scope : Wire_connectors.connector_name_scope;
      result : (Wire_connectors.connector_names_page, http_error) result;
    }
  (* Wave 4 Layer 2: HITL Gate Snapshot, Tool Quality, Waiting Inventory & MCP Executor *)
  | Reply_gate_snapshot of (Wire_gate.gate_snapshot, http_error) result
  | Reply_tool_approval_modes of
      (Wire_gate.tool_approval_modes_snapshot, http_error) result
  | Reply_late_approval_attempts of
      (Wire_gate.late_approval_read, http_error) result
  | Reply_gate_tool_events of
      (Wire_gate.gate_tool_events_snapshot, http_error) result
  | Reply_tool_quality of (Wire_tool_quality.tool_quality_snapshot, http_error) result
  | Reply_keeper_waiting_inventory of {
      keeper : string;
      result : (Wire_keeper_waiting.keeper_waiting_inventory, http_error) result;
    }
  | Reply_keeper_board_attention_status of {
      keeper : string;
      result : (Wire_board_attention.board_attention_status, http_error) result;
    }
  | Reply_keeper_git_checkouts of {
      keeper : string;
      generation : int;
      result : (Wire_keeper_git_changes.work_folders, http_error) result;
    }
  | Reply_keeper_git_changes of {
      keeper : string;
      folder : string;
      generation : int;
      result : (Wire_keeper_git_changes.folder_changes, http_error) result;
    }
  | Reply_mcp_tools_list of
      (Wire_mcp_tools.mcp_tool_schema_entry list, http_error) result
  | Reply_mcp_tools_call of {
      rpc_id : int;
      tool_name : string;
      result : (Wire_mcp_tools.mcp_tool_call_result, http_error) result;
    }
  | Reply_gate_mutation of {
      label : Say.t;
      reread : gate_read;
      result : (Wire_gate_mutation.mutation_receipt, http_error) result;
    }
  (* Wave 4 Layer 3: Skill Editor, Async Requests, Prompts, Presets *)
  | Reply_skill_editor_sources of (string list, http_error) result
  | Reply_skill_editor_loaded of {
      reference : string;
      reference_json : Yojson.Safe.t;
      result : (Wire_skills.skill_editor_loaded, http_error) result;
    }
  | Reply_skill_editor_preview of {
      reference : string;
      reference_json : Yojson.Safe.t;
      result : (Wire_skills.skill_editor_preview, http_error) result;
    }
  | Reply_skill_editor_preview_new of {
      preview_id : int;
      result : (Wire_skills.skill_editor_preview, http_error) result;
    }
  | Reply_skill_editor_outcome of {
      modal_submission_id : int;
      action : [ `Create | `Save | `Delete ];
      reference : string;
      result : (Wire_skills.skill_editor_outcome, http_error) result;
    }
  | Reply_skills_refreshed of
      (Wire_skills.skill_refresh_receipt, http_error) result
  | Reply_async_requests of
      (Wire_async_requests.async_requests_snapshot, http_error) result
  | Reply_prompts of (Wire_prompts.prompts_catalog, http_error) result
  | Reply_prompt_override of {
      modal_submission_id : int option;
      write : Wire_prompts.write;
      result : (Wire_prompts.write_outcome, http_error) result;
    }
  | Reply_presets of (Wire_presets.presets_listing, http_error) result
  | Reply_preset_detail of {
      name : string;
      result : (Wire_presets.preset_detail, http_error) result;
    }
  | Reply_preset_restore of {
      name : string;
      result : (Wire_presets.preset_restore_report, http_error) result;
    }
  | Reply_preset_mutation of {
      submission_id : int option;
      label : Say.t;
      result : (unit, http_error) result;
    }
  (* Wave 4 Layer 4 *)
  | Reply_exact_lane_run_detail of {
      run_id : string;
      result : (Wire_lane_runs.exact_lane_run_detail, http_error) result;
    }
  | Reply_goal_transition of {
      goal_id : string;
      modal_submission_id : int option;
      result : (Wire_goal_transition.receipt, http_error) result;
    }
  | Reply_goal_confirmation_sent of {
      goal_id : string;
      submission_id : int;
      result : (unit, http_error) result;
    }
  | Reply_goal_confirmation of {
      read_id : int;
      goal_id : string;
      result : (Wire_goal_confirmation.standing, http_error) result;
    }
  | Reply_lane_addon_declaration of {
      read_id : int;
      source_path : string;
      result : (Wire_lane_addons.addon_declaration_document, http_error) result;
    }
  | Reply_lane_addon_declaration_saved of {
      submission_id : int;
      file_name : string;
      result : (Wire_lane_addons.addon_declaration_receipt, http_error) result;
    }
  | Reply_lane_addon_action_receipt of {
      instance_id : string;
      request_id : string;
      submission_id : int;
      operation : [ `Post | `Lookup ];
      result : (Wire_lane_addons.addon_action_receipt, http_error) result;
    }
  | Reply_lane_addon_slice of
      (Wire_lane_addons.addon_slice_snapshot, http_error) result
  | Reply_lane_addon_mutation of {
      submission_id : int option;
      result : (Wire_addon_mutation.receipt, http_error) result;
    }
  | Reply_lane_addon_operator of {
      instance_id : string;
      mode_label : string;
      result : (Yojson.Safe.t, http_error) result;
    }
  | Reply_browser_scene of {
      client_id : string;
      tab_id : int;
      result : (Wire_browser_lane.browser_scene_snapshot Wire_browser_lane.browser_view, http_error) result;
    }
  | Reply_browser_screenshot of {
      client_id : string;
      tab_id : int;
      result : (Wire_browser_lane.browser_screenshot_meta Wire_browser_lane.browser_view, http_error) result;
    }
  | Reply_browser_op_receipt of {
      modal_submission_id : int option;
      request : Wire_browser_lane.browser_operation;
      result : (Wire_browser_lane.browser_op_receipt, http_error) result;
    }

val chat_status_reply :
  keeper:string -> operation_id:string -> requested_at:Clock.Mono.t ->
  (Wire_chat_operations.chat_operation, http_error) result -> http_reply

type sse_event =
  | Sse_observer_handshake of Wire_observer.handshake_result
  | Sse_observer_delivery of Wire_observer.delivery
  | Sse_fleet of Wire_fleet_stream.fleet_stream_event
  | Sse_log_frame of Wire_infra.system_log_frame
  | Sse_models_metrics_snapshot of Wire_model_metrics.models_metrics_snapshot
  | Sse_tool_series of Wire_tool_series.summary
  | Sse_machine_publication of
      Wire_machine_stream.subscription * Wire_machine_stream.publication

type voice_event =
  | Voice_started
  | Voice_level of float
  | Voice_transcribing
  | Voice_idle
  | Voice_transcript of string
  | Voice_capabilities of Drafts.voice_capabilities
  | Voice_failed of string

type t =
  | Boot
  | Key_event of Keymap.Input.key_event
  | Paste_text of string
  | Mouse_event of Keymap.Input.mouse_event
  | Terminal_focus of bool
  | Resize of { cols : int; rows : int }
  | Tick of { wall_unix : float }
  | Server_health_result of {
      epoch : Epoch.t;
      result : (Wire_common.server_health, startup_probe_error) result;
    }
  | Server_start_result of (unit, string) result
  | Http_reply of { epoch : Epoch.t; reply : http_reply }
  | Sse_event of { epoch : Epoch.t; event : sse_event }
  | Sse_freshness of {
      epoch : Epoch.t;
      stream : Subscriptions.stream_id;
      freshness : Health.source_freshness;
    }
  | Chat_stream_chunk of {
      epoch : Epoch.t;
      keeper : string;
      request_id : string;
      is_btw : bool;
      position : Chat_frame_position.t option;
      chunk : Wire_chat_stream.chat_stream_chunk;
    }
  | Chat_stream_decode_warning of {
      epoch : Epoch.t;
      keeper : string;
      request_id : string;
      reason : string;
    }
  | Chat_stream_done of {
      epoch : Epoch.t;
      keeper : string;
      request_id : string;
      is_btw : bool;
      result : (unit, http_error) result;
    }
  | Memory_diagram_progressed of {
      epoch : Epoch.t;
      request_id : int;
      phase : Knowledge_state.memory_diagram_phase;
    }
  | Memory_diagram_rendered of {
      epoch : Epoch.t;
      request_id : int;
      keeper : string;
      event_identity : string;
      kind : Knowledge_state.memory_diagram_kind;
      mode : Knowledge_state.memory_diagram_mode;
      result : (Knowledge_state.memory_diagram_payload, string) result;
    }
  | Voice_event of voice_event
  | Stream_gap of int
  | Github_login_chunk of { epoch : Epoch.t; keeper : string; text : string }
  | Github_login_done of {
      epoch : Epoch.t;
      keeper : string;
      observation : Wire_keeper_oauth.github_identity_observation option;
      error : string option;
    }
  | Setup_login_output of {
      epoch : Epoch.t;
      attempt : int;  (** the start whose stream printed it *)
      text : string;
      auth_url : External_url.t option;
      device_code : string option;
    }
  | Setup_login_input_ready of {
      epoch : Epoch.t;
      attempt : int;  (** the start whose stream acknowledged the input *)
      login_id : string option;
    }
  | Models_told of { epoch : Epoch.t; attempt : int; news : models_news }
      (** [attempt] is that of the {!Cmd.Stream_model_login} or
          {!Cmd.Stream_model_check} it answers. *)
  | Attachment_uploaded of {
      epoch : Epoch.t;
      target : Cmd.attachment_upload_target;
      filename : string option;
      result : (Wire_attachment.t, string) result;
    }
  | Inspector_image_fetched of {
      epoch : Epoch.t;
      url : string;
      result :
        ( string
          * (int * int) option
          * (Masc_tui_term.Png_decode.rgba_image, string) result option
        , string )
        result;
    }
