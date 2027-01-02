(** Prompt_names — SSOT for Prompt_registry template keys
    used by keeper modules.

    All keeper prompt lookups must reference these constants
    instead of string literals. *)

let keeper = "keeper"
let judge_decision = "judge.decision"
let judge_board = "judge.board"
let judge_effect = "judge.effect"
let judge_effect_results = "judge.effect.results"
let judge_effect_results_unseen = "judge.effect.results_unseen"
let judge_effect_read_text = "judge.effect.read_text"
let judge_effect_read_text_unseen = "judge.effect.read_text_unseen"
let judge_input_speaker = "judge.input_speaker"
let judge_destination = "judge.destination"
let judge_keeper_instructions = "judge.keeper_instructions"
let judge_tool_call = "judge.tool_call"
let judge_tool_call_results = "judge.tool_call.results"
let judge_tool_call_results_unseen = "judge.tool_call.results_unseen"
let judge_tool_call_message = "judge.tool_call.message"
let verification_system = "verification.system"
let verification = "verification"
let goal_verification_proof = "goal_verification.proof"
let goal_verification_lookup = "goal_verification.lookup"
let goal_criterion_review_system = "goal_criterion_review.system"
let patch_assistant_system = "patch-assistant.system"
let goal_criterion_review_criterion = "goal_criterion_review.criterion"

(* Review sections rendered as their own templates and injected into the review
   prompt. They live as files so the prose is editable and overridable through
   the operator layer, and so a code change cannot leave the instructions
   stale: [Anti_rationalization] supplies the data and picks the key, and holds
   no review prose of its own. *)
let verification_lookup_producer_evidence_only = "verification.lookup.producer_evidence_only"
let verification_lookup_producer_tree = "verification.lookup.producer_tree"
let verification_lookup_producer_namespace = "verification.lookup.producer_namespace"
let verification_lookup_root_layout_empty = "verification.lookup.root_layout_empty"

let verification_lookup_producer_root_absent =
  "verification.lookup.producer_root_absent"
;;
let verification_contract = "verification.contract"
let verification_confirmation = "verification.confirmation"
let verification_confirmation_new_flaws = "verification.confirmation.new_flaws"
let verification_required_evidence = "verification.required_evidence"

let verification_evidence_posture_note_only =
  "verification.evidence_posture.note_only"
;;

let verification_evidence_posture_usable =
  "verification.evidence_posture.usable"
;;

(* The image-evidence header for a review whose goal blocks carry
   binary image artifacts. The lines under it are data (reference + sha256 +
   media type) and are assembled in code; only the header prose lives here. *)
let verification_image_evidence = "verification.image_evidence"
;;

(* One key per typed degraded-observation state. Each names what the Keeper may
   and may not conclude from that state, which is prose about a data condition
   and belongs beside the other prompt text rather than inside the projection
   that detects it. *)
let keeper_observation_recovered_current_task =
  "keeper.observation.recovered_current_task"
;;

let keeper_observation_current_task_absent = "keeper.observation.current_task_absent"

let keeper_observation_current_task_absent_in_recovery =
  "keeper.observation.current_task_absent_in_recovery"
;;

let keeper_observation_current_task_unobservable =
  "keeper.observation.current_task_unobservable"
;;

let keeper_observation_rejected_digest_heading =
  "keeper.observation.rejected_digest_heading"
;;

let keeper_observation_rejected_digest_row = "keeper.observation.rejected_digest_row"

let keeper_observation_rejected_digest_artifact_reference_row =
  "keeper.observation.rejected_digest_artifact_reference_row"
;;

let keeper_observation_rejected_digest_unstated_input_row =
  "keeper.observation.rejected_digest_unstated_input_row"
;;

(* The question of the Memory writer's ask (RFC librarian-call-only-proposes
   §6.1): the first part of every question's text. *)
let librarian_ask = "librarian.ask"

let librarian_working_context = "librarian.working_context"
let librarian_working_contexts_rule = "librarian.working_contexts_rule"
let workspace_memory_curator = "workspace_memory_curator"
let workspace_memory_search = "workspace_memory_search"
let workspace_memory_reader = "workspace_memory_reader"
let keeper_memory_expand = "keeper_memory_expand"
let keeper_memory_evidence = "keeper_memory_evidence"

(* Runtime-owned instruction assets.  A caller may supply data to these
   templates, but the instruction wording itself never lives beside the
   execution path. *)
let panel_judge = "panel.judge"
let panel_judge_output = "panel.judge.output"
let mcp_full = "mcp.full"
let mcp_managed_agent = "mcp.managed_agent"
let mcp_operator_remote = "mcp.operator_remote"
let mcp_seat = "mcp.seat"
let play_agent_guide = "play.agent_guide"

(* MCP tool_help prompt body — one slot per assembly piece in
   config/prompts/mcp.tool_help.md, rendered by Mcp_prompt_surface when a
   client calls prompts/get. *)
let mcp_tool_help_intro = "mcp.tool_help.intro"
let mcp_tool_help_focus_row = "mcp.tool_help.focus_row"
let mcp_tool_help_tool_section = "mcp.tool_help.tool_section"
let mcp_tool_help_constraint_row = "mcp.tool_help.constraint_row"
let mcp_tool_help_details_section = "mcp.tool_help.details_section"
let mcp_tool_help_docs_heading = "mcp.tool_help.docs_heading"
let mcp_tool_help_doc_ref_row = "mcp.tool_help.doc_ref_row"
let keeper_workspace = "keeper.workspace"
let keeper_identity = "keeper.identity"

(* System-prompt assembly pieces: the operator's worldview, the world's own
   articles, and the structural tags that wrap the shared prefix and the
   keeper's role. *)
let keeper_worldview = "keeper.worldview"
let keeper_constitution = "keeper.constitution"
let keeper_constitution_amendments = "keeper.constitution_amendments"
let keeper_constitution_amendments_added = "keeper.constitution_amendments.added"
let keeper_constitution_amendments_removed = "keeper.constitution_amendments.removed"
let keeper_constitution_current = "keeper.constitution_current"
let keeper_available_skills = "keeper.available_skills"
let keeper_available_skills_unread = "keeper.available_skills.unread"
let keeper_available_skills_none = "keeper.available_skills.none"
let keeper_available_skills_settings_unread = "keeper.available_skills.settings_unread"
let keeper_available_skills_search = "keeper.available_skills.search"
let keeper_tags_system_open = "keeper.tags.system_open"
let keeper_tags_system_close = "keeper.tags.system_close"
let keeper_tags_instructions_open = "keeper.tags.instructions_open"
let keeper_tags_instructions_close = "keeper.tags.instructions_close"
let keeper_tags_group_open = "keeper.tags.group_open"
let keeper_tags_group_close = "keeper.tags.group_close"
let keeper_group_goals = "keeper.group_goals"
let keeper_group_goal_scope = "keeper.group_goal_scope"
let keeper_group_checks = "keeper.group_checks"
let keeper_capability_probe = "keeper.capability_probe"
let lane_cli_probe_librarian_system = "lane_cli_probe.librarian.system"
let lane_cli_probe_librarian_user = "lane_cli_probe.librarian.user"
let lane_cli_probe_hitl_system = "lane_cli_probe.hitl.system"
let lane_cli_probe_hitl_user = "lane_cli_probe.hitl.user"
let keeper_antigravity_system_instructions_label = "keeper.antigravity.system_instructions_label"
let keeper_antigravity_current_goal_label = "keeper.antigravity.current_goal_label"
let keeper_vision_output = "keeper.vision.output"
let keeper_vision_request_header = "keeper.vision.request_header"
let keeper_vision_extraction_query = "keeper.vision.extraction_query"
let keeper_postcard_subject = "keeper.postcard.subject"
let keeper_postcard_memory = "keeper.postcard.memory"
let keeper_postcard_visit = "keeper.postcard.visit"
let world_observer = "world_observer"
let world_observer_select = "world_observer_select"
let world_observer_review = "world_observer_review"
let patchbay_lane_cover_image = "patchbay.lane_cover.image"
let patchbay_lane_cover_motif_goal = "patchbay.lane_cover.motif.goal"
let patchbay_lane_cover_motif_pipeline = "patchbay.lane_cover.motif.pipeline"
let patchbay_lane_cover_motif_watch = "patchbay.lane_cover.motif.watch"
let patchbay_lane_cover_motif_solo = "patchbay.lane_cover.motif.solo"
let patchbay_lane_cover_motif_other = "patchbay.lane_cover.motif.other"
let runtime_verification_challenge = "runtime_verification.challenge"
let keeper_context_direct_input_source = "keeper.context.direct_input_source"
let keeper_context_input_entry_tag = "keeper.context.input_entry_tag"
let keeper_context_undelivered_reply = "keeper.context.undelivered_reply"
let keeper_context_earlier_run_cut_off = "keeper.context.earlier_run_cut_off"
let keeper_context_cut_calls = "keeper.context.cut_calls"
let keeper_context_reply_delivery = "keeper.context.reply_delivery"
let keeper_context_delegate_reply = "keeper.context.delegate_reply"
let keeper_context_slack_drawing = "keeper.context.slack_drawing"
let keeper_context_discord_drawing = "keeper.context.discord_drawing"
let keeper_context_wake_slack_drawing = "keeper.context.wake_slack_drawing"
let keeper_context_wake_reply_delivery_operator_view =
  "keeper.context.wake_reply_delivery_operator_view"
let keeper_context_wake_reply_delivery_posts_to_origin =
  "keeper.context.wake_reply_delivery_posts_to_origin"
let keeper_context_wake_reply_delivery_names_origin =
  "keeper.context.wake_reply_delivery_names_origin"
let keeper_context_librarian_working = "keeper.context.librarian_working"
let keeper_context_librarian_empty_artifact = "keeper.context.librarian_empty_artifact"
let keeper_context_librarian_empty = "keeper.context.librarian_empty"
let keeper_context_librarian_unavailable = "keeper.context.librarian_unavailable"
let keeper_context_librarian_recall = "keeper.context.librarian_recall"
let keeper_context_librarian_preview = "keeper.context.librarian_preview"
let keeper_codex_native_read = "keeper.codex.native_read"
let keeper_antigravity_native_none = "keeper.antigravity.native_none"
let keeper_official_client_resume = "keeper.official_client.resume"

let keeper_side_question = "keeper.side_question"
let keeper_fork = "keeper.fork"
let keeper_fork_panel = "keeper.fork.panel"
let keeper_fork_channel = "keeper.fork.channel"

let eval_calibration_few_shot = "eval.calibration.few_shot"
let eval_calibration_few_shot_example = "eval.calibration.few_shot.example"

(* The label a divergence example carries when the human rejected what the
   evaluator approved. *)
let eval_calibration_few_shot_rejected_label = "eval.calibration.few_shot.rejected_label"

(* Approval authority — the same split, so the state wording is an
   operator surface rather than an OCaml literal. *)
let keeper_context_approval_authority_heading = "keeper.context.approval_authority.heading"
let keeper_context_approval_authority_state_complete = "keeper.context.approval_authority.state.complete"
let keeper_context_approval_authority_state_partial = "keeper.context.approval_authority.state.partial"
let keeper_context_approval_authority_state_unavailable = "keeper.context.approval_authority.state.unavailable"
let keeper_context_approval_authority_footer = "keeper.context.approval_authority.footer"

(* keeper.world.* — the unified turn frame's section prose. One marker group per
   Keeper_context_layers section (plus the frame preamble and the observation
   event rows); each [### world.<group>.<marker>] slot in config/prompts/keeper.md
   registers as keeper.world.<group>.<marker>. The bare [keeper.world] key is a
   historical dashboard name only — never a prompt key. *)
let keeper_world_frame_frame = "keeper.world.frame.frame"

(* The line a turn that takes up a rolled-over turn gets after the frame
   preamble (RFC turn-rolls-over-when-one-turn-overflows-the-window, D4). *)
let keeper_world_frame_continues_rolled_over_turn =
  "keeper.world.frame.continues_rolled_over_turn"

(* The line a resumed official-client session gets in place of the World State
   sections it already holds unchanged. *)
let keeper_world_frame_unchanged_sections = "keeper.world.frame.unchanged_sections"

(* The line a resumed official-client session gets after the World State
   sections it was sent in part: only their rows new since its latest copy. *)
let keeper_world_frame_held_rows_sections = "keeper.world.frame.held_rows_sections"

(* Durable direct-conversation transcript block, prepended to the quoted
   recent-conversation rows in the turn context. *)
let keeper_world_transcript_header = "keeper.world.transcript.header"
let keeper_world_transcript_intro = "keeper.world.transcript.intro"

let keeper_world_active_goals_unavailable = "keeper.world.active_goals.unavailable"
let keeper_world_active_goals_heading = "keeper.world.active_goals.heading"
let keeper_world_active_goals_criterion = "keeper.world.active_goals.criterion"
let keeper_world_active_goals_review = "keeper.world.active_goals.review"
let keeper_world_active_goals_measurement_not_recorded =
  "keeper.world.active_goals.measurement_not_recorded"
let keeper_world_active_goals_measurement_reported =
  "keeper.world.active_goals.measurement_reported"
let keeper_world_active_goals_measurement_unavailable =
  "keeper.world.active_goals.measurement_unavailable"
let keeper_world_active_goals_verdict_passed = "keeper.world.active_goals.verdict_passed"
let keeper_world_active_goals_verdict_refuted = "keeper.world.active_goals.verdict_refuted"
let keeper_world_active_goals_verdict_refuted_reason =
  "keeper.world.active_goals.verdict_refuted_reason"
let keeper_world_active_goals_verdict_cannot_be_judged =
  "keeper.world.active_goals.verdict_cannot_be_judged"
let keeper_world_active_goals_verdict_unavailable =
  "keeper.world.active_goals.verdict_unavailable"
let keeper_world_active_goals_row = "keeper.world.active_goals.row"
let keeper_world_active_goals_row_untitled = "keeper.world.active_goals.row_untitled"

let keeper_world_active_goals_yours_annotation =
  "keeper.world.active_goals.yours_annotation"
;;

let keeper_world_active_goals_held_task_link_unreadable_annotation =
  "keeper.world.active_goals.held_task_link_unreadable_annotation"
;;

let keeper_world_goal_observations_heading = "keeper.world.goal_observations.heading"
let keeper_world_goal_observations_row = "keeper.world.goal_observations.row"
let keeper_world_goal_observations_awaiting_confirmation = "keeper.world.goal_observations.awaiting_confirmation"
let keeper_world_goals_awaiting_proof_heading = "keeper.world.goals_awaiting_proof.heading"
let keeper_world_goals_awaiting_proof_row = "keeper.world.goals_awaiting_proof.row"

let keeper_world_current_task_heading_held = "keeper.world.current_task.heading.held"

let keeper_world_current_task_heading_selected = "keeper.world.current_task.heading.selected"

let keeper_world_current_task_heading_submitted =
  "keeper.world.current_task.heading.submitted"
;;

let keeper_world_current_task_heading_recovery =
  "keeper.world.current_task.heading.recovery"
;;

let keeper_world_current_task_status_claimed = "keeper.world.current_task.status.claimed"

let keeper_world_current_task_status_in_progress =
  "keeper.world.current_task.status.in_progress"
;;

let keeper_world_current_task_status_awaiting_verification =
  "keeper.world.current_task.status.awaiting_verification"
;;

let keeper_world_current_task_status_todo = "keeper.world.current_task.status.todo"
let keeper_world_current_task_status_done = "keeper.world.current_task.status.done"

let keeper_world_current_task_status_cancelled =
  "keeper.world.current_task.status.cancelled"
;;

let keeper_world_current_task_row = "keeper.world.current_task.row"
let keeper_world_current_task_requirements = "keeper.world.current_task.requirements"
let keeper_world_current_task_requirements_omitted = "keeper.world.current_task.requirements_omitted"
let keeper_world_current_task_other_held = "keeper.world.current_task.other_held"
let keeper_world_current_task_handoff = "keeper.world.current_task.handoff"

let keeper_world_current_task_handoff_next_step =
  "keeper.world.current_task.handoff_next_step"
;;

let keeper_world_current_task_handoff_evidence =
  "keeper.world.current_task.handoff_evidence"
;;

let keeper_world_current_task_handoff_unreadable =
  "keeper.world.current_task.handoff_unreadable"
;;

let keeper_world_current_task_attribution_full =
  "keeper.world.current_task.attribution.full"
;;

let keeper_world_current_task_attribution_who =
  "keeper.world.current_task.attribution.who"
;;

let keeper_world_current_task_attribution_at = "keeper.world.current_task.attribution.at"

let keeper_world_current_task_attribution_none =
  "keeper.world.current_task.attribution.none"
;;

let keeper_world_connected_surfaces_heading = "keeper.world.connected_surfaces.heading"

let keeper_world_connected_surfaces_state_alive =
  "keeper.world.connected_surfaces.state.alive"
;;

let keeper_world_connected_surfaces_state_offline =
  "keeper.world.connected_surfaces.state.offline"
;;

let keeper_world_connected_surfaces_failure = "keeper.world.connected_surfaces.failure"
let keeper_world_namespace_state_heading = "keeper.world.namespace_state.heading"

let keeper_world_namespace_state_backlog_unreadable =
  "keeper.world.namespace_state.backlog_unreadable"
;;

let keeper_world_namespace_state_backlog_empty =
  "keeper.world.namespace_state.backlog_empty"
;;

let keeper_world_namespace_state_backlog_revision =
  "keeper.world.namespace_state.backlog_revision"
;;

let keeper_world_namespace_state_assignments = "keeper.world.namespace_state.assignments"
let keeper_world_namespace_state_reviews = "keeper.world.namespace_state.reviews"
let keeper_world_namespace_state_assignment_conflict =
  "keeper.world.namespace_state.assignment_conflict"
;;
let keeper_world_namespace_state_unclaimed = "keeper.world.namespace_state.unclaimed"
let keeper_world_namespace_state_claimable = "keeper.world.namespace_state.claimable"

let keeper_world_namespace_state_claimable_rows =
  "keeper.world.namespace_state.claimable_rows"
;;

let keeper_world_namespace_state_claimable_more =
  "keeper.world.namespace_state.claimable_more"
;;

let keeper_world_namespace_state_unclaimed_not_offered =
  "keeper.world.namespace_state.unclaimed_not_offered"
;;

let keeper_world_autonomous_trigger_heading = "keeper.world.autonomous_trigger.heading"

let keeper_world_autonomous_trigger_scheduler_scheduled =
  "keeper.world.autonomous_trigger.scheduler_scheduled"
;;

let keeper_world_autonomous_trigger_scheduler_reactive =
  "keeper.world.autonomous_trigger.scheduler_reactive"
;;

let keeper_world_autonomous_trigger_reasons = "keeper.world.autonomous_trigger.reasons"

let keeper_world_scheduled_automation_heading =
  "keeper.world.scheduled_automation.heading"
;;

let keeper_world_scheduled_automation_counts = "keeper.world.scheduled_automation.counts"

let keeper_world_scheduled_automation_next_due =
  "keeper.world.scheduled_automation.next_due"
;;

let keeper_world_scheduled_automation_attention_heading =
  "keeper.world.scheduled_automation.attention_heading"
;;

let keeper_world_scheduled_automation_attention_note =
  "keeper.world.scheduled_automation.attention_note"
;;

let keeper_world_scheduled_wake_heading_single =
  "keeper.world.scheduled_wake.heading_single"
;;

let keeper_world_scheduled_wake_heading_multi =
  "keeper.world.scheduled_wake.heading_multi"
;;

let keeper_world_scheduled_wake_intro = "keeper.world.scheduled_wake.intro"

let keeper_world_scheduled_wake_redelivery_note =
  "keeper.world.scheduled_wake.redelivery_note"
;;

let keeper_world_scheduled_wake_redelivery_attempt =
  "keeper.world.scheduled_wake.redelivery_attempt"
;;

let keeper_world_scheduled_wake_redelivery_older =
  "keeper.world.scheduled_wake.redelivery_older"
;;

let keeper_world_completion_authority_heading =
  "keeper.world.completion_authority.heading"
;;

let keeper_world_completion_authority_intro = "keeper.world.completion_authority.intro"
let keeper_world_review_follow_up = "keeper.world.review_follow_up"
let keeper_world_task_outcomes_heading = "keeper.world.task_outcomes.heading"
let keeper_world_task_outcomes_intro = "keeper.world.task_outcomes.intro"
let keeper_world_task_cancellations_heading = "keeper.world.task_cancellations.heading"
let keeper_world_task_cancellations_intro = "keeper.world.task_cancellations.intro"
let keeper_world_work_events_heading = "keeper.world.work_events.heading"
let keeper_world_work_events_intro = "keeper.world.work_events.intro"
let keeper_world_work_events_retries = "keeper.world.work_events.retries"
let keeper_world_webhooks_received_intro = "keeper.world.webhooks_received.intro"
let keeper_world_own_recent_actions_omitted = "keeper.world.own_recent_actions.omitted"
let keeper_world_own_recent_actions_heading = "keeper.world.own_recent_actions.heading"
let keeper_world_own_recent_actions_intro = "keeper.world.own_recent_actions.intro"
let keeper_world_delegation_receipt_note = "keeper.world.delegation_receipt_note"

let keeper_world_own_recent_actions_turn_ok_row =
  "keeper.world.own_recent_actions.turn_ok_row"
;;

let keeper_world_own_recent_actions_command_row =
  "keeper.world.own_recent_actions.command_row"
;;

let keeper_world_own_recent_actions_omitted_commands =
  "keeper.world.own_recent_actions.omitted_commands"
;;

let keeper_world_own_recent_actions_turn_post_row =
  "keeper.world.own_recent_actions.turn_post_row"
;;

let keeper_world_own_recent_actions_turn_delegate_row =
  "keeper.world.own_recent_actions.turn_delegate_row"
;;

let keeper_world_own_recent_actions_turn_delegate_unconfirmed_row =
  "keeper.world.own_recent_actions.turn_delegate_unconfirmed_row"
;;

let keeper_world_own_recent_actions_turn_rejected_row =
  "keeper.world.own_recent_actions.turn_rejected_row"
;;

let keeper_world_own_recent_actions_turn_rejected_detail_row =
  "keeper.world.own_recent_actions.turn_rejected_detail_row"
;;

let keeper_world_own_recent_actions_turn_rejected_artifact_reference_row =
  "keeper.world.own_recent_actions.turn_rejected_artifact_reference_row"
;;

let keeper_world_own_recent_actions_turn_rejected_unstated_input_row =
  "keeper.world.own_recent_actions.turn_rejected_unstated_input_row"
;;

let keeper_world_own_recent_actions_turn_deferred_row =
  "keeper.world.own_recent_actions.turn_deferred_row"
;;

let keeper_world_own_recent_actions_turn_unrecorded_row =
  "keeper.world.own_recent_actions.turn_unrecorded_row"
;;

let keeper_world_own_recent_actions_unavailable =
  "keeper.world.own_recent_actions.unavailable"
;;

let keeper_world_pending_messages_heading = "keeper.world.pending_messages.heading"
let keeper_world_pending_messages_intro = "keeper.world.pending_messages.intro"

let keeper_world_pending_messages_mention_row =
  "keeper.world.pending_messages.mention_row"
;;

let keeper_world_pending_messages_skipped = "keeper.world.pending_messages.skipped"
let keeper_world_pending_messages_scope_row = "keeper.world.pending_messages.scope_row"
let keeper_world_own_board_posts_heading = "keeper.world.own_board_posts.heading"
let keeper_world_own_board_posts_intro = "keeper.world.own_board_posts.intro"
let keeper_world_board_activity_heading = "keeper.world.board_activity.heading"
let keeper_world_board_activity_intro = "keeper.world.board_activity.intro"
let keeper_world_fleet_messages_heading = "keeper.world.fleet_messages.heading"
let keeper_world_fleet_messages_intro = "keeper.world.fleet_messages.intro"
let keeper_world_fleet_messages_row = "keeper.world.fleet_messages.row"

(* Event-row titles and previews, rendered when the observation is created
   rather than when the prompt is assembled. *)
let keeper_world_event_rows_scheduled_wake_title =
  "keeper.world.event_rows.scheduled_wake_title"
;;

let keeper_world_event_rows_external_attention_title =
  "keeper.world.event_rows.external_attention_title"
;;

let keeper_world_event_rows_owner_mention_title =
  "keeper.world.event_rows.owner_mention_title"
;;

let keeper_world_event_rows_ask_title = "keeper.world.event_rows.ask_title"
let keeper_world_event_rows_ask_skipped = "keeper.world.event_rows.ask_skipped"

let keeper_world_event_rows_completion_authority_title =
  "keeper.world.event_rows.completion_authority_title"
;;

let keeper_world_event_rows_completion_authority_preview =
  "keeper.world.event_rows.completion_authority_preview"
;;

let keeper_world_event_rows_task_outcome_title =
  "keeper.world.event_rows.task_outcome_title"
;;

let keeper_world_event_rows_task_outcome_preview =
  "keeper.world.event_rows.task_outcome_preview"
;;

let keeper_world_event_rows_task_cancelled_title =
  "keeper.world.event_rows.task_cancelled_title"
;;

let keeper_world_event_rows_task_cancelled_preview =
  "keeper.world.event_rows.task_cancelled_preview"
;;

let keeper_world_event_rows_task_cancelled_no_reason =
  "keeper.world.event_rows.task_cancelled_no_reason"
;;

(* Tool failure next-move sentences, one per Tool_result.tool_failure_class. *)
let tool_failure_dependency_unavailable = "tool_failure.dependency_unavailable"
let tool_failure_policy_rejection = "tool_failure.policy_rejection"
let tool_failure_runtime_failure = "tool_failure.runtime_failure"
let tool_failure_workflow_rejection = "tool_failure.workflow_rejection"
let tool_failure_operator_cancelled = "tool_failure.operator_cancelled"

(* Gate replay delivery wording — one key per replay evidence state and one
   per resolution path, following the keeper.observation.* precedent. The
   model-facing instruction lives in the template; the execution path only
   picks the key and supplies the evidence data. *)
let keeper_gate_replay_evidence_applied = "keeper.gate_replay.evidence.applied"

let keeper_gate_replay_evidence_applied_with_warning =
  "keeper.gate_replay.evidence.applied_with_warning"
;;

let keeper_gate_replay_evidence_failed = "keeper.gate_replay.evidence.failed"

let keeper_gate_replay_evidence_indeterminate =
  "keeper.gate_replay.evidence.indeterminate"
;;

let keeper_gate_replay_repair_required = "keeper.gate_replay.repair_required"

let keeper_gate_replay_resolution_without_replay_outcome =
  "keeper.gate_replay.resolution_without_replay_outcome"
;;

let keeper_gate_replay_resolution_exact_input =
  "keeper.gate_replay.resolution_exact_input"
;;

let keeper_gate_replay_resolution_reviewed_call =
  "keeper.gate_replay.resolution_reviewed_call"
;;

(* HITL context-summary canonical output contract — the schema is data the
   caller supplies; the contract sentence lives in the template. *)
let judge_effect_output_contract = "judge.effect.output_contract"

(* Tool-help registry fallback prose and markdown scaffold — shared wording,
   not per-tool data (per-tool authored help lives in config/tools/<name>.toml
   [help]). The derivation path for a tool without [help] renders these; the
   execution path only picks the key and supplies the entry data. *)
let tool_help_prompt_hint_tool_help = "tool_help.prompt_hint.tool_help"
let tool_help_when_to_use_tool_help = "tool_help.when_to_use.tool_help"
let tool_help_when_to_use_generic = "tool_help.when_to_use.generic"
let tool_help_constraint_hidden = "tool_help.constraint.hidden"
let tool_help_short_description_empty = "tool_help.short_description.empty"
let tool_help_entry_header = "tool_help.entry.header"
let tool_help_entry_when_to_use = "tool_help.entry.when_to_use"
let tool_help_entry_key_constraints = "tool_help.entry.key_constraints"
let tool_help_entry_details = "tool_help.entry.details"
let tool_help_entry_docs = "tool_help.entry.docs"
let tool_help_entry_prompt_hints = "tool_help.entry.prompt_hints"
let tool_help_entry_examples = "tool_help.entry.examples"
let tool_help_entry_alternatives = "tool_help.entry.alternatives"
let tool_help_index_header = "tool_help.index.header"

(* Tool-result guidance:
   each closed variant arm maps to exactly one key here; the prose lives in
   the group file, and the execution path only picks the variant and supplies
   the data. *)

(* keeper.tool_filesystem.* — Keeper filesystem tool-result wording
   (Keeper_tool_filesystem_guidance.t). *)
let keeper_tool_filesystem_offset_not_1_based =
  "keeper.tool_filesystem.offset_not_1_based"
;;

let keeper_tool_filesystem_limit_not_positive =
  "keeper.tool_filesystem.limit_not_positive"
;;

let keeper_tool_filesystem_invalid_read_integer =
  "keeper.tool_filesystem.invalid_read_integer"
;;

let keeper_tool_filesystem_invalid_read_arguments =
  "keeper.tool_filesystem.invalid_read_arguments"
;;

let keeper_tool_filesystem_available_cwds_partial =
  "keeper.tool_filesystem.available_cwds_partial"
;;

let keeper_tool_filesystem_checkout_scan_failed =
  "keeper.tool_filesystem.checkout_scan_failed"
;;

let keeper_tool_filesystem_offset_beyond_window =
  "keeper.tool_filesystem.offset_beyond_window"
;;

;;

let keeper_tool_filesystem_capability_unavailable =
  "keeper.tool_filesystem.capability_unavailable"
;;

let keeper_tool_filesystem_publication_failed =
  "keeper.tool_filesystem.publication_failed"
;;

let keeper_tool_filesystem_directory_publication_failed =
  "keeper.tool_filesystem.directory_publication_failed"
;;

let keeper_tool_filesystem_append_capability_failed =
  "keeper.tool_filesystem.append_capability_failed"
;;

let keeper_tool_filesystem_append_incomplete = "keeper.tool_filesystem.append_incomplete"

let keeper_tool_filesystem_recovery_lane_committed =
  "keeper.tool_filesystem.recovery_lane_committed"
;;

let keeper_tool_filesystem_recovery_lane_effect_observed =
  "keeper.tool_filesystem.recovery_lane_effect_observed"
;;

let keeper_tool_filesystem_recovery_lane_not_executed =
  "keeper.tool_filesystem.recovery_lane_not_executed"
;;

let keeper_tool_filesystem_recovery_lane_indeterminate =
  "keeper.tool_filesystem.recovery_lane_indeterminate"
;;

let keeper_tool_filesystem_recovery_lane_cleanup_detail =
  "keeper.tool_filesystem.recovery_lane_cleanup_detail"
;;

let keeper_tool_filesystem_gate_record_unavailable =
  "keeper.tool_filesystem.gate_record_unavailable"
;;

let keeper_tool_filesystem_path_required = "keeper.tool_filesystem.path_required"

let keeper_tool_filesystem_patch_requires_old_string =
  "keeper.tool_filesystem.patch_requires_old_string"
;;

let keeper_tool_filesystem_patch_target_missing =
  "keeper.tool_filesystem.patch_target_missing"
;;

let keeper_tool_filesystem_patch_source_changed =
  "keeper.tool_filesystem.patch_source_changed"
;;

let keeper_tool_filesystem_withdrawn_before_write =
  "keeper.tool_filesystem.withdrawn_before_write"
;;

(* keeper.gate_cable.* — why a patch's tool cable did not let a call run. *)
let keeper_gate_cable_changed = "keeper.gate_cable.changed"
let keeper_gate_cable_closed = "keeper.gate_cable.closed"
let keeper_gate_cable_stopped = "keeper.gate_cable.stopped"
let keeper_gate_cable_unjudged_call_withdrawn = "keeper.gate_cable.unjudged.call_withdrawn"
let keeper_gate_cable_unjudged_every_model_resting =
  "keeper.gate_cable.unjudged.every_model_resting"
let keeper_gate_cable_unjudged_no_verdict = "keeper.gate_cable.unjudged.no_verdict"
let keeper_gate_cable_unjudged_nobody_to_ask = "keeper.gate_cable.unjudged.nobody_to_ask"
let keeper_gate_cable_unread = "keeper.gate_cable.unread"

(* keeper.gate_replay.* — one slot per replay resolution state; composed per
   state arm, never one shared template. *)
let keeper_gate_replay_resolution_consumed_without_outcome =
  "keeper.gate_replay.resolution_consumed_without_outcome"
;;

let keeper_gate_replay_resolution_journal_unreadable =
  "keeper.gate_replay.resolution_journal_unreadable"
;;

let keeper_gate_replay_resolution_absent = "keeper.gate_replay.resolution_absent"

let keeper_gate_replay_resolution_rejected = "keeper.gate_replay.resolution_rejected"
let keeper_gate_replay_call_not_readable = "keeper.gate_replay.call_not_readable"

let keeper_gate_replay_approval_input_drifted =
  "keeper.gate_replay.approval_input_drifted"
;;

let keeper_gate_replay_approval_consumption_mismatch =
  "keeper.gate_replay.approval_consumption_mismatch"
;;

let keeper_gate_replay_replay_outcome_missing_after_restart =
  "keeper.gate_replay.replay_outcome_missing_after_restart"
;;

let keeper_gate_replay_replay_effect_raised = "keeper.gate_replay.replay_effect_raised"

let keeper_gate_replay_background_start_not_authorized =
  "keeper.gate_replay.background_start_not_authorized"
;;

(* subset_rewrite.* — the advice templates [Subset_rewrite.to_string]
   renders around the caller-supplied [because]. *)
let subset_rewrite_move_to_field = "subset_rewrite.move_to_field"

(* tool_guidance.* — generic cross-domain tool-result guidance, one arm of
   [Tool_guidance.t] per key. *)
let tool_guidance_broadcast_delivery_rejected =
  "tool_guidance.broadcast_delivery_rejected"
;;

let tool_guidance_broadcast_content_required = "tool_guidance.broadcast_content_required"

let tool_guidance_workspace_message_delivery_rejected =
  "tool_guidance.workspace_message_delivery_rejected"
;;

let tool_guidance_post_execution_hook_failed = "tool_guidance.post_execution_hook_failed"
let tool_guidance_mcp_outcome_unknown = "tool_guidance.mcp_outcome_unknown"
let tool_guidance_terminal_tool_completed = "tool_guidance.terminal_tool_completed"
let tool_guidance_withdrawn_before_start = "tool_guidance.withdrawn_before_start"
let tool_guidance_turn_ended_before_start = "tool_guidance.turn_ended_before_start"

let tool_guidance_reject_verdict_requires_reason =
  "tool_guidance.reject_verdict_requires_reason"
;;

let tool_guidance_reject_verdict_flaws_unusable =
  "tool_guidance.reject_verdict_flaws_unusable"
;;

let tool_guidance_approve_verdict_takes_no_flaws =
  "tool_guidance.approve_verdict_takes_no_flaws"
;;

let tool_guidance_no_metrics_found_for_agent = "tool_guidance.no_metrics_found_for_agent"
let tool_guidance_invalid_agent_card_action = "tool_guidance.invalid_agent_card_action"

(* agent_core.* — templates the host installs into
   [Agent_core.Tool_guidance_text] at prompt-init time; agent_core itself
   stays config-free. *)
let agent_core_unknown_tool_not_found = "agent_core.unknown_tool.not_found"

let agent_core_unknown_tool_not_found_no_tools =
  "agent_core.unknown_tool.not_found_no_tools"
;;

let agent_core_unknown_tool_closest_registered =
  "agent_core.unknown_tool.closest_registered"
;;

let agent_core_unknown_tool_extra_characters = "agent_core.unknown_tool.extra_characters"

let agent_core_unknown_tool_not_bare_with_closest =
  "agent_core.unknown_tool.not_bare_with_closest"
;;

let agent_core_unknown_tool_not_bare = "agent_core.unknown_tool.not_bare"
let keeper_context_memory_os_recall_digest_header = "keeper.context.memory_os_recall.digest_header"
let keeper_context_memory_os_recall_digest_more = "keeper.context.memory_os_recall.digest_more"
let keeper_context_memory_os_recall_still_current = "keeper.context.memory_os_recall.still_current"
let keeper_patch_walk_memory_header = "keeper.patch_walk_memory.header"
let keeper_patch_walk_memory_more = "keeper.patch_walk_memory.more"
let keeper_patch_walk_memory_empty = "keeper.patch_walk_memory.empty"
let keeper_patch_walk_review_message = "keeper.patch_walk_review.message"
let keeper_context_memory_os_recall_ordinary_empty = "keeper.context.memory_os_recall.ordinary_empty"
let keeper_context_memory_os_recall_ordinary_absent = "keeper.context.memory_os_recall.ordinary_absent"
let keeper_context_memory_os_recall_ordinary_unavailable = "keeper.context.memory_os_recall.ordinary_unavailable"
let keeper_context_memory_os_recall_source_summary = "keeper.context.memory_os_recall.source_summary"
let keeper_context_memory_os_recall_source_absent = "keeper.context.memory_os_recall.source_absent"
let keeper_context_memory_os_recall_source_unavailable = "keeper.context.memory_os_recall.source_unavailable"
let keeper_context_memory_os_recall_retrieval_search = "keeper.context.memory_os_recall.retrieval_search"
let keeper_context_memory_os_recall_retrieval_discoverable = "keeper.context.memory_os_recall.retrieval_discoverable"
let keeper_context_memory_os_recall_retrieval_unavailable = "keeper.context.memory_os_recall.retrieval_unavailable"
let keeper_context_memory_os_recall_lookup_scope = "keeper.context.memory_os_recall.lookup_scope"
let keeper_context_memory_os_recall_disabled = "keeper.context.memory_os_recall.disabled"
let keeper_context_workspace_memory_available = "keeper.context.workspace_memory.available"
let keeper_context_workspace_memory_retrieval_direct = "keeper.context.workspace_memory.retrieval_direct"
let keeper_context_workspace_memory_retrieval_discoverable = "keeper.context.workspace_memory.retrieval_discoverable"
let keeper_context_workspace_memory_retrieval_unavailable = "keeper.context.workspace_memory.retrieval_unavailable"
let keeper_context_workspace_memory_retrieval_preview = "keeper.context.workspace_memory.retrieval_preview"
let keeper_context_workspace_memory_unavailable = "keeper.context.workspace_memory.unavailable"
let keeper_context_workspace_memory_briefing_current = "keeper.context.workspace_memory.briefing_current"
let keeper_context_workspace_memory_briefing_pending = "keeper.context.workspace_memory.briefing_pending"
let keeper_context_wiki_available = "keeper.context.wiki.available"
let keeper_context_wiki_retrieval_direct = "keeper.context.wiki.retrieval_direct"
let keeper_context_wiki_retrieval_discoverable = "keeper.context.wiki.retrieval_discoverable"
let keeper_context_wiki_retrieval_unavailable = "keeper.context.wiki.retrieval_unavailable"
let keeper_context_wiki_retrieval_preview = "keeper.context.wiki.retrieval_preview"
let keeper_context_wiki_unnamed_files = "keeper.context.wiki.unnamed_files"
let keeper_context_wiki_unavailable = "keeper.context.wiki.unavailable"
let keeper_context_shared_storage_available = "keeper.context.shared_storage.available"
let keeper_context_shared_storage_retrieval_direct = "keeper.context.shared_storage.retrieval_direct"
let keeper_context_shared_storage_retrieval_discoverable = "keeper.context.shared_storage.retrieval_discoverable"
let keeper_context_shared_storage_retrieval_preview = "keeper.context.shared_storage.retrieval_preview"

let candle_appraiser_grade = "candle_appraiser_grade"

let candle_appraiser_relation = "candle_appraiser_relation"

let candle_appraiser_weights = "candle_appraiser_weights"

let keeper_world_recent_work = "keeper.world.recent_work"

(* Managed judgment instructions and model-facing advice. *)
let judge_board_policy = "judge.board_policy"
let judge_board_system_one = "judge.board_system_one"
let librarian_context_review = "librarian.context_review"
let skill_applicability = "skill.applicability"
let skill_applicability_advice = "skill.applicability_advice"
let skill_applicability_unavailable = "skill.applicability_unavailable"
let skill_applicability_projection = "skill.applicability_projection"

let librarian_context_review_faithful = "librarian.context_review.faithful"
let librarian_context_review_needs_revision = "librarian.context_review.needs_revision"
let librarian_context_review_insufficient_evidence = "librarian.context_review.insufficient_evidence"
let skill_applicability_applicable = "skill.applicability.applicable"
let skill_applicability_not_applicable = "skill.applicability.not_applicable"
let skill_applicability_insufficient_context = "skill.applicability.insufficient_context"
let judge_board_policy_relevant = "judge.board_policy.relevant"
let judge_board_policy_not_relevant = "judge.board_policy.not_relevant"
let judge_board_system_one_uncertain = "judge.board_system_one.uncertain"
