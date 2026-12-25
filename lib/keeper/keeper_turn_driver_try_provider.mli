(** Runs one provider attempt of a Keeper turn, with the recoveries the lane allows inside it. *)

val apply_accept :
  runtime_id:string ->
  accept:(Agent_core.Types.api_response -> bool) ->
  Runtime_agent.run_result ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Cooperative yields retain their continuation. A repetition stop instead
    ends this invocation with its typed host cause; it must not enter the
    ordinary checkpoint/requeue path. This does not authorize replay or
    provider rotation after effects. *)

val is_end_turn_empty_completion : Agent_core.Error.t -> bool
(** Whether the error is a provider turn that ended with [EndTurn] and no
    content ({!Llm_provider.Error.is_end_turn_empty_completion}). The SDK
    reports that turn as a failure; a caller that knows a tool of its own ran
    before it may read it as a turn that ended. *)

val complete_saved_tool_terminal :
  tool_results_saved_in_attempt:bool ->
  observed_provider_turn_ordinal:int option ->
  checkpoint:Agent_core.Checkpoint.t option ->
  (Runtime_agent.run_result, Agent_core.Error.t) result ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Keeper-owned normalization of a typed empty [EndTurn] failure after this
    attempt saved tool results. A checkpoint and an actual provider ordinal
    observed during this SDK invocation are required; the latter is never
    inferred from checkpoint counts or another attempt. An invocation without
    that witness (including a restored tool turn without a fresh AfterTurn)
    retains its original error. All other outcomes
    retain their original classification. The synthetic terminal has no
    provider response identity, usage, telemetry or cooperative-yield witness. *)

val connection_recovery_sequence :
  same_run_retry_authorized:(unit -> bool) ->
  on_reconnect:(Llm_provider.Http_error.network_error_kind -> unit) ->
  reconnect:(unit -> (('ok, Agent_core.Error.t) result * 'checkpoint * 'sample)) ->
  attempt:(unit -> (('ok, Agent_core.Error.t) result * 'checkpoint * 'sample)) ->
  unit -> (('ok, Agent_core.Error.t) result * 'checkpoint * 'sample)
(** A connection lost ([Http_error.network_error_kind_loses_connection])
    before the answer began ([Agent_core.Types.sse_event_starts_answer]) and
    before checkpoint or effect progress may be answered by rebuilding the same
    HTTP attempt on new connections ([Http_connection.with_new_connections]). The
    reconnect result is returned directly, including its checkpoint and failure;
    it does not enter another reconnect loop. Other failures remain unchanged.

    The connection must have opened ([Http_error.NetworkError]). For one that
    never opened ([Http_error.Connect_failed]) the walk moves to the next
    candidate, whatever its kind: a reset or EOF during the TLS handshake of a
    new connection is not rebuilt (RFC #52028 §3.5). *)

val run_try_provider_with_truncation_recovery :
  ?on_reconnect_admission:(unit -> (unit, Agent_core.Error.t) result) ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?continuation_checkpoint:Agent_core.Checkpoint.t ->
  Keeper_attempt_context.try_provider_ctx ->
  Llm_provider.Provider_config.t ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
  * Agent_core.Checkpoint.t option
  * (string * Obj.t) option
(** One run: every provider attempt to this candidate. The history recovery
    sends a sessionless input once with its seed whole; the
    continuation below may follow it. A Keeper input retains memory
    reprojection, verified boundary resend, current-tool demotion and the
    resend from where this turn began, under the existing checkpoint/effect
    retry authority; on a typed size refusal
    the retained-result carrier is offered before [on_memory_capacity_refusal]
    ({!Keeper_client_tool_outbox.run_carrier_reprojection}).
    Those rungs send the attempt again, so they answer only a request before
    the run's checkpoint stage. A Keeper request after it carries every rung
    but memory as its next candidates, which Agent Core measures in the same
    run after the size check refuses the request before it is sent: the
    carrier, the turn boundary, the demotion and where this turn began, in
    that order. What a candidate narrowed stays for the run's later requests.

    A materialized Agent Core HTTP lane whose connection is lost before its
    answer began, and before checkpoint or effect progress, reconnects on new
    connections. Official clients retain their own recovery. HTTP itself never
    replays a POST.

    Run the carried-range eviction first. When the accepted
    boundary instead reports a typed [MaxTokens] truncation, remove only that
    incomplete Assistant message from the post-run checkpoint and continue the
    same candidate once with thinking disabled. No new User message is added,
    so already-recorded tool results remain the continuation authority.

    The continuation is the run's next attempt, not a fresh one. It carries
    the tool results a size refusal demoted as markers, and the
    retained-result carrier in the form a size refusal left it. The first
    attempt loads the outbox, and the attempt that completes acknowledges that
    snapshot (RFC retained-results-carrier-shrinks-to-an-address §1, §5.1,
    §6.1). *)

val accept_rejected_error :
  runtime_id:string ->
  response:Agent_core.Types.api_response ->
  Agent_core.Error.t

module For_testing : sig
  val observe_provider_lease :
    now:(unit -> float) -> on_yield:(unit -> unit) option ->
    on_resume:(unit -> unit) option ->
    Keeper_provider_stall.provider_lease_phase Atomic.t * (unit -> unit) * (unit -> unit)

  val checkpoint_before_incomplete_response :
    Agent_core.Checkpoint.t -> Agent_core.Checkpoint.t option

  val max_tokens_truncation_error : Agent_core.Error.t -> bool

  (** What a max-tokens rejection owes the checkpoint. Retrying without
      thinking is a remedy for a budget spent thinking and applies only when
      thinking was on and the candidate's wire can be told to stop; dropping
      the rejected response is owed either way, because accept judged it
      unusable and a checkpoint that keeps it feeds it back as input on every
      later turn. *)
  type truncation_recovery = Keeper_truncation_recovery.truncation_recovery =
    | Recovery_not_applicable
    | Retry_without_thinking of Agent_core.Checkpoint.t
    | Drop_rejected_response of Agent_core.Checkpoint.t

  val truncation_recovery :
    enable_thinking:bool option ->
    thinking_can_be_disabled:bool ->
    result:(Runtime_agent.run_result, Agent_core.Error.t) result ->
    checkpoint:Agent_core.Checkpoint.t option ->
    Keeper_truncation_recovery.truncation_recovery

  (** Write the cut checkpoint through the keeper's sink under
      [After_rejected_response_dropped]; [Ok ()] with no sink. *)
  val persist_dropped_response
    :  checkpoint_sink:Agent_core.Agent.checkpoint_sink option
    -> now:float
    -> Agent_core.Checkpoint.t
    -> (unit, string) result

  (** The candidate a no-thinking truncation retry dispatches to: identical
      but for [reasoning_effort = None], because the wires that admit effort
      reject it with thinking disabled. *)
  val candidate_without_reasoning_effort : Llm_provider.Provider_config.t -> Llm_provider.Provider_config.t

  (** Whether the no-thinking retry would be admitted on this candidate, asked
      of the request it would send and answered by the admission every request
      meets ([Complete_common.validate_all]). This is what
      {!truncation_recovery} reads as [thinking_can_be_disabled]. *)
  val retry_without_thinking_admitted : Llm_provider.Provider_config.t -> bool

  val apply_accept :
    runtime_id:string ->
    accept:(Agent_core.Types.api_response -> bool) ->
    Runtime_agent.run_result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result

  val memoize_message_measurement :
    (Agent_core.Types.message -> int) -> Agent_core.Types.message -> int

  val memoize_wire_message :
    Agent_core.History.media_store ->
    Agent_core.Types.message ->
    (Agent_core.Llm_provider.Types.message, Agent_core.History.media_error) result
  (** The production attempt's wire conversion cache, keyed by the projected
      message value. Reusing a canonical message in a different request media
      view must not reuse its earlier wire body. *)

  val message_measurement_hash : Agent_core.Types.message -> int

  val aged_result_min_bytes : int
  (** The least body, in bytes, of a result {!Finished_turns_as_markers}
      sends as a marker. *)

  (** [same_turn_result_as_pointer], asked with the name in a history
      [ToolUse] block, says whether that tool's repeated results leave as a
      pointer to the turn's first one ({!Keeper_same_turn_result_stub},
      RFC-0510). Omitted, no tool does. The pointer is placed before the
      demotion plan, on the range the checkpoint history chose.
      [past_max_context] goes to {!choose_range_start}; omitted, no window
      moves for size. The turn driver passes it at a turn's first request.
      With a Librarian point, [held_window] keeps the working state of a
      window that stays as it was last sent. Independently, it keeps as
      markers what its last request sent as
      markers; omitted, the working state is the snapshot's and the markers
      follow the turn boundary alone. The arguments follow the turn
      boundary either way. *)

  type in_turn_overflow_demotion = Keeper_carried_range.in_turn_overflow_demotion =
    | No_in_turn_demotion
    | Demote_closed_current_turn_tools of { refused_atom_count : int }
    | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

  val compaction_bytes_of_tokens : int -> int

  (** What a refusal step does with the summary of what its move leaves
      out: fold it into [pending] without writing the store. A later fold
      for the same request replaces it. The list is a whole history. *)
  val prepare_refusal_anchor :
    ?max_anchor_bytes:int ->
    base_path:string ->
    keeper_name:string ->
    trigger:Keeper_compaction.compaction_trigger ->
    pending:Keeper_compaction.prepared_anchor option ref ->
    eviction:Keeper_compaction_atom.eviction ->
    Agent_core.Types.message list ->
    unit

  (** What the answer to the request sent instead does with it: on
      {!Front_stays} the summary in [pending] commits and becomes
      [committed] if a tail's base is still readable and unchanged. On
      {!Front_given_back} it is dropped and the store keeps its epoch.
      [pending] is empty afterwards either way. *)
  val settle_refusal_anchor :
    history_front:Keeper_turn_history.front ->
    keeper_name:string ->
    committed:Keeper_compaction.compaction_anchor option ref ->
    pending:Keeper_compaction.prepared_anchor option ref ->
    Keeper_refusal_compaction.held_front_answer ->
    unit

  val droppable_current_turn_tool_atoms :
    first_atom:int ->
    already_dropped:int list ->
    Agent_core.Types.message list ->
    int list

  val compose_carried_model_input :
    ?continuity:Keeper_turn_continuity.continuity ->
    ?compaction_anchor:Keeper_compaction.compaction_anchor ->
    ?completed_arguments:Keeper_model_input_demotion.completed_arguments ->
    ?past_max_context:Keeper_carried_range.past_max_context ->
    ?held_window:Keeper_carried_range.held_window ->
    ?finished_turn_results:Keeper_carried_range.finished_turn_results ->
    ?images:Keeper_model_input_image_handle.policy ->
    ?this_turn_start:int ->
    ?same_turn_result_as_pointer:(string -> bool) ->
    ?in_turn_demotion:Keeper_carried_range.in_turn_overflow_demotion ->
    ?dropped_current_turn_atoms:int list ->
    measure_message_bytes:(Agent_core.Types.message -> int) ->
    measure_wire_bytes:(Agent_core.Types.message -> int option) ->
    front:Keeper_carried_front.seed option ->
    accepted:Keeper_carried_front.seed option ->
    history_digest_at:(int -> Agent_core_sha256.t option) ->
    current_turn_results:Keeper_carried_range.current_turn_results ->
    base_path:string ->
    turn_boundary:Keeper_carried_front.turn_start ->
    Agent_core.Types.message list ->
    Keeper_carried_range.composed

  val request_view :
    ?continuity:Keeper_turn_continuity.continuity ->
    ?compaction_anchor:Keeper_compaction.compaction_anchor ->
    ?completed_arguments:Keeper_model_input_demotion.completed_arguments ->
    ?past_max_context:Keeper_carried_range.past_max_context ->
    ?held_window:Keeper_carried_range.held_window ->
    ?finished_turn_results:Keeper_carried_range.finished_turn_results ->
    ?images:Keeper_model_input_image_handle.policy ->
    ?this_turn_start:int ->
    ?same_turn_result_as_pointer:(string -> bool) ->
    ?in_turn_demotion:Keeper_carried_range.in_turn_overflow_demotion ->
    ?dropped_current_turn_atoms:int list ->
    ?tools:Yojson.Safe.t list ->
    provider_config:Agent_core.Llm_provider.Provider_config.t ->
    measure_message_bytes:(Agent_core.Types.message -> int) ->
    measure_wire_bytes:(Agent_core.Types.message -> int option) ->
    front:Keeper_carried_front.seed option ->
    accepted:Keeper_carried_front.seed option ->
    history_digest_at:(int -> Agent_core_sha256.t option) ->
    current_turn_results:Keeper_carried_range.current_turn_results ->
    base_path:string ->
    turn_boundary:Keeper_carried_front.turn_start ->
    materialize:
      (pending:Keeper_model_input_demotion.pending list ->
       Agent_core.Types.message list ->
       Agent_core.Types.message list) ->
    prepare_request_media:Keeper_history_projection.preparation ->
    to_wire:
      (Agent_core.Types.message ->
       (Agent_core.Llm_provider.Types.message, Agent_core.History.media_error) result) ->
    Agent_core.Types.message list ->
    (Keeper_request_view.request_view, Agent_core.Error.t) result
  (** Media preparation and projection failures retain their original typed
      error. Only Stored-to-wire failures become [Agent_core.Error.Media].
      Prepare once from the first selected materialization on the owning fiber,
      outside CPU projection work. Every argument-prefix comparison and fallback
      reuses its returned projection; a custom materializer cannot authorize
      another preparation. *)

  val current_turn_demotion : refused:Keeper_carried_range.composed -> demoted:Keeper_carried_range.composed -> int option
  (** Whether [demoted], the refused range composed under
      {!Current_turn_demoted}, carries fewer bytes than [refused], both
      measured with the plan's placeholders: the refused request's atom count
      when it does, [None] when there is nothing to demote in it. A body the
      lane's encoder does not send is never demoted, so fewer bytes here are
      fewer on that lane's wire. *)

  val offload_model_input_cpu : (unit -> 'a) -> 'a

end
