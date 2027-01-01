(** Direct-turn prompt context prepared from one turn's observations. This is
    prompt-only data; it must never enter durable conversation history or grant
    permission to perform an effect. *)
type t

val prepare :
  direct_input_source:Keeper_direct_input_source.t option ->
  ?group_goals:string list ->
  active_goal_summaries:
    (Keeper_unified_prompt.goal_summary list, Goal_store.unavailable) result ->
  current_task:Keeper_world_observation_inputs.current_task_observation ->
  workspace_memory:Workspace_memory_ledger.observation ->
  wiki_contents:Keeper_wiki_contents.t ->
  ?shared_storage:((string * Keeper_storage.access) list, Keeper_storage.error) result ->
  lane_updates:(Yojson.Safe.t, string) result ->
  approval_authority_text:string ->
  recent_direct_conversation_text:string ->
  telemetry_feedback_text:string ->
  turn_instructions_text:string ->
  unit ->
  t
(** Eagerly render the admitted operation source and common Goal, Task, Skills
    and Lane context once. The original
    conversation, approval observation, telemetry and instructions
    are retained with it. Memory and wiki observations are captured, while their
    retrieval routes remain request-specific. A new turn, changed observation or
    changed common prompt fragment needs a new preparation. No global cache or
    effect result is shared. *)

val project :
  t -> workspace_memory_access:Keeper_request_tool_access.t option -> string
(** Assemble the original common context with memory and wiki guidance rendered
    from this request's actual offered/discoverable Tools. [None] renders preview
    guidance; [Some access] never borrows another projection's route. Empty
    fragments are omitted, preserving all remaining bytes and separators.
    Projection neither reloads nor acknowledges the captured observations. *)

val project_partition :
  t -> workspace_memory_access:Keeper_request_tool_access.t option -> Keeper_context_layers.rendered
(** The same bytes as [project], with the captured Goal snapshot attributed to
    [Active_goals] and admitted operation source to [Direct_input_source], so request
    assembly can place each: the Goal snapshot in the System through tools, the
    source in an official client's System or Agent Core's first end context, what
    the held Tasks' Goals ask for and the proof state of the others to
    [Goal_observations], and the Goals in [Verifying] to
    [Goals_awaiting_proof]. After [Direct_task], the shared memory notice
    occupies [Workspace_memory] and the wiki paragraph [Wiki], just as on
    autonomous turns. The one separator before them belongs to [World_frame],
    which a turn carries at most once.
    [Direct_turn] groups the Lane references and approval authority, and is
    present even when empty. Remaining
    pieces are [Direct_conversation], [Direct_host_notes] and
    [Direct_turn_instructions]. *)
