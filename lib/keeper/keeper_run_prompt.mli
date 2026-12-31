(** Keeper_run_prompt — build turn prompt context (Steps 5-6).

    Takes the run context from [Keeper_run_context], whose System is the one
    the turn sends, calls the [build_turn_prompt] callback to get
    the dynamic context, then renders memory/temporal context, builds prompt
    metrics, and appends the user message.

    @since 0.120.0 *)

type turn_prompt_context =
  { turn_system : Keeper_turn_system.t
  ; dynamic_context : string
  ; dynamic_context_for_tools : (Keeper_request_tool_access.t -> Keeper_context_layers.rendered) option
  ; temporal_context : string
  ; prompt_metrics : Keeper_agent_prompt_metrics.prompt_metrics
  ; history_messages : Agent_core.Types.message list
  ; ctx_work : Keeper_context_runtime.working_context
  }

type user_turn_record =
  | Record_user_turn
  | Skip_already_checkpointed_user_turn
(** Whether this turn's user message belongs in the durable transcript.

    [Record_user_turn] is the ordinary path, including autonomous [Continue.]
    turns. [Skip_already_checkpointed_user_turn] is reserved for a resumed
    checkpoint that already contains the exact current input, so replay does
    not append a duplicate. The distinction is typed, not inferred from text. *)

val this_turn_opening :
  user_turn_record -> Keeper_turn_continuity.this_turn_opening
(** Whether the [Opened] this run writes comes before this turn's input, for
    rules 7 and 8 of RFC librarian-lifecycle §4.10: [Opened_before_its_input]
    for [Record_user_turn], and [Opened_after_its_input] for
    [Skip_already_checkpointed_user_turn]. A resumed checkpoint already holds
    this turn's input and maybe its progress, and the earlier run closed
    them, so this run's [Opened] baseline is not where the turn began. *)

type extra_system_context_assembly = Keeper_context_assembly.t

val sanitize_user_message : string -> string
(** Normalize malformed UTF-8 before appending the complete user message to
    the AGENT_CORE context. This boundary does not classify or rewrite its meaning. *)

val assemble_extra_system_context :
  dynamic_context_partition:Keeper_context_layers.rendered option ->
  existing_extra_system_context:string option ->
  blocks:(Prompt_block_id.t * string) list ->
  extra_system_context_assembly
(** Assemble every complete typed prompt block in source order. No local size
    estimate has authority over assembly or dispatch; typed provider overflow
    is handled at the MASC lane boundary. *)

val assemble_request_context :
  skill_catalog:Keeper_skill_catalog_block.carried option ->
  checkpoint_owner:Runtime_execution.checkpoint_owner ->
  system:Keeper_turn_system.t ->
  post_tool_round:bool ->
  previous_assembly:extra_system_context_assembly option ->
  dynamic_context_partition:Keeper_context_layers.rendered option ->
  existing_extra_system_context:string option ->
  blocks:(Prompt_block_id.t * string) list -> extra_system_context_assembly
(** Split uniquely renderer-attributed Active Goals into a System suffix. An
    official client also reads the admitted request source as a System suffix
    right behind them, including one that takes the turn over after an Agent
    Core round. Agent Core leaves the source in the end context of the
    turn's first request, so a turn that serves an admitted request and one
    that does not send the same System. A
    later request adds no tail for it; an Anthropic lane that keeps the first
    context in its history sends it again in place
    ({!Prompt_block_id.injected_on_post_tool_round}).
    Agent Core carries Goals Awaiting Proof in that same issued System;
    official clients keep it in their turn-scoped context carrier. Completion
    Authority remains a context block. Missing, stale or duplicate renderer
    sections acquire none of these identities.
    [system] is the System the request sends: the turn's own, or
    {!Keeper_turn_system.with_bytes} of a pre-existing override. Its
    ordinary amendments ride every round as the
    {!Prompt_block_id.Constitution_amendments} block. Its complete current
    norms ride every round too: in the issued System, first among the
    observations, for Agent Core, and as that block for an official client.
    They are read from [system] on each round and follow [checkpoint_owner],
    so a fallback moves them to the carrier of the request's owner.
    [skill_catalog] is the turn's {!Keeper_skill_catalog_block.carried} for
    [checkpoint_owner]. It rides every round as well: behind the norms in the
    issued System for Agent Core, and as the
    {!Prompt_block_id.Available_skills} block for an official client. Later tool rounds
    retain the Goal snapshot and the Completion Authority the previous round
    of this turn carried. The admitted source and proof state follow
    [checkpoint_owner], even when a fallback changes the execution owner. They also retain
    permitted extra blocks.
    Other world state stays first-round only. No store read or
    conversation-history write. *)

type request_context =
  { assembly : extra_system_context_assembly
  ; input_writers : Outside_text_writer.identity list
        (** Who wrote the articles of the System, the Skill list and the blocks
            of [assembly]. *)
  ; prompt_blocks : Turn_record.prompt_block list
        (** What the turn record keeps of each block, the instructions first. *)
  ; captured : extra_system_context_assembly option
        (** [assembly] without a connector person's own memory, for the prompt
            capture. [None] on a request that follows this turn's tool results. *)
  ; extra_system_context : string option
  ; extra_outside_context : string option
        (** The end context by carrier. An official client reads one text, so its
            [extra_outside_context] is [None]. *)
  }

val request_context :
  skill_catalog:Keeper_skill_catalog_block.carried option ->
  checkpoint_owner:Runtime_execution.checkpoint_owner ->
  system:Keeper_turn_system.t ->
  post_tool_round:bool ->
  previous_assembly:extra_system_context_assembly option ->
  dynamic_context_partition:Keeper_context_layers.rendered option ->
  existing_extra_system_context:string option ->
  memory_block:Keeper_context_assembly.memory_block option ->
  blocks:(Prompt_block_id.t * string) list -> request_context
(** {!assemble_request_context} and everything the request reads off its text,
    in one job on the pool. *)

val ends_with_tool_results : Agent_core.Types.message list -> bool
(** Whether the conversation's last message is a Tool-role message — i.e. the
    next provider round immediately continues a tool loop.

    This is a position question, not a containment question:
    [Hooks.last_tool_results] reports the results of the last Tool message
    anywhere in history, so it is non-empty for almost every turn of a keeper
    that has ever used a tool. Gating the recurring context blocks on that
    predicate suppressed the world state on the first round of ordinary turns
    (live: one keeper's turn 15, 2026-08-24 08:08Z — ctx absent on round one).
    The
    first round of a turn ends with the user's message; only rounds that
    follow tool execution end with the Tool message. *)

val is_later_round_of_this_turn :
  injected_this_turn:bool -> Agent_core.Types.message list -> bool
(** Whether this dispatch is a later round of a turn already under way — what
    the per-round block filter asks. {!ends_with_tool_results} alone answers a
    question about the replayed history: a keeper whose previous turn ended on
    a tool result replays that shape into the first round of its next turn, so
    the filter fired on turns that had injected nothing yet.
    [injected_this_turn] is true only after a response was accepted or
    restored for this turn. Repeated request preparation does not count. *)

val build_turn_context
  :  ctx:Keeper_run_context.run_context
  -> build_turn_prompt:(base_system_prompt:string -> messages:Agent_core.Types.message list -> Keeper_agent_prompt_metrics.turn_prompt)
  -> user_message:string
  -> input_metadata:Agent_core.Types.metadata
  -> config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> turn_ref:Ids.Turn_ref.t
  -> history_user_source:Keeper_types_support.history_source
  -> user_turn_record:user_turn_record
  -> start_turn_count:int
  -> turn_prompt_context
