(** Hook accumulator for Agent_core.Agent.run callbacks. The hooks write it
    during the run; the turn reads its fields after the run returns. *)

type delivered_source_invalidations =
  { keepers_dir : string
    (** Directory supplied by the active writer during recall. Settlement
        uses this directory even after a handover. Each receipt also
        checks the canonical store path in case a link was retargeted. *)
  ; invalidations : Keeper_memory_source_current.delivered_invalidation list
  }

type hook_accumulator =
  { mutable meta : Keeper_meta_contract.keeper_meta
  ; mutable tool_calls : Keeper_agent_result.tool_call_detail list
    (** This invocation's executed calls only, newest first. *)
  ; mutable committed_inline_execution_ids_rev : Ids.Execution_id.t list option
    (** Committed inline child rows, newest first. [None] seals the collector
        after the turn takes its execution identities. *)
  ; mutable current_turn : int
  ; mutable tool_surface : Keeper_agent_tool_surface.tool_surface_metrics
  ; mutable requested_tool_names : string list
  ; mutable receipt_completion_contract_result :
      Keeper_execution_receipt.completion_contract_result
  ; mutable receipt_actionable_signal :
      Keeper_contract_classifier.actionable_signal option
  ; mutable prompt_blocks : Turn_record.prompt_block list
  ; mutable extra_system_context_assembly : Keeper_context_assembly.t option
    (** The renderer-issued proof from the latest assembly. [None] means the
        assembly hook has not produced a value yet. Prefix coverage and empty
        carrier presence are preserved inside the immutable proof. *)
  ; mutable issued_ordinary_digest :
      (string * Keeper_memory_os_recall.ordinary_digest_proof) option
    (** The fresh ordinary digest and the exact Outside_context carrier issued
        by the most recent native request assembly. *)
  ; mutable issued_world_recall :
      (string * Keeper_workspace_memory_host_recall.delivered_fact list) option
    (** World facts and the exact freshly issued host System-context text. *)
  ; mutable wire_prompt_tokens : Keeper_agent_result.wire_prompt_tokens option
    (** Sum of the turn's provider responses' wire [cache_n] / [prompt_n]. *)
  ; mutable delivered_source_invalidations :
      delivered_source_invalidations option
    (** Source-bound invalidations rendered into the winning runtime attempt's
        first-round prompt, paired with the exact directory from which they
        were read. Overwritten per runtime attempt and retired only after the
        turn and its receipt have committed. *)
  ; mutable meter : Keeper_turn_meter.t
    (** This turn's Agent Core responses and the time it began, for the
        {!Prompt_block_id.Meter} line. *)
  }

val create :
  meta:Keeper_meta_contract.keeper_meta ->
  tool_surface:Keeper_agent_tool_surface.tool_surface_metrics ->
  turn_started:Mtime.t ->
  hook_accumulator
(** Begin a new invocation with no executed calls. [turn_started] is a
    monotonic reading taken when the Keeper turn began. *)

val clear_delivered_source_invalidations : hook_accumulator -> unit
(** Clear delivered source-bound invalidations when starting a new candidate
    attempt or when automatic recall produced nothing. *)

val set_delivered_source_invalidations :
  hook_accumulator ->
  keepers_dir:string ->
  Keeper_memory_source_current.delivered_invalidation list ->
  unit
(** Overwrite the delivered source-bound invalidations for the active runtime
    attempt alongside the exact [keepers_dir] from which they were read
    (clears to [None] when [invalidations] is empty). *)

val extra_system_context_receipt :
  hook_accumulator -> Keeper_context_assembly.receipt option
(** The latest assembly's extra-context receipt, if that carrier exists.
    An existing empty carrier has a receipt with zero bytes. *)

val record_requested_tool_names :
  hook_accumulator -> string list -> unit

val record_inline_receipt_committed :
  hook_accumulator ->
  keeper_turn_id:int ->
  keeper_name:string ->
  turn_context:Keeper_tool_call_log_context.turn_context ->
  Ids.Execution_id.t -> unit
(** Bind the accumulator's current Keeper and trace plus this absolute turn.
    The returned callback accepts only committed inline rows with that exact
    source identity, and ignores calls after {!take_execution_ids}. *)

val take_execution_ids :
  hook_accumulator ->
  trajectory_execution_ids:Ids.Execution_id.t list ->
  Ids.Execution_id.t list
(** Seal the inline collector and form a stable union: trajectory order first,
    then committed child observation order, keeping each identity once. *)

(** Add the after_turn hook's response's wire [cache_n] / [prompt_n] to
    [wire_prompt_tokens]. A response that does not report both adds nothing. *)
val record_wire_prompt_tokens :
  hook_accumulator -> Agent_core.Types.api_response -> unit

(** Add one Agent Core response to the meter: the same request-scope reading
    the turn's spend records, [None] when the response reported no usage. *)
val record_meter_response :
  hook_accumulator -> model:string -> Keeper_usage_resolution.sample option -> unit
