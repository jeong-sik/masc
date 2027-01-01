(** Prompt_names — SSOT for Prompt_registry template keys.

    Each key names the reader it addresses, and every key here has exactly one
    asset in config/prompts. *)

val keeper : string
(** The Keeper's standing rules. *)

val judge_decision : string
(** A model order chooses one declared label per question. *)

val judge_board : string
(** Relevance of one Board signal to one Keeper. *)

val judge_effect : string
(** Approve, deny, or escalate one exact Keeper external effect. Variables:
    [input_speaker], the text of {!judge_input_speaker}, [destination], the
    text of {!judge_destination} where a place is told, [keeper_instructions],
    the text of {!judge_keeper_instructions} where they are told, [results] and
    [read_text], each the first of two texts below or its [_unseen]. *)

val judge_effect_results : string
(** What the finished calls of the turn gave back, for a judge that is shown it
    ({!File_setting.judge_reads_instructions_and_results}). *)

val judge_effect_results_unseen : string
(** That it is not in the question, for a judge that is not. *)

val judge_effect_read_text : string
(** Where the judge of a call that waits because of someone else's text finds what
    the Keeper read in this turn, and the description of the called tool. *)

val judge_effect_read_text_unseen : string
(** That what the Keeper read is not in the question. *)

val judge_input_speaker : string
(** What the host's mark on a user message says about who sent it. The judges
    of {!judge_effect} and {!judge_tool_call} read the same marks, so both are
    told by this one text. *)

val judge_destination : string
(** What the host tells the same two judges of the place where a call leaves its
    words. A judge that is told no place does not get this text either. *)

val judge_keeper_instructions : string
(** What the Keeper's instructions say to the judge of {!judge_effect}, and what
    they leave open. A judge that is shown none does not get this text either. *)

val judge_tool_call : string
(** What a patch's judge is told before it judges one tool call. Variables:
    [instructions], the judge's own, [input_speaker] and [destination], as for
    {!judge_effect}, and [results], one of the two texts below. *)

val judge_tool_call_results : string
(** The finished calls of the turn, for a judge that is shown what they gave back. *)

val judge_tool_call_results_unseen : string
(** The finished calls of the turn, for a judge that is not. *)

val judge_tool_call_message : string
(** The call that a patch's judge is asked about. Variables: [turn], [call]. *)

val verification_system : string
(** Shared managed system contract for Task and Goal completion authorities. *)

val verification : string
(** Task completion review against the submitted evidence snapshot. *)

val goal_verification_proof : string
(** Review whether the value from the declared procedure reached the goal's measure. *)

val goal_verification_lookup : string
(** Describe the read-only lookup tools available to the Goal proof judge. *)

val goal_criterion_review_system : string
val patch_assistant_system : string
val goal_criterion_review_criterion : string

val verification_lookup_producer_evidence_only : string
val verification_lookup_producer_tree : string
val verification_lookup_producer_namespace : string
val verification_lookup_root_layout_empty : string
(** The line a readable-but-empty lookup root produces in the root layout. *)

val verification_lookup_producer_root_absent : string
(** The Task lookup section for a workspace producer with no playground tree:
    it names the tools that producer's review holds and says there is no tree
    under them. *)

val verification_contract : string

val verification_confirmation : string
(** Rendered into a completion question for a Task whose earlier rejection
    named flaws. Variables: [baseline_flaws], [new_flaws_section]. *)

val verification_confirmation_new_flaws : string
(** The flaws that rejections after the baseline named first. Variable:
    [new_flaws]. *)

val verification_required_evidence : string
val verification_evidence_posture_note_only : string
(** Rendered into a completion question whose fixed snapshot holds zero
    artifacts the judge can open — every item a note or an unusable
    reference. The clause that keeps note-only silence from reading as
    assent (task-785). *)

val verification_evidence_posture_usable : string
(** Rendered into a completion question whose snapshot holds [n] readable
    artifacts. Variable: [usable_artifact_count]. *)

val verification_image_evidence : string
(** Rendered into a completion question whose goal blocks carry
    binary image artifacts. Variable: [image_evidence_lines]. The lines are
    data assembled in code; the header prose lives in the template. *)

val keeper_observation_recovered_current_task : string
val keeper_observation_current_task_absent : string
val keeper_observation_current_task_absent_in_recovery : string
val keeper_observation_current_task_unobservable : string

val keeper_observation_rejected_digest_heading : string
val keeper_observation_rejected_digest_artifact_reference_row : string
val keeper_observation_rejected_digest_unstated_input_row : string
val keeper_observation_rejected_digest_row : string
(** The instruction attached to the skills named by the current task. *)

(** Goal success-criterion viability review: is the declared
    measure reachable in principle by its procedure? *)

(** The first part of every question a Memory writer asks. *)
val librarian_ask : string

(** A pending-input organization pass: the answer is the working contexts
    alone. *)
val librarian_working_context : string

(** The [working_contexts] writing rule rendered into the
    [working_contexts_rule] variable of [librarian.working_context]. *)
val librarian_working_contexts_rule : string

val workspace_memory_curator : string
val workspace_memory_search : string
val workspace_memory_reader : string
val keeper_memory_expand : string
val keeper_memory_evidence : string

val panel_judge : string
val panel_judge_output : string
val mcp_full : string
val mcp_managed_agent : string
val mcp_operator_remote : string
val mcp_seat : string

(** [GET /play/agent.md]: how an agent handed an invite link joins the seat.
    Variables: [mcp_url], [seat_url], [participants_url], [session_url],
    [screen_url], [room_url], [moves], [skills] (each Skill the DOS machine
    add-on publishes with its description and URL, or why there are none:
    [Server_play_skills.guide_section]). *)
val play_agent_guide : string

(** MCP [tool_help] prompt body pieces, rendered at [prompts/get] time.
    One slot per assembly piece in [config/prompts/mcp.tool_help.md];
    variables per slot: [focus_row] — [focus]; [tool_section] — [name],
    [short_description], [when_to_use]; [constraint_row] / [doc_ref_row] —
    [item]; [details_section] — [details_markdown]. *)

val mcp_tool_help_intro : string
val mcp_tool_help_focus_row : string
val mcp_tool_help_tool_section : string
val mcp_tool_help_constraint_row : string
val mcp_tool_help_details_section : string
val mcp_tool_help_docs_heading : string
val mcp_tool_help_doc_ref_row : string
val keeper_workspace : string
val keeper_identity : string

val keeper_worldview : string
(** What this world values, written by the operator. Every keeper in the
    world reads the same text. The distribution default says no value system
    is set and that each keeper's role decides. *)

val keeper_constitution : string
(** The norms this world's keepers wrote for themselves. Variable:
    [articles]. *)

val keeper_constitution_amendments : string
(** The end-context block that names the articles added and removed since
    the System's [<norms>] were rendered. Variable: [changes],
    the two sections below that have lines. *)

val keeper_constitution_amendments_added : string
val keeper_constitution_amendments_removed : string
(** The added and the removed articles, one line each. Variable: [articles]. *)

val keeper_constitution_current : string
(** Complete current norms when some articles are withheld. Variable: [articles]. *)

val keeper_available_skills : string
(** The Skills a Keeper sees and when to read one. Variables: [skills], one
    line each, and [unread], the line below or nothing. *)

val keeper_available_skills_unread : string
(** The Skill sources a turn did not read whole. Variable: [sources]. *)

val keeper_available_skills_none : string
(** What a Keeper that sees no Skill is told. Variable: [unread]. *)

val keeper_available_skills_settings_unread : string
(** What a Keeper is told when the [[skills]] settings could not be read. *)

val keeper_available_skills_search : string
(** What a Keeper is told when Skills are found by search, not listed.
    Variable: [unread]. *)

val keeper_tags_system_open : string
val keeper_tags_system_close : string
val keeper_tags_instructions_open : string
val keeper_tags_instructions_close : string
(** The structural tags wrapping the shared prefix and the keeper's role. *)

val keeper_tags_group_open : string
val keeper_tags_group_close : string
(** The tags wrapping the instructions of the group a keeper belongs to.
    Variable of the opening tag: [group_name]. *)

val keeper_group_goals : string
(** The group's declared references, independent of current progress.
    Variable: [goal_ids]. *)

val keeper_group_goal_scope : string
(** Explains the group annotation without listing the same IDs again. *)

val keeper_group_checks : string
(** The line in the group block that names the group's checks and how a
    member starts one. Variable: [check_names]. *)

val keeper_capability_probe : string
val lane_cli_probe_librarian_system : string
val lane_cli_probe_librarian_user : string
val lane_cli_probe_hitl_system : string
val lane_cli_probe_hitl_user : string
val keeper_antigravity_system_instructions_label : string
val keeper_antigravity_current_goal_label : string
val keeper_vision_output : string
val keeper_vision_request_header : string
val keeper_vision_extraction_query : string
val keeper_postcard_subject : string
val keeper_postcard_memory : string
val keeper_postcard_visit : string
val world_observer : string
(** The voice of the live World Memory view. *)

val world_observer_select : string
(** Select relevant records from the reader's visible catalog. *)

val world_observer_review : string
(** Check the narrative against the cited records in a fresh call. *)

val patchbay_lane_cover_image : string
val patchbay_lane_cover_motif_goal : string
val patchbay_lane_cover_motif_pipeline : string
val patchbay_lane_cover_motif_watch : string
val patchbay_lane_cover_motif_solo : string
val patchbay_lane_cover_motif_other : string
val runtime_verification_challenge : string
val keeper_context_direct_input_source : string
val keeper_context_input_entry_tag : string
val keeper_context_undelivered_reply : string
val keeper_context_earlier_run_cut_off : string
val keeper_context_cut_calls : string
val keeper_context_reply_delivery : string
val keeper_context_delegate_reply : string
val keeper_context_slack_drawing : string
val keeper_context_discord_drawing : string
val keeper_context_wake_slack_drawing : string
val keeper_context_wake_reply_delivery_operator_view : string
val keeper_context_wake_reply_delivery_posts_to_origin : string
val keeper_context_wake_reply_delivery_names_origin : string
val keeper_context_librarian_working : string
val keeper_context_librarian_empty_artifact : string
val keeper_context_librarian_empty : string
val keeper_context_librarian_unavailable : string
val keeper_context_librarian_recall : string
val keeper_context_librarian_preview : string
val keeper_codex_native_read : string
val keeper_antigravity_native_none : string
val keeper_official_client_resume : string
val keeper_side_question : string
val keeper_fork : string
val keeper_fork_panel : string
val keeper_fork_channel : string
val eval_calibration_few_shot : string
val eval_calibration_few_shot_example : string

val eval_calibration_few_shot_rejected_label : string
(** The label a divergence example carries when the human rejected what the
    evaluator approved. *)

(** Approval authority fragments. *)
val keeper_context_approval_authority_heading : string
val keeper_context_approval_authority_state_complete : string
val keeper_context_approval_authority_state_partial : string
val keeper_context_approval_authority_state_unavailable : string
val keeper_context_approval_authority_footer : string

(** {1 keeper.world.* — unified turn frame section prose}

    One marker group per section in [config/prompts/keeper.md]; each
    [### world.<group>.<marker>] slot registers as [keeper.world.<group>.<marker>]. The
    bare [keeper.world] key is a historical dashboard name only, never a
    prompt key. *)

val keeper_world_frame_frame : string

val keeper_world_frame_continues_rolled_over_turn : string
(** The line a turn that takes up a rolled-over turn gets after the frame
    preamble: the previous turn closed at the input limit, and the inputs
    below are the ones it received. *)

val keeper_world_frame_unchanged_sections : string
val keeper_world_frame_held_rows_sections : string
(** The line a resumed official-client session gets in place of the World State
    sections it already holds unchanged; [sections] names them. *)

val keeper_world_transcript_header : string
val keeper_world_transcript_intro : string
(** Durable direct-conversation transcript block, prepended to the quoted
    recent-conversation rows in the turn context. *)

val keeper_world_active_goals_unavailable : string
val keeper_world_active_goals_heading : string
val keeper_world_active_goals_criterion : string
val keeper_world_active_goals_review : string
val keeper_world_active_goals_measurement_not_recorded : string
val keeper_world_active_goals_measurement_reported : string
val keeper_world_active_goals_measurement_unavailable : string
val keeper_world_active_goals_verdict_passed : string
val keeper_world_active_goals_verdict_refuted : string
val keeper_world_active_goals_verdict_refuted_reason : string
val keeper_world_active_goals_verdict_cannot_be_judged : string
val keeper_world_active_goals_verdict_unavailable : string
(** One proof verdict line of a Goal Observations row: passed, refuted, a proof
    row no verifier can judge, or a ledger that could not be read. The refuted
    reason is its own line, on the rows of Goals a held Task is linked to. *)

val keeper_world_active_goals_row : string
val keeper_world_active_goals_row_untitled : string
val keeper_world_active_goals_yours_annotation : string
val keeper_world_active_goals_held_task_link_unreadable_annotation : string
val keeper_world_goal_observations_heading : string
val keeper_world_goal_observations_row : string
val keeper_world_goal_observations_awaiting_confirmation : string
val keeper_world_goals_awaiting_proof_heading : string
val keeper_world_goals_awaiting_proof_row : string
val keeper_world_current_task_heading_held : string
val keeper_world_current_task_heading_selected : string
val keeper_world_current_task_heading_submitted : string
val keeper_world_current_task_heading_recovery : string
val keeper_world_current_task_status_claimed : string
val keeper_world_current_task_status_in_progress : string
val keeper_world_current_task_status_awaiting_verification : string
val keeper_world_current_task_status_todo : string
val keeper_world_current_task_status_done : string
val keeper_world_current_task_status_cancelled : string
val keeper_world_current_task_row : string
val keeper_world_current_task_requirements : string
val keeper_world_current_task_requirements_omitted : string
val keeper_world_current_task_other_held : string
val keeper_world_current_task_handoff : string
val keeper_world_current_task_handoff_next_step : string
val keeper_world_current_task_handoff_evidence : string
val keeper_world_current_task_handoff_unreadable : string
val keeper_world_current_task_attribution_full : string
val keeper_world_current_task_attribution_who : string
val keeper_world_current_task_attribution_at : string
val keeper_world_current_task_attribution_none : string
val keeper_world_connected_surfaces_heading : string
val keeper_world_connected_surfaces_state_alive : string
val keeper_world_connected_surfaces_state_offline : string
val keeper_world_connected_surfaces_failure : string
val keeper_world_namespace_state_heading : string
val keeper_world_namespace_state_backlog_unreadable : string
val keeper_world_namespace_state_backlog_empty : string
val keeper_world_namespace_state_backlog_revision : string
val keeper_world_namespace_state_assignments : string
val keeper_world_namespace_state_reviews : string
val keeper_world_namespace_state_assignment_conflict : string
val keeper_world_namespace_state_unclaimed : string
val keeper_world_namespace_state_claimable : string
val keeper_world_namespace_state_claimable_rows : string
val keeper_world_namespace_state_claimable_more : string
val keeper_world_namespace_state_unclaimed_not_offered : string
val keeper_world_autonomous_trigger_heading : string
val keeper_world_autonomous_trigger_scheduler_scheduled : string
val keeper_world_autonomous_trigger_scheduler_reactive : string
val keeper_world_autonomous_trigger_reasons : string

val keeper_world_scheduled_automation_heading : string
val keeper_world_scheduled_automation_counts : string
val keeper_world_scheduled_automation_next_due : string
val keeper_world_scheduled_automation_attention_heading : string
val keeper_world_scheduled_automation_attention_note : string
val keeper_world_scheduled_wake_heading_single : string
val keeper_world_scheduled_wake_heading_multi : string
val keeper_world_scheduled_wake_intro : string
val keeper_world_scheduled_wake_redelivery_note : string
val keeper_world_scheduled_wake_redelivery_attempt : string
val keeper_world_scheduled_wake_redelivery_older : string
val keeper_world_completion_authority_heading : string
val keeper_world_completion_authority_intro : string
val keeper_world_review_follow_up : string
(** Current ownership and resubmission instructions, carried with the
    decision or with outstanding reviews after notification delivery. *)

val keeper_world_task_outcomes_heading : string
val keeper_world_task_outcomes_intro : string
val keeper_world_task_cancellations_heading : string
val keeper_world_task_cancellations_intro : string
val keeper_world_work_events_heading : string
val keeper_world_work_events_intro : string
val keeper_world_work_events_retries : string
val keeper_world_webhooks_received_intro : string
val keeper_world_own_recent_actions_omitted : string
val keeper_world_own_recent_actions_heading : string
val keeper_world_own_recent_actions_intro : string
val keeper_world_delegation_receipt_note : string
val keeper_world_own_recent_actions_turn_ok_row : string
val keeper_world_own_recent_actions_command_row : string
val keeper_world_own_recent_actions_omitted_commands : string
val keeper_world_own_recent_actions_turn_post_row : string
val keeper_world_own_recent_actions_turn_delegate_row : string
val keeper_world_own_recent_actions_turn_delegate_unconfirmed_row : string
val keeper_world_own_recent_actions_turn_rejected_row : string
val keeper_world_own_recent_actions_turn_rejected_detail_row : string
val keeper_world_own_recent_actions_turn_rejected_artifact_reference_row : string
val keeper_world_own_recent_actions_turn_rejected_unstated_input_row : string
val keeper_world_own_recent_actions_turn_deferred_row : string
val keeper_world_own_recent_actions_turn_unrecorded_row : string
val keeper_world_own_recent_actions_unavailable : string
val keeper_world_pending_messages_heading : string
val keeper_world_pending_messages_intro : string
val keeper_world_pending_messages_mention_row : string
val keeper_world_pending_messages_skipped : string
val keeper_world_pending_messages_scope_row : string
val keeper_world_own_board_posts_heading : string
val keeper_world_own_board_posts_intro : string
val keeper_world_board_activity_heading : string
val keeper_world_board_activity_intro : string
val keeper_world_fleet_messages_heading : string
val keeper_world_fleet_messages_intro : string
val keeper_world_fleet_messages_row : string

(** Event-row titles and previews, rendered at observation-creation time. *)

val keeper_world_event_rows_scheduled_wake_title : string
val keeper_world_event_rows_external_attention_title : string
val keeper_world_event_rows_owner_mention_title : string
val keeper_world_event_rows_ask_title : string
val keeper_world_event_rows_ask_skipped : string
val keeper_world_event_rows_completion_authority_title : string
val keeper_world_event_rows_completion_authority_preview : string
val keeper_world_event_rows_task_outcome_title : string
val keeper_world_event_rows_task_outcome_preview : string
val keeper_world_event_rows_task_cancelled_title : string
val keeper_world_event_rows_task_cancelled_preview : string
val keeper_world_event_rows_task_cancelled_no_reason : string

(** {1 Tool failure — what the model does next}

    One line per {!Tool_result.tool_failure_class}, appended by [Tool_bridge]
    to every failed tool result the model reads. The class is typed at the
    producer; only the sentence lives here, so the model never has to infer
    the class from the failure message. *)

val tool_failure_dependency_unavailable : string
val tool_failure_policy_rejection : string
val tool_failure_runtime_failure : string
val tool_failure_workflow_rejection : string
val tool_failure_operator_cancelled : string

(** Gate replay delivery wording — one key per replay evidence state and one
    per resolution path, following the keeper.observation.* precedent. The
    model-facing instruction lives in the template; the execution path only
    picks the key and supplies the evidence data. *)

val keeper_gate_replay_evidence_applied : string
val keeper_gate_replay_evidence_applied_with_warning : string
val keeper_gate_replay_evidence_failed : string
val keeper_gate_replay_evidence_indeterminate : string
val keeper_gate_replay_repair_required : string
val keeper_gate_replay_resolution_without_replay_outcome : string
val keeper_gate_replay_resolution_exact_input : string
val keeper_gate_replay_resolution_reviewed_call : string

(** HITL context-summary canonical output contract — the schema is data the
    caller supplies; the contract sentence lives in the template. Variable:
    [schema_json]. *)

val judge_effect_output_contract : string

(** {1 Tool help — shared fallback prose and markdown scaffold}

    Per-tool authored help lives in [config/tools/<name>.toml] [help]; these
    keys are the wording the derivation path renders for a tool without
    [help], plus the section scaffold every help entry's markdown shares. *)

val tool_help_prompt_hint_tool_help : string
val tool_help_when_to_use_tool_help : string
val tool_help_when_to_use_generic : string
val tool_help_constraint_hidden : string
val tool_help_short_description_empty : string

val tool_help_entry_header : string
(** Variables: [name], [short_description], [visibility], [lifecycle]. *)

val tool_help_entry_when_to_use : string
val tool_help_entry_key_constraints : string
val tool_help_entry_details : string
val tool_help_entry_docs : string
val tool_help_entry_prompt_hints : string
val tool_help_entry_examples : string
val tool_help_entry_alternatives : string
val tool_help_index_header : string

(** {1 Tool-result guidance keys}

    Each closed variant
    arm maps to exactly one key; the prose lives in the group file and the
    execution path only picks the variant and supplies the data. *)

(** keeper.tool_filesystem.* — Keeper filesystem tool-result wording
    ([Keeper_tool_filesystem_guidance.t]). *)

val keeper_tool_filesystem_offset_not_1_based : string
val keeper_tool_filesystem_limit_not_positive : string
val keeper_tool_filesystem_invalid_read_integer : string
val keeper_tool_filesystem_invalid_read_arguments : string
val keeper_tool_filesystem_available_cwds_partial : string
val keeper_tool_filesystem_checkout_scan_failed : string
val keeper_tool_filesystem_offset_beyond_window : string
val keeper_tool_filesystem_capability_unavailable : string
val keeper_tool_filesystem_publication_failed : string
val keeper_tool_filesystem_directory_publication_failed : string
val keeper_tool_filesystem_append_capability_failed : string
val keeper_tool_filesystem_append_incomplete : string
val keeper_tool_filesystem_recovery_lane_committed : string
val keeper_tool_filesystem_recovery_lane_effect_observed : string
val keeper_tool_filesystem_recovery_lane_not_executed : string
val keeper_tool_filesystem_recovery_lane_indeterminate : string
val keeper_tool_filesystem_recovery_lane_cleanup_detail : string
val keeper_tool_filesystem_gate_record_unavailable : string
val keeper_tool_filesystem_path_required : string
val keeper_tool_filesystem_patch_requires_old_string : string
val keeper_tool_filesystem_patch_target_missing : string
val keeper_tool_filesystem_patch_source_changed : string
val keeper_tool_filesystem_withdrawn_before_write : string

(** keeper.gate_cable.* — why a patch's tool cable did not let a call run.
    Variables: [patch] everywhere, [cable] or [judge] for who decided, and
    [reason] and [note] for what was said. *)

val keeper_gate_cable_changed : string
val keeper_gate_cable_closed : string
val keeper_gate_cable_stopped : string
val keeper_gate_cable_unjudged_call_withdrawn : string
val keeper_gate_cable_unjudged_every_model_resting : string
val keeper_gate_cable_unjudged_no_verdict : string
val keeper_gate_cable_unjudged_nobody_to_ask : string
val keeper_gate_cable_unread : string

(** keeper.gate_replay.* — one slot per replay resolution state; composed per
    state arm, never one shared template. *)

val keeper_gate_replay_resolution_consumed_without_outcome : string
val keeper_gate_replay_resolution_journal_unreadable : string
val keeper_gate_replay_resolution_absent : string
val keeper_gate_replay_resolution_rejected : string
val keeper_gate_replay_call_not_readable : string
val keeper_gate_replay_approval_input_drifted : string
val keeper_gate_replay_approval_consumption_mismatch : string
val keeper_gate_replay_replay_outcome_missing_after_restart : string
val keeper_gate_replay_replay_effect_raised : string
val keeper_gate_replay_background_start_not_authorized : string

(** subset_rewrite.* — the advice templates [Subset_rewrite.to_string]
    renders around the caller-supplied [because]. *)

val subset_rewrite_move_to_field : string

(** tool_guidance.* — generic cross-domain tool-result guidance, one arm of
    [Tool_guidance.t] per key. *)

val tool_guidance_broadcast_delivery_rejected : string
val tool_guidance_broadcast_content_required : string
val tool_guidance_workspace_message_delivery_rejected : string
val tool_guidance_post_execution_hook_failed : string
val tool_guidance_mcp_outcome_unknown : string
val tool_guidance_terminal_tool_completed : string
val tool_guidance_withdrawn_before_start : string
val tool_guidance_turn_ended_before_start : string
val tool_guidance_reject_verdict_requires_reason : string
val tool_guidance_reject_verdict_flaws_unusable : string
val tool_guidance_approve_verdict_takes_no_flaws : string
val tool_guidance_no_metrics_found_for_agent : string
val tool_guidance_invalid_agent_card_action : string

(** agent_core.* — templates the host installs into
    [Agent_core.Tool_guidance_text] at prompt-init time; agent_core itself
    stays config-free. *)

val agent_core_unknown_tool_not_found : string
val agent_core_unknown_tool_not_found_no_tools : string
val agent_core_unknown_tool_closest_registered : string
val agent_core_unknown_tool_extra_characters : string
val agent_core_unknown_tool_not_bare_with_closest : string
val agent_core_unknown_tool_not_bare : string
val keeper_context_memory_os_recall_digest_header : string
val keeper_context_memory_os_recall_digest_more : string
val keeper_context_memory_os_recall_still_current : string
(** The line a resumed official-client session gets in place of the rows of the
    listed facts it already holds; [memory_ids] names them. *)

val keeper_patch_walk_memory_header : string
val keeper_patch_walk_memory_more : string
val keeper_patch_walk_memory_empty : string
val keeper_patch_walk_review_message : string
val keeper_context_memory_os_recall_ordinary_empty : string
val keeper_context_memory_os_recall_ordinary_absent : string
val keeper_context_memory_os_recall_ordinary_unavailable : string
val keeper_context_memory_os_recall_source_summary : string
val keeper_context_memory_os_recall_source_absent : string
val keeper_context_memory_os_recall_source_unavailable : string
val keeper_context_memory_os_recall_retrieval_search : string
val keeper_context_memory_os_recall_retrieval_discoverable : string
val keeper_context_memory_os_recall_retrieval_unavailable : string
val keeper_context_memory_os_recall_lookup_scope : string
val keeper_context_memory_os_recall_disabled : string
val keeper_context_workspace_memory_available : string
val keeper_context_workspace_memory_retrieval_direct : string
val keeper_context_workspace_memory_retrieval_discoverable : string
val keeper_context_workspace_memory_retrieval_unavailable : string
val keeper_context_workspace_memory_retrieval_preview : string
val keeper_context_workspace_memory_unavailable : string
val keeper_context_workspace_memory_briefing_current : string
val keeper_context_workspace_memory_briefing_pending : string
val keeper_context_wiki_available : string
val keeper_context_wiki_retrieval_direct : string
val keeper_context_wiki_retrieval_discoverable : string
val keeper_context_wiki_retrieval_unavailable : string
val keeper_context_wiki_retrieval_preview : string
val keeper_context_wiki_unnamed_files : string
val keeper_context_wiki_unavailable : string
val keeper_context_shared_storage_available : string
val keeper_context_shared_storage_retrieval_direct : string
val keeper_context_shared_storage_retrieval_discoverable : string
val keeper_context_shared_storage_retrieval_preview : string

val candle_appraiser_grade : string

val candle_appraiser_relation : string

val candle_appraiser_weights : string

val keeper_world_recent_work : string

(* Managed judgment instructions and model-facing advice. *)
val judge_board_policy : string
val judge_board_system_one : string
val librarian_context_review : string
val skill_applicability : string
val skill_applicability_advice : string
val skill_applicability_unavailable : string
val skill_applicability_projection : string

val librarian_context_review_faithful : string
val librarian_context_review_needs_revision : string
val librarian_context_review_insufficient_evidence : string
val skill_applicability_applicable : string
val skill_applicability_not_applicable : string
val skill_applicability_insufficient_context : string
val judge_board_policy_relevant : string
val judge_board_policy_not_relevant : string
val judge_board_system_one_uncertain : string
