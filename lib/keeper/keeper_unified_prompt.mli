(** Keeper_unified_prompt — Build a single unified prompt from keeper identity
    and world observation.

    Admitted scheduled requests and answered Asks are durable turn input;
    changing world observations remain ephemeral and runtime telemetry stays
    out of the prompt.

    @since Unified Keeper Loop *)

(** Three-channel turn prompt. The observation frame is separated from the
    persisted user message so it can be injected per-turn (via
    [dynamic_context]) instead of accumulating in the AGENT_CORE conversation.

    Feedback-loop invariant (#25193, RFC PR #25246, operator decision
    2026-07-20): [world_state] must never be persisted as a conversation
    message. A live audit found 943/945 user messages in one keeper's
    checkpoint were byte-identical world-state frames (59% of payload),
    which exhausted the request window and re-fed the model its own observations. *)
type turn_prompt_parts = {
  world_state : string;
  world_partition : Keeper_context_layers.rendered;
      (** The "## Current World State" observation frame, rebuilt fresh
          every turn. Inject as per-turn [dynamic_context]; never append
          to the persisted message history. *)
  user_message : string;
      (** Current user-turn input. Operator utterances are durable. An
          answered Ask carries its attributed answer here so it survives
          subsequent tool rounds and checkpoint reloads. An admitted scheduled
          wake carries its exact quoted request and occurrence identity here
          for the same reason; this records work input, not effect authority.
          So does a short webhook a cable delivered.
          An autonomous
          continuation uses the fleet wake prompt, which is also
          durable: each cycle is an ordinary next user turn followed by its
          assistant/tool suffix. HITL resolutions are appended by the turn
          driver. The message closes with a [[Reply delivery]] block: the turn
          did not start from a channel message, so its final text stays in
          the operator view (#57328). *)
}

val autonomous_wake_marker : string
(** Last-resort input for an autonomous continuation, used when the fleet
    does not configure one. It is appended to the same checkpoint
    as the following assistant/tool suffix. The fresh observation frame lives
    separately in {!turn_prompt_parts.world_state} and is never persisted.

    Do not compare a turn's [user_message] against this to decide whether the
    turn was autonomous: operators can change the value, and that classifier
    would then be wrong for exactly the deployments that configured it. *)

val format_current_task
  :  ?other_held_ids:Keeper_id.Task_id.t list
  -> Masc_domain.task
  -> string
(** Supply [other_held_ids] only for a confirmed hold, even when the list
    is empty. Only that hold carries the Task's completion requirements.
    A contract too large for the block is referenced as a whole. *)

val format_current_task_observation
  :  Keeper_world_observation_inputs.current_task_observation
  -> string option
(** Render the selected task and any other held IDs as per-turn observation
    context. Direct and autonomous turns share this renderer. Only the
    selected task carries its title, status, provenance and handoff.
    Storage error text is not model-facing content. *)

val format_approval_authority_observation :
  Keeper_world_observation.approval_authority_observation -> string
(** Render the current durable Gate projection. A complete empty projection is
    explicit so old chat claims about pending approvals cannot silently remain
    current; partial/unavailable projections forbid that inference. *)

val effective_instructions :
  meta:Keeper_meta_contract.keeper_meta ->
  ?profile_defaults:Keeper_types_profile.keeper_profile_defaults ->
  unit ->
  string
(** Resolve the instruction body: the profile default when the keeper TOML
    states one, else the persisted keeper instructions. *)

(** Whether any task the keeper holds ([Claimed] or [InProgress], not only
    its current task) is linked to the goal. [Held_task_link_unreadable]: the
    backlog or the goal-task link registry could not be read authoritatively,
    so the answer is unknown. A keeper holding no task is
    [Not_served_by_held_task] for every goal. *)
type held_task_link =
  | Served_by_held_task
  | Not_served_by_held_task
  | Held_task_link_unreadable

(** The latest proof verdict the verification ledger holds for a Goal, read
    against the Goal's current criterion. The ledger keeps one completion per
    Goal, so a new completion request replaces the previous verdict. *)
type proof_verdict =
  | No_verdict_for_current_criterion
      (** No ledger row, an idle or pending request, or a verdict that judged
          an earlier criterion revision. *)
  | Verdict_for_current_criterion of Goal_verification.verdict
      (** [outcome] is [Proven] (passed) or [Refuted] with the verifier's
          reason. A confirmed proof carries its proven verdict. *)
  | Proof_cannot_be_judged of Goal_verification.verifying_issue
      (** The Goal is [Verifying], but its proof row holds no request or
          verdict for the current criterion
          ([Goal_verification.classify_verifying_record]), so no verifier
          can judge it. *)

(** Stored criterion, review note, current-revision measurement and proof
    verdict travel with the goal. A missing measurement is [Ok None]; an
    unreadable measurement source is [Error] and does not hide the Goal or
    stop independent work. [summary_verdict] is [Error] when the verification
    ledger cannot be read; the Goal stays listed and its row says the verdict
    is unknown.
    This is an observation, never verified completion or mutation authority.
    [summary_criterion]
    and [summary_phase] are options for a caller that states a summary
    directly; {!active_goal_summaries} always fills both from the store.
    [summary_phase] carries the phase so a [Verifying] goal is named in the
    Goals Awaiting Proof layer — the gate must not make the goal disappear from
    the keeper. [summary_priority] and [summary_created_at] are
    the stored values the Active Goals layer orders the Goals by. *)
type goal_summary = {
  summary_goal_id : string;
  summary_title : string;
  summary_priority : int;
  summary_created_at : string;
  summary_phase : Goal_phase.t option;
  summary_criterion : Goal_store.criterion option;
  summary_review_note : string option;
  summary_measurement : (Goal_measurement.t option, string) result;
  summary_verdict : (proof_verdict, string) result;
  summary_held_task_link : held_task_link;
}

val active_goal_summaries :
  config:Workspace.config ->
  keeper_name:string ->
  (goal_summary list, Goal_store.unavailable) result
(** Goals open to progress plus Goals awaiting human confirmation. The latter
    appear only in Goal Observations, never in the Active Goals work list.
    [Error] is the typed store
    failure; the Active Goals layer renders it with
    reason, file, mirror and reset step.

    A Goal is shared intent and names no keeper, so every turn carries the
    same Goals, with or without a held task. [keeper_name] only sets
    [summary_held_task_link] from the tasks it holds and the link registry,
    both read authoritatively and only when a Goal is open; it never removes a
    Goal. Executing, Verifying and Awaiting_confirmation stay; suspended and
    terminal phases drop out. The Active Goals renderer independently keeps
    only phases admitted by {!Goal_phase.admits_self_directed_progress}.
    An unreadable primary returns [Error]
    without using or repairing the recovery copy. The verification ledger is
    read once, primary only, when a Goal is open. *)

val active_work_goal_ids : goal_summary list -> string list
(** The ids of the summaries offered as active work, in order: phases admitted
    by {!Goal_phase.admits_self_directed_progress}, and a summary stated without
    a phase. The Active Goals layer and the direct turn's world observation
    select with it, so a Goal awaiting human confirmation is observed but not
    offered as work on either path. *)

val format_active_goal_summaries :
  ?group_goals:string list ->
  (goal_summary list, Goal_store.unavailable) result -> string option
(** The shared Active Goals prompt layer. Mark rows named by [group_goals]
    and keep the other references separate from active work, including when
    the store could not be read. Every keeper gets the same set of
    progressable Goals ordered by
    (priority, created_at, id) so a phase move, a refuted proof or an edited
    criterion leaves its bytes as they were. [Ok []]
    explicitly renders the empty observation; [Error] renders the
    authoritative store failure. This projection grants no effect
    authority. *)

val format_goal_observation_summaries :
  (goal_summary list, Goal_store.unavailable) result -> string option
(** The Goal Observations prompt layer, one row per Goal that has something to
    say to this keeper. A Goal a held Task is linked to carries its criterion,
    latest transition note, latest measurement and, when its proof was refuted,
    the verifier's reason. Any Goal awaiting human confirmation, or with a proof
    verdict for its current criterion, has a row that says so without that
    detail; [masc_goal_list] with the Goal's id reads it. Every Goal has a row
    when the held-Task links cannot be read, because whether one is this
    keeper's is unknown. The heading stays when no Goal has a row. [None] when
    there is no Goal or the store is unreadable; the Active Goals layer states
    both. *)

val format_goals_awaiting_proof_summaries :
  (goal_summary list, Goal_store.unavailable) result -> string option
(** The Goals Awaiting Proof prompt layer: the id of each Goal in
    [Verifying] with the proof-pending mark, in the Active Goals order.
    [None] when no Goal is in [Verifying] or the store is unreadable; the
    Active Goals layer states the failure. *)

val build_system_prompt :
  workspace_root:string ->
  meta:Keeper_meta_contract.keeper_meta ->
  config:Workspace.config ->
  ?profile_defaults:Keeper_types_profile.keeper_profile_defaults ->
  unit ->
  (string, World_constitution_store.read_error) result
(** Build the model-facing stable Keeper contract shared by direct and
    autonomous turns. Channel-specific input belongs in dynamic context or the
    persisted user message, not in a second system-prompt implementation.

    [config] is the caller-owned workspace generation admitted for the turn.
    Prompt construction never resolves a second default config. [workspace_root]
    is the already resolved model-visible namespace, supplied by the caller.

    The world's constitution articles are part of the contract. A world with
    no ledger yet renders none. A ledger that exists but cannot be read is
    [Error]: the prompt is not built without its articles (#38354). When
    [?profile_defaults] is omitted, [instructions] falls back to
    [meta.instructions].

    The instructions of the keeper's group follow the role
    ({!Keeper_declared_instructions.group}); none do when [?profile_defaults]
    is omitted. *)

val render_system_prompt :
  workspace_root:string ->
  meta:Keeper_meta_contract.keeper_meta ->
  ?profile_defaults:Keeper_types_profile.keeper_profile_defaults ->
  group:Keeper_declared_instructions.group_context ->
  World_constitution_types.t list ->
  string
(** {!build_system_prompt} with the given articles in place of the ledger's
    and [group] in place of the one it reads.
    Raises [Invalid_argument] when a prompt slot is missing or fails to
    render. *)

val emit_prompt_metrics :
  meta:Keeper_meta_contract.keeper_meta ->
  system_prompt:string ->
  turn_prompt_parts ->
  unit
(** Publish the per-segment byte gauges and the instruction hash after an
    autonomous request has been assembled using its offered tool surface.
    Inputs are the request's system prompt, projected world state and model
    message, not the pre-tool source placeholder. This observes prepared input,
    not provider delivery; omitted post-tool context does not replace it. *)

val scheduled_wake_prior_attempts :
  base_path:string ->
  keeper_name:string ->
  not_before:float ->
  Keeper_world_observation.pending_board_event list ->
  (string * Keeper_reaction_ledger.turn_attempt list) list
(** Prior turn attempts of each scheduled-wake event, keyed by the event's
    [post_id]. Reads the reaction ledger once per wake event and returns [[]]
    for a turn without wake events. A failed read or refused ledger rows log
    one warning and leave that event without attempts; see
    {!prepare_prompt}'s [scheduled_wake_prior_attempts]. *)

type prepared_prompt
(** Complete immutable common world text/digests owned by one preparation call.
    A new turn or world snapshot requires a new product. *)

val prepare_prompt :
  turn_decision:Keeper_world_observation.keeper_cycle_decision ->
  origin_channel:Keeper_wake_reply_delivery.origin option ->
  current_task:Keeper_world_observation_inputs.current_task_observation ->
  ?group_goals:string list ->
  ?active_goal_summaries:(goal_summary list, Goal_store.unavailable) result ->
  ?workspace_memory:Workspace_memory_ledger.observation ->
  ?wiki_contents:Keeper_wiki_contents.t ->
  ?shared_storage:((string * Keeper_storage.access) list, Keeper_storage.error) result ->
  ?lane_updates:(Yojson.Safe.t, string) result ->
  ?scheduled_wake_prior_attempts:(string * Keeper_reaction_ledger.turn_attempt list) list ->
  ?work_event_retries:Keeper_work_event_retries.t ->
  ?continuation:Keeper_turn_log_store.continuation ->
  observation:Keeper_world_observation.world_observation ->
  unit -> prepared_prompt
(** Render common layers, frame provenance and durable user input once from
    this exact turn's data and prompt fragments. No process-global cache or
    permission result is retained. Tool-dependent layers are deferred to
    {!project_prompt}; new preparations observe current inputs/fragments.
    [continuation] is what the turn log says of the last unit
    ({!Keeper_turn_log_store.continuation}); a turn that takes up a
    rolled-over one says so after the frame preamble. A caller that read no
    turn log passes nothing, and no line is added. *)

val project_prompt :
  prepared_prompt ->
  ?workspace_memory_access:Keeper_request_tool_access.t ->
  ?own_recent_actions:(Keeper_own_recent_actions.turn list, string) result ->
  ?recent_work:Keeper_recent_work.transmission ->
  unit -> turn_prompt_parts
(** Reassemble canonical ordered spans from the captured common layers and
    this request's memory/wiki access, recent-action projection and actual
    recent-work transmission. Omitted recent actions use the captured source;
    omitted recent work is absent. Shared products are immutable and can be
    projected concurrently; caller-owned effects such as artifact publication
    remain on the actual offered-tool path. User input retains the original
    answered Ask; the transient world frame never becomes conversation input. *)

(** Build the per-turn channels of the unified prompt: the observation frame
    and the user message. The system prompt is not built here; the turn sends
    the one {!Keeper_run_context.prepare_run_context} built.

    @param observation Current world snapshot *)
val build_prompt :
  turn_decision:Keeper_world_observation.keeper_cycle_decision ->
  origin_channel:Keeper_wake_reply_delivery.origin option ->
  current_task:Keeper_world_observation_inputs.current_task_observation ->
  ?group_goals:string list ->
  ?active_goal_summaries:(goal_summary list, Goal_store.unavailable) result ->
  ?workspace_memory:Workspace_memory_ledger.observation ->
  ?workspace_memory_access:Keeper_request_tool_access.t ->
  ?wiki_contents:Keeper_wiki_contents.t ->
  ?shared_storage:((string * Keeper_storage.access) list, Keeper_storage.error) result ->
  ?lane_updates:(Yojson.Safe.t, string) result ->
  ?scheduled_wake_prior_attempts:(string * Keeper_reaction_ledger.turn_attempt list) list ->
  ?work_event_retries:Keeper_work_event_retries.t ->
  ?recent_work:Keeper_recent_work.transmission ->
  observation:Keeper_world_observation.world_observation ->
  unit ->
  turn_prompt_parts
(** What each argument renders:
    - [turn_decision]: the scheduler's actual cycle decision, required so the
      rendered wake reason matches the decision that fired the turn.
    - [origin_channel]: the routable channel the wake carries, the one the turn
      continues on ({!Keeper_unified_turn}'s [continuation_channel_of_wake]).
      A turn that runs adds a [Reply] line under the trigger: its final text
      stays in the operator view, and with [Some] the line names where the
      work came from and, for a Discord, Slack, Telegram or iMessage origin
      that takes posts, the [keeper_surface_post] surface that posts there.
    - [current_task] renders the held task or its explicit missing/unavailable
      state. [No_current_task] omits the layer.
    - [?group_goals]: declarations from the same group snapshot that supplied
      System guidance. They never establish phase, ownership or authority.
    - [?active_goal_summaries]: the Active Goals layer, the Goals Awaiting
      Proof rows for [Verifying] goals, and the Goal observation rows, with a
      [yours] annotation on goals a held task serves and an unknown-link
      annotation on every goal when the held tasks or their links cannot be
      read. Goal observations also retain Goals awaiting human confirmation
      ({!active_goal_summaries}); these never enter the Active Goals work list.
      [Ok []] renders the authoritative empty observation. When omitted,
      empty observed Goal IDs render empty; nonempty IDs without summaries
      keep the layer absent. [Error] is the typed store failure
      ({!Goal_store.unavailable}): a failed world or summary source renders
      its reason, file, mirror and reset step without blocking other context.
    - [?work_event_retries]: the asker's earlier turns with an admitted
      delegation result, and earlier turns with an admitted Patchbay event.
      These observations do not acknowledge the event or repeat a tool.
    - [?recent_work]: recent attributed conversation and the latest autonomous
      conclusion, read from the selected Keeper trace. Historical context only;
      missing history and unavailable sources do not infer work completion.
    - [?wiki_contents]: the Wiki layer, {!format_wiki_observation} with the
      request's [?workspace_memory_access]. Omitted, the layer is absent. *)

module For_testing : sig
  val board_event_fields :
    Keeper_world_observation.pending_board_event -> (string * string) list
  (** Structured observation immediately before prompt-field quoting.
      Of the rows in Board Activity only actual Board events expose [post_id]. *)

  val scheduled_wake_fields :
    occurrence_id:string ->
    Keeper_event_queue.scheduled_wake ->
    (string * string) list
  (** Structured scheduled-wake observation immediately before prompt-field
      quoting. *)
end

type answered_ask_turn_input = {
  ask_id : string;
  evidence_fingerprint : string;
  text : string;
  answered_by : Keeper_input_speaker.person;
}

val answered_ask_evidence_fingerprint :
  Keeper_world_observation.answered_ask_input -> string
(** Canonical answer fingerprint derived from [ask_id], [answered_at], and
    canonical [answers], independent of prompt-row rendering changes. *)

val answered_ask_inputs :
  Keeper_world_observation.world_observation ->
  answered_ask_turn_input list
(** Ask correlation identity, canonical answer fingerprint, quoted canonical
    question/answer input with its original Task/Goal/context, and who answered.
    This is the ordinary durable user turn's copy; transient Board context
    excludes it. Original bindings are historical data and never replace current
    Task claims or Goal links. Excludes all other world observations. *)

val autonomous_input_speaker :
  Keeper_world_observation.world_observation -> Keeper_input_speaker.t
(** The speaker of the autonomous turn's User message: the host's wake cue,
    naming who answered each quoted Ask row in the order the rows appear. *)

val pending_event_writers :
  Keeper_world_observation.world_observation -> Outside_text_writer.identity list
(** Whose words the pending events bring into an autonomous turn, in its User
    message or in the world state beside it (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.5). A connector
    message gives the writer its counterpart names, a webhook quoted with its
    row the writers it came with, and another Keeper's reply the record of the
    session that wrote it. Every other row keeps no record of who wrote it and
    gives [Unknown_writer]. The rest of the User message, the wake cue and the
    reply-delivery note, is the host's. *)

val format_workspace_memory_observation :
  ?access:Keeper_request_tool_access.t ->
  Workspace_memory_ledger.observation -> string option
(** Discovery metadata and the actual request's retrieval route only.
    Without [access], render an operator preview with no callable-route claim.
    Captured proposal facts are not injected or compared with current memory.
    Read failures carry no model-facing IO text. *)

val format_wiki_observation :
  ?access:Keeper_request_tool_access.t -> Keeper_wiki_contents.t -> string option
(** The wiki table of contents: the page count, the actual request's route to
    [keeper_wiki_read], and the name of every page when that route exists.
    A file whose name {!Wiki_page_name.validate_page_name} refuses is counted,
    not named.
    Without [access], render an operator preview with the names and no
    callable-route claim. [Off] and [Listed \[\]] render nothing.
    [Unlisted] renders a fixed line with no model-facing IO text. The turn
    receives no page titles, summaries or bodies from this directory. *)

val format_shared_storage_observation :
  ?access:Keeper_request_tool_access.t ->
  ((string * Keeper_storage.access) list, Keeper_storage.error) result ->
  string option
(** Assigned host-managed shared storage names and access levels, plus the
    actual request's route to [keeper_artifact_transfer]. Renders nothing when
    no storages are assigned, when discovery failed, or when the request has no
    callable or discoverable [keeper_artifact_transfer] route. Never includes
    host filesystem paths, S3 endpoints, or credentials. *)
